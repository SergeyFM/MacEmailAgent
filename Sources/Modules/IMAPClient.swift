// IMAPClient.swift — hand-rolled IMAP4rev1 client (actor over NWConnection).
// No SPM packages allowed, so no swift-nio-imap; ideas borrowed from it
// (research/implementation-notes.md): tagged command pairing, untagged lines
// may arrive mid-command, literal {n} handling, IDLE as a special path.
//
// Wire rules implemented here (RFC 3501):
//   - every command gets a tag (A0001...); wait for the tagged completion;
//   - untagged `*` lines are collected per command (EXISTS, SEARCH, FETCH...);
//   - FETCH responses may embed a literal `{n}` — bytes are read raw;
//   - IDLE: send, expect `+`, wait for one event or timeout, send DONE, OK.

import Foundation
import Network

/// Resume-once wrapper for continuations fed by NWConnection callbacks,
/// which may fire twice (e.g. ready followed by cancelled).
private final class ResumeOnce: @unchecked Sendable {
    private var done = false
    private let cont: CheckedContinuation<Void, Error>
    init(_ c: CheckedContinuation<Void, Error>) { cont = c }
    func run(_ r: Result<Void, Error>) {
        guard !done else { return }
        done = true
        switch r {
        case .success: cont.resume()
        case .failure(let e): cont.resume(throwing: e)
        }
    }
}

// MARK: - Wire tokenizer

enum IMAPToken {
    case listOpen, listClose
    case quoted(String)
    case atom(String)
    case literal(Data)
}

/// Tokenizes an IMAP response fragment: parens, quoted strings (with backslash
/// escapes), atoms, nil. Used for LIST/STATUS/ENVELOPE/FLAGS parsing.
func tokenizeIMAP(_ s: String) -> [IMAPToken] {
    var tokens: [IMAPToken] = []
    var atom = ""
    func flushAtom() { if !atom.isEmpty { tokens.append(.atom(atom)); atom = "" } }
    var i = s.startIndex
    while i < s.endIndex {
        let ch = s[i]
        if ch == "(" {
            flushAtom(); tokens.append(.listOpen); i = s.index(after: i)
        } else if ch == ")" {
            flushAtom(); tokens.append(.listClose); i = s.index(after: i)
        } else if ch == "\"" {
            flushAtom()
            var str = ""
            i = s.index(after: i)
            while i < s.endIndex {
                let c = s[i]
                if c == "\\" {
                    i = s.index(after: i)
                    if i < s.endIndex { str.append(s[i]); i = s.index(after: i) }
                    continue
                }
                if c == "\"" { i = s.index(after: i); break }
                str.append(c); i = s.index(after: i)
            }
            tokens.append(.quoted(str))
        } else if ch == " " || ch == "\t" || ch == "\r" || ch == "\n" {
            flushAtom(); i = s.index(after: i)
        } else {
            atom.append(ch); i = s.index(after: i)
        }
    }
    flushAtom()
    return tokens
}

/// Cursor over tokens with convenience accessors.
struct TokenCursor {
    let t: [IMAPToken]
    var i = 0
    var peek: IMAPToken? { i < t.count ? t[i] : nil }
    mutating func skip() { i += 1 }
    mutating func atom() -> String? {
        if case .atom(let a) = peek { i += 1; return a }
        return nil
    }
    mutating func string() -> String? {
        switch peek {
        case .atom(let a): i += 1; return a
        case .quoted(let q): i += 1; return q
        default: return nil
        }
    }
    mutating func expectList() -> Bool {
        if case .listOpen = peek { i += 1; return true }
        return false
    }
    mutating func expectClose() {
        if case .listClose = peek { i += 1 }
    }
    mutating func atListClose() -> Bool {
        if case .listClose = peek { return true }
        return false
    }
}

// MARK: - Client

actor IMAPClient {
    let host: String
    let port: Int
    let useTLS: Bool
    /// v0.18.0: accept missing/invalid server certificates (settings toggle).
    let ignoreCert: Bool

    private var conn: NWConnection?
    private var rx = Data()
    private var tagCounter = 0
    private(set) var serverCapabilities: Set<String> = []
    private(set) var greeting: String = ""
    // Written from NWConnection completion closures (off-actor) and cleared
    // by failPending (actor); the actor serializes the setters in practice.
    private var pendingRead: CheckedContinuation<Data, Error>?
    private var pendingReadId: Int = 0
    private var readSeq: Int = 0

    var isConnected: Bool { conn != nil }
    var label: String { "\(host):\(port)\(useTLS ? " (tls)" : "")" }

    init(host: String, port: Int, useTLS: Bool, ignoreCert: Bool = true) {
        self.host = host
        self.port = port
        self.useTLS = useTLS
        self.ignoreCert = ignoreCert
    }

    // MARK: Connection

    func connect(timeoutSeconds: Int = 30) async throws {
        guard conn == nil else { return }
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(exactly: port) ?? 143) else {
            throw IMAPError.connect("bad port \(port)")
        }
        // TLS is negotiated at connection creation (NWParameters(tls:)),
        // not via start(tls:) — verified against the macOS 26 SDK.
        let params: NWParameters
        if useTLS {
            let tlsOpts = NWProtocolTLS.Options()
            if ignoreCert {
                sec_protocol_options_set_verify_block(tlsOpts.securityProtocolOptions, { _, _, complete in
                    complete(true)   // self-signed / expired / missing chain
                }, DispatchQueue.global())
            }
            params = NWParameters(tls: tlsOpts)
        } else {
            params = .tcp
        }
        let c = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        // v0.24.0: the resolver can hang for minutes on an unreachable or
        // unknown host; race the establishment against a plain timeout so a
        // dead mailbox surfaces as "couldn't reach" instead of silence.
        let h = host
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    let once = ResumeOnce(cont)
                    c.stateUpdateHandler = { state in
                        switch state {
                        case .ready: once.run(.success(()))
                        case .failed(let e): once.run(.failure(IMAPError.connect("\(e)")))
                        // .waiting(NWError) is how a dead or unknown host
                        // surfaces here (NoSuchRecord); treat it as a failure
                        // so the caller sees "couldn't reach" promptly.
                        case .waiting(let e): once.run(.failure(IMAPError.connect("\(e)")))
                        case .cancelled: once.run(.failure(IMAPError.connect("cancelled while connecting")))
                        default: break
                        }
                    }
                    c.start(queue: .global())
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeoutSeconds) * 1_000_000_000)
                throw IMAPError.connect("connect timeout after \(timeoutSeconds)s (\(h))")
            }
            do { _ = try await group.next() } catch { c.cancel(); throw error }
            group.cancelAll()
            }
        } catch {
            c.cancel()   // unblock the connect continuation so the group exits
            throw error
        }
        conn = c
        greeting = (try? await readLine(timeoutSeconds: timeoutSeconds)) ?? ""
        log("connected to \(label): \(greeting.prefix(120))", "imap")
        // Capabilities.
        let untagged = try await command("CAPABILITY", timeoutSeconds: timeoutSeconds)
        for line in untagged where line.hasPrefix("* CAPABILITY") {
            serverCapabilities = Set(parseFlags(line))
        }
    }

    func disconnect() {
        if let pendingRead { failPending(pendingReadId, pendingRead, CancellationError()) }
        conn?.stateUpdateHandler = nil
        conn?.cancel()
        conn = nil
        rx.removeAll()
    }

    /// v0.25.4: a socket the peer closed still counts as `conn != nil`, so
    /// `isConnected` lied and the cached client stayed dead for every later
    /// pass ("socket is not connected" on every folder, forever). Clearing it
    /// here makes the next `client(for:)` reconnect on its own.
    private func noteDeadSocket() {
        conn?.stateUpdateHandler = nil
        conn?.cancel()
        conn = nil
        rx.removeAll()
    }

    // MARK: Low-level IO

    /// MEA_IMAP_TRACE=1 prints every command and every response line head —
    /// the only way to see where a real server stalls a client path the
    /// mocks never exercise (v0.18.1 debugging).
    private let trace: Bool = ProcessInfo.processInfo.environment["MEA_IMAP_TRACE"] == "1"

    private func sendLine(_ line: String) async throws {
        guard let c = conn else { throw IMAPError.notConnected }
        if trace && !line.uppercased().contains("LOGIN") && !line.uppercased().contains("AUTHENTICATE") { FileHandle.standardError.write(("IMAPTRACE > " + line.prefix(160) + "\n").data(using: .utf8)!) }
        let data = Data((line + "\r\n").utf8)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            c.send(content: data, completion: .contentProcessed { err in
                if let err { Task { await self.noteDeadSocket() }; cont.resume(throwing: IMAPError.closed("send: \(err)")) }
                else {
                    if self.trace { FileHandle.standardError.write("IMAPTRACE  sent ok\n".data(using: .utf8)!) }
                    cont.resume()
                }
            })
        }
    }

    private func readChunk(timeoutSeconds: Int = 60) async throws -> Data {
        guard let c = conn else { throw IMAPError.notConnected }
        // NOTE: no early "drain rx" here — readLine re-appends whatever comes
        // back, so draining buffered bytes that still lack a newline turned
        // into an endless no-progress loop (v0.19.0 spin). Buffered bytes are
        // picked up by readLine's own rx check.
        if trace { FileHandle.standardError.write("IMAPTRACE  readchunk wait rx=\(rx.count)\n".data(using: .utf8)!) }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            readSeq += 1
            let myId = readSeq
            pendingRead = cont
            pendingReadId = myId
            let watchdog = Task { [weak self] in
                do {
                    try await Task.sleep(nanoseconds: UInt64(timeoutSeconds) * 1_000_000_000)
                } catch {
                    return   // cancelled: a newer read owns pendingRead now
                }
                await self?.failPending(myId, cont, IMAPError.timeout("no data for \(timeoutSeconds)s"))
            }
            c.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { data, _, _, error in
                Task { await self.finishRead(myId, data: data, error: error, watchdog: watchdog) }
            }
        }
    }

    private func finishRead(_ id: Int, data: Data?, error: NWError?, watchdog: Task<Void, Never>) {
        guard id == pendingReadId, let reader = pendingRead else { return }
        watchdog.cancel()
        pendingRead = nil
        pendingReadId = 0
        if let data, !data.isEmpty {
            reader.resume(returning: data)
        } else {
            noteDeadSocket()
            reader.resume(throwing: IMAPError.closed(error.map { "\($0)" } ?? "end of stream"))
        }
    }

    private func failPending(_ id: Int, _ cont: CheckedContinuation<Data, Error>, _ error: Error) {
        guard pendingReadId == id else { return }
        pendingRead = nil
        pendingReadId = 0
        noteDeadSocket()
        cont.resume(throwing: error)
    }

    private func readLine(timeoutSeconds: Int = 60) async throws -> String {
        while true {
            if let idx = rx.firstIndex(of: 0x0A) {
                var line = rx.subdata(in: rx.startIndex..<idx)
                rx.removeSubrange(rx.startIndex...idx)
                if line.last == 0x0D { line.removeLast() }
                return Self.latin1(Array(line))
            }
            let chunk = try await readChunk(timeoutSeconds: timeoutSeconds)
            if trace { FileHandle.standardError.write(("IMAPTRACE < " + String(decoding: chunk.prefix(120), as: UTF8.self).replacingOccurrences(of: "\n", with: "\\n") + "\n").data(using: .utf8)!) }
            rx.append(chunk)
        }
    }

    private func readLiteral(_ count: Int) async throws -> Data {
        if trace { FileHandle.standardError.write("IMAPTRACE  readLiteral n=\(count) rx=\(rx.count)\n".data(using: .utf8)!) }
        var out = Data()
        while out.count < count {
            if rx.isEmpty {
                let chunk = try await readChunk(timeoutSeconds: 120)
                // Slice to the literal: the bytes past it belong to the next
                // read (v0.19.0: over-appending swallowed the closing ")"
                // and stalled the following readLine for 300 s).
                let take = min(count - out.count, chunk.count)
                out.append(chunk.subdata(in: 0..<take))
                if take < chunk.count { rx = chunk.subdata(in: take..<chunk.count) }
                continue
            }
            let take = min(count - out.count, rx.count)
            out.append(rx.subdata(in: rx.startIndex..<rx.index(rx.startIndex, offsetBy: take)))
            rx.removeFirst(take)
        }
        return out
    }

    // MARK: Commands

    /// Sends a tagged command, collects untagged lines, returns them; throws
    /// on tagged NO/BAD.
    // MARK: Connection serialisation (v0.19.0)
    //
    // One TCP connection, many callers (reading pane, agent pass, receive
    // timers). Without a gate two commands interleave send/read and orphan
    // each other's responses: the second caller then waits 300 s for a line
    // the first one already consumed. Whole commands are serialised.
    private let connLock = NSLock()
    private var connHeld = false
    private var connWaiters: [CheckedContinuation<Void, Never>] = []

    private func acquireConnection() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            connLock.lock()
            if connHeld {
                connWaiters.append(c)
                connLock.unlock()
            } else {
                connHeld = true
                connLock.unlock()
                c.resume()
            }
        }
    }

    private func releaseConnection() {
        connLock.lock()
        let next = connWaiters.isEmpty ? nil : connWaiters.removeFirst()
        if next == nil { connHeld = false }
        connLock.unlock()
        next?.resume()
    }

    @discardableResult
    func command(_ cmd: String, timeoutSeconds: Int = 120) async throws -> [String] {
        await acquireConnection()
        do {
            let r = try await commandUnlocked(cmd, timeoutSeconds: timeoutSeconds)
            releaseConnection()
            return r
        } catch {
            releaseConnection()
            throw error
        }
    }

    private func commandUnlocked(_ cmd: String, timeoutSeconds: Int) async throws -> [String] {
        tagCounter += 1
        let tag = String(format: "A%04d", tagCounter)
        try await sendLine("\(tag) \(cmd)")
        var untagged: [String] = []
        while true {
            let line = try await readLine(timeoutSeconds: timeoutSeconds)
            if trace { FileHandle.standardError.write("IMAPTRACE  cmdloop line(\(line.count)): \(line.prefix(40))\n".data(using: .utf8)!) }
            if line == tag || line.hasPrefix(tag + " ") {
                if line.hasPrefix(tag + " OK") {
                    return cmd.hasPrefix("UID COPY ") ? untagged + [line] : untagged
                }
                throw IMAPError.server(line)
            }
            untagged.append(line)
        }
    }

    static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// APPEND with a literal body — the Sent copy after an SMTP submission
    /// (delete/sending sprint). Handles the server continuation request
    /// ("+ …") and the immediate tagged completion alike.
    @discardableResult
    func append(mailbox: String, flags: [String] = [], literal: String) async throws -> [String] {
        await acquireConnection()
        do {
            let r = try await appendUnlocked(mailbox: mailbox, flags: flags, literal: literal)
            releaseConnection()
            return r
        } catch {
            releaseConnection()
            throw error
        }
    }

    private func appendUnlocked(mailbox: String, flags: [String], literal: String) async throws -> [String] {
        tagCounter += 1
        let tag = String(format: "A%04d", tagCounter)
        let body = Data((literal + "\r\n").utf8)
        let flagStr = flags.isEmpty ? "" : " (\(flags.joined(separator: " ")))"
        try await sendLine("\(tag) APPEND \(Self.quote(mailbox))\(flagStr) {\(body.count)}")
        while true {
            let line = try await readLine(timeoutSeconds: 60)
            if line == "+" || line.hasPrefix("+ ") { break }
            if line == tag || line.hasPrefix(tag + " ") {
                if line.hasPrefix(tag + " OK") { return [] }
                throw IMAPError.server(line)
            }
        }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            guard let c = conn else { cont.resume(throwing: IMAPError.notConnected); return }
            c.send(content: body, completion: .contentProcessed { err in
                if let err { Task { await self.noteDeadSocket() }; cont.resume(throwing: IMAPError.closed("send literal: \(err)")) }
                else { cont.resume() }
            })
        }
        var untagged: [String] = []
        while true {
            let line = try await readLine(timeoutSeconds: 120)
            if line == tag || line.hasPrefix(tag + " ") {
                if line.hasPrefix(tag + " OK") { return untagged }
                throw IMAPError.server(line)
            }
            untagged.append(line)
        }
    }

    func login(username: String, password: String) async throws {
        _ = try await command("LOGIN \(Self.quote(username)) \(Self.quote(password))")
        log("logged in as \(username) on \(label)", "imap")
    }

    /// SASL XOAUTH2 (OAuth2 sprint): sends the base64
    /// `user\0auth\0token` credential, answering the server's `+`
    /// challenge when it sends one (Gmail style) or accepting an inline
    /// credential (Yandex style).
    func xoauth2(username: String, token: String) async throws {
        tagCounter += 1
        let tag = String(format: "A%04d", tagCounter)
        let cred = Data("\(username)\u{1}auth\u{1}\(token)".utf8).base64EncodedString()
        try await sendLine("\(tag) AUTHENTICATE XOAUTH2")
        let first = try await readLine(timeoutSeconds: 30)
        if first.hasPrefix("+") {
            try await sendLine(cred)
        }
        while true {
            let line = try await readLine(timeoutSeconds: 30)
            if line == tag || line.hasPrefix(tag + " ") {
                if line.hasPrefix(tag + " OK") {
                    log("logged in as \(username) (oauth2) on \(label)", "imap")
                    return
                }
                throw IMAPError.server(line)
            }
        }
    }

    func select(_ mailbox: String, examine: Bool = false) async throws -> SelectResult {
        let untagged = try await command("\(examine ? "EXAMINE" : "SELECT") \(Self.quote(mailbox))")
        var r = SelectResult()
        // EXAMINE is read-only by definition; the tagged completion line is
        // consumed by command(), so READ-WRITE detection relies on that.
        r.readOnly = examine
        for line in untagged {
            guard line.hasPrefix("* ") else { continue }
            let body = String(line.dropFirst(2))
            if body.hasSuffix(" EXISTS") { r.exists = Int(body.dropLast(" EXISTS".count)) ?? 0 }
            else if body.hasSuffix(" RECENT") { r.recent = Int(body.dropLast(" RECENT".count)) ?? 0 }
            if let uv = bracketValue(body, "UIDVALIDITY") { r.uidValidity = Int(uv) ?? r.uidValidity }
            if let un = bracketValue(body, "UIDNEXT") { r.uidNext = Int(un) ?? r.uidNext }
            if body.hasPrefix("FLAGS") { r.flags = parseFlags(body) }
            if let pf = bracketValue(body, "PERMANENTFLAGS") { r.permanentFlags = parseFlags(pf) }
            if body.contains("[READ-ONLY]") { r.readOnly = true }
        }
        return r
    }

    func listMailboxes() async throws -> [IMAPMailbox] {
        let untagged = try await command("LIST \"\" \"*\"")
        var out: [IMAPMailbox] = []
        for line in untagged where line.hasPrefix("* LIST") {
            let rest = String(line.dropFirst("* LIST".count))
            let tokens = tokenizeIMAP(rest)
            var attrs: [String] = []
            var name = ""
            for tok in tokens {
                switch tok {
                case .listOpen, .listClose, .literal:
                    continue
                case .atom(let a):
                    name = a            // last atom wins: delimiter first, name second
                case .quoted(let q):
                    name = q
                }
            }
            // Attributes: re-extract the first paren list.
            if let open = rest.range(of: "("), let close = rest.range(of: ")") {
                attrs = parseFlags(String(rest[open.upperBound..<close.lowerBound]))
            }
            if !name.isEmpty { out.append(IMAPMailbox(name: Self.utf8ify(name), attributes: attrs)) }
        }
        return out
    }

    func status(mailbox: String, items: [String] = ["MESSAGES", "UIDNEXT", "UIDVALIDITY", "UNSEEN"]) async throws -> [String: Int] {
        let untagged = try await command("STATUS \(Self.quote(mailbox)) (\(items.joined(separator: " ")))")
        var out: [String: Int] = [:]
        for line in untagged where line.contains("STATUS") {
            guard let open = line.range(of: "(") else { continue }
            let inner = String(line[open.upperBound...]).replacingOccurrences(of: ")", with: "")
            let toks = tokenizeIMAP(inner)
            var i = 0
            while i + 1 < toks.count {
                if case .atom(let key) = toks[i], case .atom(let v) = toks[i + 1] {
                    out[key.uppercased()] = Int(v)
                }
                i += 1
            }
        }
        return out
    }

    func searchUID(_ criteria: String) async throws -> [Int] {
        let untagged = try await command("UID SEARCH \(criteria)", timeoutSeconds: 180)
        // A missing or malformed response must never look like an empty mailbox.
        let lines = untagged.filter { $0.uppercased() == "* SEARCH" || $0.uppercased().hasPrefix("* SEARCH ") }
        guard !lines.isEmpty else { throw IMAPError.server("Missing SEARCH response") }
        var result: [Int] = []
        for line in lines {
            for token in line.dropFirst("* SEARCH".count).split(whereSeparator: { $0.isWhitespace }) {
                guard let uid = Int(token), uid > 0 else { throw IMAPError.server("Invalid SEARCH UID") }
                result.append(uid)
            }
        }
        return result
    }

    /// UID FETCH. includeBody adds BODY.PEEK[] (never sets \Seen).
    func fetch(uids: [Int], items: String = "ENVELOPE FLAGS RFC822.SIZE",
               includeBody: Bool = false, timeoutSeconds: Int = 300) async throws -> [FetchedMessage] {
        guard !uids.isEmpty else { return [] }
        await acquireConnection()
        do {
            let r = try await fetchUnlocked(uids: uids, items: items,
                                            includeBody: includeBody, timeoutSeconds: timeoutSeconds)
            releaseConnection()
            return r
        } catch {
            releaseConnection()
            throw error
        }
    }

    private func fetchUnlocked(uids: [Int], items: String, includeBody: Bool,
                               timeoutSeconds: Int) async throws -> [FetchedMessage] {
        let set = uids.map(String.init).joined(separator: ",")
        let bodyItem = includeBody ? " BODY.PEEK[]" : ""
        tagCounter += 1
        let tag = String(format: "A%04d", tagCounter)
        try await sendLine("\(tag) UID FETCH \(set) (\(items)\(bodyItem))")
        var out: [FetchedMessage] = []
        while true {
            let line = try await readLine(timeoutSeconds: timeoutSeconds)
            if trace { FileHandle.standardError.write("IMAPTRACE  fetchloop line(\(line.count)): \(line.prefix(40))\n".data(using: .utf8)!) }
            if line.hasPrefix(tag + " ") {
                if line.hasPrefix(tag + " OK") { return out }
                throw IMAPError.server(line)
            }
            guard line.hasPrefix("*") else { continue }
            // A single FETCH response may carry SEVERAL {n} literals (an
            // ENVELOPE string plus the BODY.PEEK[] payload), and each literal
            // may start on the SAME line as its marker when the server omits
            // the CRLF after "{n}" (the bytes after the marker are then the
            // head of the literal, up to the line's newline). Consume every
            // literal, in socket order: the old single-literal path left the
            // body marker as a text atom whenever a chunk boundary fell after
            // it, so the stored raw source became the "{9023}" marker itself
            // and the source view showed nothing (v0.25.6).
            var text = ""
            var literals: [Data] = []
            var pending = line
            while true {
                if let m = pending.range(of: #"\{\d+\}\s*$"#, options: .regularExpression) {
                    // Marker at the line end: the literal starts fresh on the
                    // socket. Keep the marker in the text — parseFetch splices
                    // the literal at the marker's position.
                    text += String(pending[pending.startIndex..<m.upperBound])
                    let n = Self.literalSize(m, in: pending) ?? 0
                    if trace { FileHandle.standardError.write("IMAPTRACE  lit n=\(n) rx=\(rx.count)\n".data(using: .utf8)!) }
                    literals.append(try await readLiteral(n))
                    if trace { FileHandle.standardError.write("IMAPTRACE  lit got \(literals.last?.count ?? -1) rx=\(rx.count)\n".data(using: .utf8)!) }
                    pending = try await readLine(timeoutSeconds: timeoutSeconds)
                } else if let m = pending.range(of: #"\{\d+\}"#, options: .regularExpression) {
                    // Marker mid-line: the rest of this line starts the
                    // literal. A newline-free literal (a short ENVELOPE
                    // subject) leaves its FOLLOWING text on the same line,
                    // so only the first n bytes are the literal — the rest
                    // stays pending for the next scan. Byte-based: the
                    // literal's head may carry multi-byte UTF-8 (Cyrillic
                    // subjects), where character counts are not bytes.
                    let n = Self.literalSize(m, in: pending) ?? 0
                    if trace { FileHandle.standardError.write("IMAPTRACE  lit(mid) n=\(n) rx=\(rx.count)\n".data(using: .utf8)!) }
                    let before = String(pending[pending.startIndex..<m.upperBound])
                    let afterBytes = Data(String(pending[m.upperBound...]).utf8)
                    let take = min(n, afterBytes.count)
                    var data = Data(afterBytes.prefix(take))
                    if data.count < n { data += try await readLiteral(n - data.count) }
                    literals.append(data)
                    text += before
                    let restBytes = afterBytes.dropFirst(take)
                    pending = restBytes.isEmpty
                        ? try await readLine(timeoutSeconds: timeoutSeconds)
                        : String(decoding: restBytes, as: UTF8.self)
                } else {
                    text += pending
                    break
                }
            }
            // Under UID FETCH the response sequence number IS the UID — use it
            // when the server omits a UID item.
            let seqUID = Int(line.dropFirst().split(whereSeparator: { $0 == " " || $0 == "\t" }).first ?? "") ?? 0
            if trace { FileHandle.standardError.write("IMAPTRACE  parseFetch start\n".data(using: .utf8)!) }
            let parsed = parseFetch(prefix: text, literals: literals, seqUID: seqUID)
            if trace { FileHandle.standardError.write("IMAPTRACE  parseFetch done html=\(parsed.bodyHTML.count) text=\(parsed.bodyText.count)\n".data(using: .utf8)!) }
            out.append(parsed)
        }
    }

    /// The size n of a `{n}` literal marker found by range search in `s`.
    private static func literalSize(_ m: Range<String.Index>, in s: String) -> Int? {
        let digits = s[m].unicodeScalars.dropFirst().prefix(while: { CharacterSet.decimalDigits.contains($0) })
        return Int(String(digits))
    }

    /// True when a string is a bare `{n}` IMAP literal marker (the pre-
    /// v0.25.6 parser bug stored these as the raw source of messages whose
    /// FETCH carried two literals, so the source view showed nothing).
    static func isLiteralMarker(_ s: String) -> Bool {
        guard s.count >= 3, s.first == "{", s.last == "}" else { return false }
        let inner = s.dropFirst().dropLast()
        return !inner.isEmpty && inner.allSatisfy { $0.isNumber }
    }

    func store(uids: [Int], add: [String] = [], remove: [String] = [], silent: Bool = true) async throws {
        guard !uids.isEmpty else { return }
        let set = uids.map(String.init).joined(separator: ",")
        // SILENT rides on the FLAGS item, not the uidset: Dovecot parses
        // "UID STORE 5.SILENT" as a broken uidset (v0.19.0).
        let suffix = silent ? ".SILENT" : ""
        if !add.isEmpty {
            _ = try await command("UID STORE \(set) +FLAGS\(suffix) (\(add.joined(separator: " ")))")
        }
        if !remove.isEmpty {
            _ = try await command("UID STORE \(set) -FLAGS\(suffix) (\(remove.joined(separator: " ")))")
        }
    }

    func copy(uids: [Int], to mailbox: String) async throws -> Int? {
        guard let uid = uids.first, uids.count == 1 else { throw IMAPError.notConnected }
        let lines = try await command("UID COPY \(uid) \(Self.quote(mailbox))")
        guard let line = lines.last, let start = line.range(of: "[COPYUID ", options: .caseInsensitive) else { return nil }
        let parts = line[start.upperBound...].prefix { $0 != "]" }.split(separator: " ")
        guard parts.count == 3, Int(parts[1]) == uid else { return nil }
        return Int(parts[2])
    }

    /// IDLE: expects `+`, waits for one untagged event or the timeout, sends
    /// DONE, consumes the tagged OK. Returns observed untagged lines.
    func idle(waitSeconds: Int = 30) async throws -> [String] {
        await acquireConnection()
        do {
            let r = try await idleUnlocked(waitSeconds: waitSeconds)
            releaseConnection()
            return r
        } catch {
            releaseConnection()
            throw error
        }
    }

    private func idleUnlocked(waitSeconds: Int) async throws -> [String] {
        tagCounter += 1
        let tag = String(format: "A%04d", tagCounter)
        try await sendLine("\(tag) IDLE")
        let cont = try await readLine(timeoutSeconds: 30)
        guard cont.hasPrefix("+") else { throw IMAPError.malformed("IDLE continuation: \(cont)") }
        var observed: [String] = []
        let deadline = Date().addingTimeInterval(TimeInterval(waitSeconds))
        while Date() < deadline {
            let remaining = max(1, Int(deadline.timeIntervalSinceNow.rounded()))
            do {
                let line = try await readLine(timeoutSeconds: remaining)
                if line.hasPrefix(tag) { break }        // server ended IDLE itself
                observed.append(line)
                break                                    // one event is enough to wake
            } catch { break }                            // timeout → normal wake path
        }
        try await sendLine("DONE")
        while true {
            let line = try await readLine(timeoutSeconds: 30)
            if line.hasPrefix(tag + " ") { return observed }
            observed.append(line)
        }
    }

    func noop() async throws { _ = try await command("NOOP") }

    func logout() async throws {
        tagCounter += 1
        let tag = String(format: "A%04d", tagCounter)
        try? await sendLine("\(tag) LOGOUT")
        disconnect()
    }

    // MARK: Parsing helpers

    private func parseFetch(prefix: String, literals: [Data], seqUID: Int = 0) -> FetchedMessage {
        var m = FetchedMessage(uid: seqUID)
        guard let fetchRange = prefix.range(of: "FETCH") else { return m }
        let rest = String(prefix[fetchRange.upperBound...]).trimmingCharacters(in: .whitespaces)
        // Build the token stream, splicing each captured literal at its
        // `{n}` marker — in order, one per marker (a FETCH may carry several:
        // ENVELOPE strings plus the BODY payload).
        var tokens: [IMAPToken] = []
        var litIdx = 0
        var pos = rest.startIndex
        while let m2 = rest.range(of: #"\{\d+\}"#, options: .regularExpression, range: pos..<rest.endIndex) {
            tokens += tokenizeIMAP(String(rest[pos..<m2.lowerBound]))
            if litIdx < literals.count {
                tokens.append(.literal(literals[litIdx]))
                litIdx += 1
            }
            pos = m2.upperBound
        }
        tokens += tokenizeIMAP(String(rest[pos...]))

        var cur = TokenCursor(t: tokens)
        // Skip to the first listOpen (the FETCH data parens).
        while let p = cur.peek, case .listOpen = p { break }
        // Walk key/value pairs inside the parens.
        if cur.expectList() == false {
            // Some servers emit `* n FETCH (UID ...)` — expectList handles it;
            // otherwise parse flat.
        }
        while cur.peek != nil && !cur.atListClose() {
            guard case .atom(let key) = cur.peek else { cur.skip(); continue }
            switch key.uppercased() {
            case "UID":
                cur.skip()
                if let a = cur.atom() { m.uid = Int(a) ?? 0 }
            case "FLAGS":
                cur.skip()
                m.flags = parseFlagToken(&cur)
            case "RFC822.SIZE":
                cur.skip()
                if let a = cur.atom() { m.size = Int(a) ?? 0 }
            case "ENVELOPE":
                cur.skip()
                parseEnvelope(&cur, into: &m)
            case "BODY[]", "BODY.PEEK[]", "BODY":
                cur.skip()
                if case .literal(let data)? = cur.peek {
                    cur.skip()
                    m.raw = String(decoding: data, as: UTF8.self)
                    Self.parseMIME(data, into: &m)
                } else if let a = cur.atom(), !Self.isLiteralMarker(a) {
                    // A bare "{n}" atom is a literal marker that lost its
                    // bytes — storing it as raw would leave the source view
                    // showing the marker instead of the message.
                    m.raw = a
                    Self.parseMIME(Data(a.utf8), into: &m)
                }
            default:
                cur.skip()
            }
        }
        cur.expectClose()
        return m
    }

    private func parseFlagToken(_ cur: inout TokenCursor) -> [String] {
        guard cur.expectList() else {
            if let a = cur.atom() { return parseFlags(a) }
            return []
        }
        var flags: [String] = []
        while !cur.atListClose(), cur.peek != nil {
            if let a = cur.atom() { flags.append(a) } else { cur.skip() }
        }
        cur.expectClose()
        return flags
    }

    /// ENVELOPE slots, assigned BY SHAPE, not by position (v0.19.0): real
    /// Dovecot envelopes put a subject-ish string where the RFC wants the
    /// from-list and sprinkle NILs, so positional parsing stored "NIL" as
    /// every subject. Rule: date = first item; every list = one address
    /// group (from, sender, to, cc in order); `<>…>` string = message-id;
    /// the first other non-nil string = subject; the rest is in-reply-to
    /// noise.
    private func parseEnvelope(_ cur: inout TokenCursor, into m: inout FetchedMessage) {
        guard cur.expectList() else { return }
        var date = ""
        var lists: [[String]] = []
        var fieldIndex = 0
        var recipients: [String] = []
        var strs: [String] = []
        var first = true
        while let p = cur.peek, !cur.atListClose() {
            defer { fieldIndex += 1 }
            if case .listOpen = p {
                cur.skip()
                while !cur.atListClose(), cur.peek != nil {
                    if case .listOpen = cur.peek {
                        cur.skip()
                        var slots: [String] = []
                        while !cur.atListClose(), cur.peek != nil {
                            if case .literal(let bytes) = cur.peek { slots.append(Self.latin1(Array(bytes))); cur.skip() }
                            else if let t = cur.string() { slots.append(t) } else { cur.skip() }
                        }
                        cur.expectClose()
                        lists.append(slots)
                        if fieldIndex == 5 {
                            let (raw, email) = interpretAddress(slots)
                            let name = Self.decodeWords(Self.utf8ify(raw))
                            let label = name.contains(",") ? "\"\(name)\"" : name
                            if !email.isEmpty { recipients.append(label.isEmpty ? email : "\(label) <\(email)>") }
                        }
                    } else if cur.string() != nil {
                        continue
                    } else { cur.skip() }
                }
                cur.expectClose()
            } else if case .literal(let data) = p {
                cur.skip()
                if first { date = Self.latin1(Array(data)); first = false }
                else { strs.append(Self.latin1(Array(data))) }
            } else if let t = cur.string() {
                if first { date = t; first = false } else { strs.append(t) }
            } else { cur.skip() }
        }
        cur.expectClose()
        m.date = Self.utf8ify(date)
        if lists.count > 0 {
            let (n, a) = interpretAddress(lists[0])
            m.fromName = n
            m.fromAddress = a
        }
        if fieldIndex >= 10 {
            m.toAddress = recipients.joined(separator: ", ")
        } else if lists.count > 1, m.toAddress.isEmpty {
            // Shape-based: [0] = from, then sender (usually NIL on Dovecot,
            // so the next non-empty list is To), then To, then Cc.
            let toList = !lists[1].isEmpty ? lists[1]
                : (lists.count > 2 ? lists[2] : [])
            if !toList.isEmpty {
                let (n, a) = interpretAddress(toList)
                // ENVELOPE literals keep their RFC 2047 words raw (Dovecot
                // does not decode them), so decode like subject/from.
                m.toAddress = Self.decodeWords(n.isEmpty ? a : "\(n) <\(a)>")
            }
        }
        var subject = ""
        for raw in strs {
            let t = raw == "NIL" ? "" : raw
            if t.isEmpty { continue }
            if t.hasPrefix("<") && t.hasSuffix(">") && m.messageID.isEmpty {
                m.messageID = t
                continue
            }
            if subject.isEmpty { subject = t }
        }
        m.subject = Self.decodeWords(Self.utf8ify(subject))
        m.fromName = Self.decodeWords(Self.utf8ify(m.fromName))
    }

    /// from/to/cc/... = nil | "(" address ")" | "(" 1*address ")";
    /// address = (personal adomain mailbox) — 3 or 4 slots seen in the wild.
    private func parseAddressField(_ cur: inout TokenCursor, name: inout String, address: inout String) {
        if case .atom(let a)? = cur.peek, a.lowercased() == "nil" { cur.skip(); return }
        guard cur.expectList() else {
            if case .quoted(let q)? = cur.peek { cur.skip(); address = q }
            return
        }
        var names: [String] = []
        var addrs: [String] = []
        while let p = cur.peek, case .listOpen = p {
            cur.skip()
            var slots: [String] = []
            while !cur.atListClose(), cur.peek != nil {
                if let s = cur.string() { slots.append(s) } else { cur.skip() }
            }
            cur.expectClose()
            let (n, a) = interpretAddress(slots)
            if !a.isEmpty { addrs.append(a) }
            if !n.isEmpty { names.append(n) }
        }
        cur.expectClose()
        name = names.first ?? ""
        address = addrs.first ?? ""
    }

    /// (personal, adomain, mailbox) or (personal, adomain, mailbox, domain).
    private func interpretAddress(_ slots: [String]) -> (String, String) {
        let f = slots.map { $0.lowercased() == "nil" ? "" : $0 }
        if f.count >= 4 {
            let domain = f[3]
            return (f[0], domain.isEmpty ? f[2] : "\(f[2])@\(domain)")
        }
        if f.count == 3 {
            return (f[0], f[1].isEmpty ? f[2] : "\(f[2])@\(f[1])")
        }
        if f.count == 2 { return (f[0], f[1]) }
        return (f.first ?? "", "")
    }

    // MARK: MIME

    static func parseMIME(_ data: Data, into m: inout FetchedMessage) {
        let text = Self.latin1(Array(data))
        let sep = text.range(of: "\r\n\r\n") ?? text.range(of: "\n\n")
        let headerBlock: String
        let body: String
        if let sep {
            headerBlock = String(text[..<sep.lowerBound])
            body = String(text[sep.upperBound...])
        } else {
            headerBlock = text
            body = ""
        }
        let headers = Self.parseHeaders(headerBlock)
        // The To line of the reading pane (v0.20.0): the raw header wins —
        // it carries the recipients as written, fold-aware, and the ENVELOPE
        // address lists can be shorter than the header (2 slots in the
        // wild), so the header always replaces an envelope-derived value.
        if let to = headers.first(where: { $0.0 == "to" })?.1 {
            m.toAddress = Self.decodeWords(to)
        }
        let ctype = headers.first(where: { $0.0 == "content-type" })?.1 ?? "text/plain"
        if let boundary = Self.boundary(of: ctype) {
            Self.parseMultipart(body: body, boundaryName: boundary, into: &m, depth: 0)
        } else {
            Self.consumePart(headers: headers, body: body, charset: Self.charset(of: ctype), into: &m)
        }
    }

    static func parseHeaders(_ block: String) -> [(String, String)] {
        var out: [(String, String)] = []
        var current: (String, String)? = nil
        for raw in block.components(separatedBy: "\n") {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            if (line.hasPrefix(" ") || line.hasPrefix("\t")), var c = current {
                c.1 += " " + line.trimmingCharacters(in: .whitespaces)
                current = c
                continue
            }
            if let c = current { out.append(c) }
            guard let colon = line.firstIndex(of: ":") else { current = nil; continue }
            let name = String(line[..<colon]).lowercased().trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            current = (name, value)
        }
        if let c = current { out.append(c) }
        return out
    }

    static func boundary(of ctype: String) -> String? {
        guard ctype.lowercased().contains("multipart/") else { return nil }
        for part in ctype.components(separatedBy: ";") {
            let kv = part.trimmingCharacters(in: .whitespaces)
            if kv.lowercased().hasPrefix("boundary=") {
                var b = String(kv.dropFirst("boundary=".count))
                b = b.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                return b.isEmpty ? nil : b
            }
        }
        return nil
    }

    static func parseMultipart(body: String, boundaryName: String, into m: inout FetchedMessage, depth: Int) {
        guard depth < 6 else { return }
        let delim = "--" + boundaryName
        for rawPart in body.components(separatedBy: delim).dropFirst() {
            var p = rawPart
            // "\r\n" is ONE Character (a single grapheme cluster), so the
            // CRLF strip removes one grapheme — dropFirst(2) here ate the
            // CRLF plus the first letter of the header ("ontent-Type:…")
            // and every CRLF-delimited part lost its content-type.
            if p.hasPrefix("\r\n") { p = String(p.dropFirst(1)) }
            else if p.hasPrefix("\n") { p = String(p.dropFirst(1)) }
            if p.hasPrefix("--") { break }                    // closing delimiter
            if p.hasSuffix("\r\n") { p = String(p.dropLast(1)) }
            else if p.hasSuffix("\n") { p = String(p.dropLast(1)) }
            guard let sep = p.range(of: "\r\n\r\n") ?? p.range(of: "\n\n") else { continue }
            let headers = Self.parseHeaders(String(p[..<sep.lowerBound]))
            let pbody = String(p[sep.upperBound...])
            let ctype = headers.first(where: { $0.0 == "content-type" })?.1 ?? ""
            if let inner = Self.boundary(of: ctype) {
                Self.parseMultipart(body: pbody, boundaryName: inner, into: &m, depth: depth + 1)
            } else {
                Self.consumePart(headers: headers, body: pbody, charset: Self.charset(of: ctype), into: &m)
            }
        }
    }

    static func consumePart(headers: [(String, String)], body: String, charset: String,
                             into m: inout FetchedMessage) {
        let ctype = headers.first(where: { $0.0 == "content-type" })?.1 ?? "text/plain"
        let disposition = headers.first(where: { $0.0 == "content-disposition" })?.1 ?? ""
        var filename = ""
        for h in [disposition, ctype] {
            for kv in h.components(separatedBy: ";") {
                let t = kv.trimmingCharacters(in: .whitespaces)
                if t.lowercased().hasPrefix("filename=") {
                    filename = String(t.dropFirst("filename=".count))
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                }
            }
        }
        if !filename.isEmpty {
            let cte = headers.first(where: { $0.0 == "content-transfer-encoding" })?.1 ?? "7bit"
            let data = TransferEncoding.decode(Data(Self.latin1Bytes(body)), cte: cte)
            m.attachments.append(AttachmentPart(name: filename, mime: ctype, size: data.count, data: data))
            return
        }
        let lower = ctype.lowercased()
        // Transfer encoding first (v0.19.0: quoted-printable bodies used to
        // reach the reading pane with "=20"/"=3D" artifacts), then charset.
        let cte = headers.first(where: { $0.0 == "content-transfer-encoding" })?.1 ?? "7bit"
        let decoded = Self.decodeBytes(Array(TransferEncoding.decode(Data(Self.latin1Bytes(body)), cte: cte)), charset)
        if lower.contains("text/html"), m.bodyHTML.isEmpty { m.bodyHTML = decoded }
        else if lower.contains("text/plain"), m.bodyText.isEmpty { m.bodyText = decoded }
        else if lower.contains("text/"), m.bodyText.isEmpty { m.bodyText = decoded }
    }

    // MARK: Charsets and encoded words (v0.19.0)

    /// Byte-preserving decode. IMAP lines arrive in the server's charset
    /// (UTF-8 on Dovecot, koi8-r or windows-1251 elsewhere): decoding
    /// straight to UTF-8 would mangle bytes before the charset is known,
    /// so every line becomes latin1 (one char per byte) and each field is
    /// re-interpreted with its own charset downstream.
    static func latin1(_ bytes: [UInt8]) -> String {
        String(String.UnicodeScalarView(bytes.map { UnicodeScalar($0) }))
    }

    static func latin1Bytes(_ s: String) -> [UInt8] {
        s.unicodeScalars.compactMap { $0.value <= 0xFF ? UInt8($0.value) : nil }
    }

    /// Re-interpret byte-preserving characters (latin1 range) as UTF-8.
    static func utf8ify(_ s: String) -> String { decodeBytes(latin1Bytes(s), "utf-8") }

    static func decodeBytes(_ data: [UInt8], _ charset: String) -> String {
        let cs = charset.trimmingCharacters(in: .whitespaces).lowercased()
        if cs.isEmpty || cs == "utf-8" || cs == "utf8" || data.isEmpty {
            return String(decoding: data, as: UTF8.self)
        }
        let cfEnc = CFStringConvertIANACharSetNameToEncoding(cs as CFString)
        guard cfEnc != kCFStringEncodingInvalidId else {
            return String(decoding: data, as: UTF8.self)
        }
        return data.withUnsafeBufferPointer { buf in
            (CFStringCreateWithBytes(nil, buf.baseAddress, data.count, cfEnc, false) as String?)
        } ?? String(decoding: data, as: UTF8.self)
    }

    /// Body/header text held as latin1 chars: re-decode with its charset.
    static func fromCharset(_ s: String, _ charset: String) -> String {
        decodeBytes(latin1Bytes(s), charset)
    }

    /// RFC 2047 encoded words `=?charset?B|Q?text?=`. Whitespace between two
    /// encoded words is a separator, not part of the decoded text.
    /// Decodes RFC 2047 encoded words (`=?charset?B|Q?text?=`). Manual scan,
    /// not NSRegularExpression: ICU matched the word body but dropped the
    /// leading `=?` on multi-word headers, leaving "=?" artifacts (v0.19.0).
    /// Hex digit value of a character, or nil — Q-decode escape pairs.
    static func hexDigitValue(_ ch: Character) -> Int? {
        switch ch {
        case "0"..."9": return Int(String(ch), radix: 16)
        case "a"..."f": return Int(String(ch), radix: 16)
        case "A"..."F": return Int(String(ch), radix: 16)
        default: return nil
        }
    }

    static func decodeWords(_ s: String) -> String {
        guard s.contains("=?") else { return s }
        var out = ""
        var rest = Substring(s)
        while let start = rest.range(of: "=?"),
              let q1 = rest.range(of: "?", range: start.upperBound..<rest.endIndex) {
            let afterQ1 = rest[q1.upperBound...]
            guard let encEnd = afterQ1.range(of: "?") else {
                out += rest[start.lowerBound...]
                break
            }
            let charset = String(rest[start.upperBound..<q1.lowerBound])
            let encoding = String(afterQ1[afterQ1.startIndex..<encEnd.lowerBound]).uppercased()
            guard encoding == "B" || encoding == "Q" else {
                out += rest[start.lowerBound...]
                break
            }
            let afterEnc = afterQ1[encEnd.upperBound...]
            guard let q2 = afterEnc.range(of: "?=") else {
                out += rest[start.lowerBound...]
                break
            }
            let payload = String(afterEnc[afterEnc.startIndex..<q2.lowerBound])
            let bytes: [UInt8]
            if encoding == "B" {
                bytes = Array(Data(base64Encoded: payload) ?? Data())
            } else {
                var b: [UInt8] = []
                var it = payload.startIndex
                while it < payload.endIndex {
                    let c = payload[it]
                    if c == "_" { b.append(0x20); it = payload.index(after: it); continue }
                    if c == "=" {
                        // Two hex nibbles per escape: taking one turned
                        // "=D0" into 0x0D plus a literal '0', corrupting
                        // every Q-encoded multi-byte word (the 5 Jun 09:45
                        // mail's subject came out as control characters).
                        let h1 = payload.index(after: it)
                        guard h1 < payload.endIndex, let hi = Self.hexDigitValue(payload[h1]) else {
                            it = payload.index(after: it)
                            b.append(c.utf8.first ?? 0x3F); continue
                        }
                        let h2 = payload.index(after: h1)
                        guard h2 < payload.endIndex, let lo = Self.hexDigitValue(payload[h2]) else {
                            it = payload.index(after: it)
                            b.append(c.utf8.first ?? 0x3F); continue
                        }
                        b.append(UInt8(hi * 16 + lo))
                        it = payload.index(after: h2)
                        continue
                    }
                    b.append(c.utf8.first ?? 0x3F); it = payload.index(after: it)
                }
                bytes = b
            }
            let gap = rest[rest.startIndex..<start.lowerBound]
            // RFC 2822 unfolding: CRLF + following whitespace between two
            // encoded words disappears with the fold ("Загрузка_ли" + fold +
            // "чных" is one word, not two).
            if !gap.isEmpty {
                // Any whitespace-only gap between two encoded words is a fold:
                // RFC 2822 unfolding eats CRLF+WSP, and Dovecot's ENVELOPE
                // literals collapse the fold to a bare space before we see it.
                // Real spaces inside a word travel as Q-encodings (_), so a
                // whitespace gap never means "space" here.
                if gap.allSatisfy({ $0.isWhitespace }) {
                    // dropped
                } else {
                    out += String(gap)
                }
            }
            out += decodeBytes(bytes, charset)
            rest = afterEnc[q2.upperBound...]
        }
        out += rest
        return out
    }

    static func charset(of ctype: String) -> String {
        for part in ctype.components(separatedBy: ";") {
            let kv = part.trimmingCharacters(in: .whitespaces)
            if kv.lowercased().hasPrefix("charset=") {
                return String(kv.dropFirst("charset=".count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        return ""
    }

    // MARK: Small parse helpers

    private func parseFlags(_ s: String) -> [String] {
        s.split(whereSeparator: { " \t()".contains($0) })
            .map(String.init)
            .filter { !$0.isEmpty && $0.lowercased() != "nil" }
    }

    private func bracketValue(_ line: String, _ key: String) -> String? {
        guard let r = line.range(of: "[\(key) ") else { return nil }
        let rest = String(line[r.upperBound...])
        if rest.hasPrefix("(") {
            guard let end = rest.firstIndex(of: ")") else { return nil }
            return String(rest[..<end])
        }
        let end = rest.firstIndex(where: { $0 == "]" || $0 == " " }) ?? rest.endIndex
        return String(rest[..<end])
    }

    private func log(_ message: String, _ category: String) {
        LogStore.shared.append(category: category, message: message)
    }
}
