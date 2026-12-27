// POP3Client.swift — the second MailboxProvider (provider sprint, SPEC §1:
// "architecturally easy to add other later"). RFC 1939 line protocol on
// Network.framework, same plumbing as SMTPClient: banner, USER/PASS, STAT,
// LIST, UIDL, RETR, DELE, QUIT.
//
// POP3 is read-mostly: no folders (single INBOX), no server-side flags, no
// COPY/APPEND — the provider advertises that through POP3Capabilities and
// SyncEngine skips those writes instead of failing. Server uids are strings
// (UIDL); the store keys messages by Int uid, so a UIDL ↔ Int map is kept
// through the injected uidLookup/uidRecord closures (persisted in meta by
// AppContext), making uids stable across runs.
//
// TLS: implicit only (995 style); plain 110 without STLS. Enough for the
// mock and for the providers that still offer POP3+TLS.

import Foundation
import Network

final class POP3Client {
    let providerLabel: String = "pop3"
    var capabilities: ProviderCapabilities { POP3Capabilities() }
    var isConnected: Bool { lock.withLock { conn != nil } }

    private let host: String
    private let port: Int
    private let useTLS: Bool
    private let uidLookup: (String) -> Int?
    private let uidRecord: (String, Int) -> Void
    private let log: LogStore?

    private var conn: NWConnection?
    private var buffer = Data()
    private var pendingLines: [String] = []
    private var lineWaiter: ((String?) -> Void)?
    /// Guards buffer / pendingLines / lineWaiter (see drainLines).
    private let lock = NSLock()

    private var messageNumbers: [String: Int] = [:]
    private var uidlOrder: [String] = []
    private var intByUidl: [String: Int] = [:]
    private var uidlByInt: [Int: String] = [:]
    private var nextInt = 1
    private var pendingDeleted = Set<Int>()
    /// v0.18.0: accept missing/invalid server certificates (settings toggle).
    let ignoreCert: Bool

    init(firstUnused: Int = 1, host: String, port: Int, useTLS: Bool = false,
         uidLookup: @escaping (String) -> Int? = { _ in nil },
         uidRecord: @escaping (String, Int) -> Void = { _, _ in },
         log: LogStore? = nil,
         ignoreCert: Bool = true) {
        self.nextInt = firstUnused
        self.host = host
        self.port = port
        self.useTLS = useTLS
        self.uidLookup = uidLookup
        self.uidRecord = uidRecord
        self.log = log
        self.ignoreCert = ignoreCert
    }

    // MARK: Connection

    func connect(timeoutSeconds: Int = 30) async throws {
        var params: NWParameters = .tcp
        if useTLS {
            let opts = NWProtocolTLS.Options()
            if ignoreCert {
                sec_protocol_options_set_verify_block(opts.securityProtocolOptions, { _, _, complete in
                    complete(true)   // accept self-signed local servers
                }, DispatchQueue.global())
            }
            params = NWParameters(tls: opts)
        }
        guard let nwPort = NWEndpoint.Port(String(port)) else {
            throw MailboxError.notSupported("bad port \(port)")
        }
        let c = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        lock.withLock {
            buffer = Data()
            pendingLines = []
            lineWaiter = nil
            conn = c
        }
        c.receive(handler: { [weak self, weak c] data in
            guard let self, let c else { return }
            self.lock.withLock {
                guard self.conn === c else { return }
                if let data {
                    self.buffer.append(data)
                    self.drainLines()
                } else {
                    self.conn = nil
                    let waiter = self.lineWaiter
                    self.lineWaiter = nil
                    waiter?(nil)
                }
            }
        })
        c.start(queue: .global())
        // Banner arrives as the first line; callers expect connect() to have
        // consumed it so login() starts clean.
        let banner = try await readLine(timeout: timeoutSeconds)
        guard banner.hasPrefix("+OK") else { throw POP3Error.server(banner) }
        log?.append(category: "imap", message: "pop3: connected to \(host):\(port) (tls=\(useTLS))")
    }

    func disconnect() async {
        let socket = lock.withLock {
            let socket = conn
            conn = nil
            let waiter = lineWaiter
            lineWaiter = nil
            waiter?(nil)
            return socket
        }
        socket?.cancel()
    }

    func login(username: String, password: String) async throws {
        _ = try await command("USER \(username)", prefix: "+OK", timeout: 30)
        _ = try await command("PASS \(password)", prefix: "+OK", timeout: 30)
        log?.append(category: "imap", message: "pop3: logged in as \(username)")
    }

    // MARK: MailboxProvider surface

    func listMailboxes() async throws -> [IMAPMailbox] {
        [IMAPMailbox(name: "INBOX", attributes: ["\\Inbox"])]
    }

    func select(_ mailbox: String, examine: Bool = false) async throws -> SelectResult {
        _ = mailbox   // POP3 has exactly one mailbox
        let stat = try await command("STAT", prefix: "+OK", timeout: 30)
        let parts = stat.split(whereSeparator: { $0 == " " || $0 == "\t" })
        let exists = parts.count >= 2 ? (Int(parts[1]) ?? 0) : 0
        let recent = parts.count >= 3 ? (Int(parts[2]) ?? 0) : 0
        try await refreshUIDs()
        return SelectResult(exists: exists, recent: recent,
                            uidNext: nextInt, uidValidity: 1)
    }

    func searchUID(_ criteria: String) async throws -> [Int] {
        if uidlOrder.isEmpty { try await refreshUIDs() }
        switch criteria {
        case let c where c.hasPrefix("UID "):
            let spec = String(c.dropFirst(4))
            if let lo = Int(spec.split(separator: ":").first ?? ""), spec.contains(":*") {
                return uidlOrder.compactMap { intByUidl[$0] }.filter { $0 >= lo }
            }
            return uidlOrder.compactMap { intByUidl[$0] }
        default:
            return uidlOrder.compactMap { intByUidl[$0] }
        }
    }

    func fetch(uids: [Int], includeBody: Bool = false) async throws -> [FetchedMessage] {
        if uidlOrder.isEmpty { try await refreshUIDs() }
        var out: [FetchedMessage] = []
        for uid in uids {
            try Task.checkCancellation()
            guard let uidl = uidlByInt[uid] else { continue }
            let raw = try await retr(uidl)
            var m = Self.parseRFC822(uid: uid, raw: raw)
            m.flags = pendingDeleted.contains(uid) ? ["\\Deleted"] : []
            out.append(m)
        }
        return out
    }

    func store(uids: [Int], add: [String] = [], remove: [String] = [], silent: Bool = true) async throws {
        if add.contains("\\Deleted") { pendingDeleted.formUnion(uids) }
        if remove.contains("\\Deleted") { pendingDeleted.subtract(uids) }
    }

    func expunge() async throws {
        throw MailboxError.notSupported("POP3 expunge")
    }

    // MARK: UIDL map

    /// Pulls the server's UIDL list and (re)binds each UIDL to a stable Int
    /// uid through the injected closures. Returns the ordered uid list.
    private func refreshUIDs() async throws {
        try await command("UIDL", prefix: "+OK", timeout: 30)
        var numbers: [String: Int] = [:]
        var ordered: [String] = []
        while true {
            try Task.checkCancellation()
            let line = try await readLine(timeout: 10)
            if line == "." { break }
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard parts.count == 2, let n = Int(parts[0]), n > 0 else { throw POP3Error.server("Invalid UIDL") }
            let id = String(parts[1])
            numbers[id] = n
            ordered.append(id)
            if let existing = uidLookup(id) {
                intByUidl[id] = existing
                uidlByInt[existing] = id
                nextInt = max(nextInt, existing + 1)
            }
        }
        for id in ordered where intByUidl[id] == nil {
            intByUidl[id] = nextInt
            uidlByInt[nextInt] = id
            uidRecord(id, nextInt)
            nextInt += 1
        }
        uidlOrder = ordered
        messageNumbers = numbers
    }

    private func retr(_ uidl: String) async throws -> String {
        guard let number = messageNumbers[uidl] else { throw POP3Error.server("Missing message number") }
        guard let c = lock.withLock({ conn }) else { throw MailboxError.notSupported("not connected") }
        c.send(content: ("RETR \(number)\r\n").data(using: .utf8), completion: .contentProcessed { _ in })
        let cont = try await readLine(timeout: 60)
        guard cont.hasPrefix("+OK") else { throw POP3Error.server(cont) }
        var lines: [String] = []
        while true {
            let l = try await readLine(timeout: 60)
            if l == "." { break }
            lines.append(l.hasPrefix(".") ? String(l.dropFirst()) : l)
        }
        return lines.joined(separator: "\r\n")
    }

    // MARK: Line protocol

    private func drainLines() {
        // Caller holds lock so an old connection cannot feed a new reader.
        while true {
            guard let nl = buffer.firstIndex(of: 0x0A) else { break }
            var line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer = buffer.subdata(in: (nl + 1)..<buffer.endIndex)
            if line.last == 0x0D { line = line.subdata(in: line.startIndex..<(line.endIndex - 1)) }
            pendingLines.append(String(decoding: line, as: UTF8.self))
        }
        if let waiter = lineWaiter, !pendingLines.isEmpty {
            lineWaiter = nil
            waiter(pendingLines.removeFirst())
        }
    }

    private func readLine(timeout: Int) async throws -> String {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { cont in
            let id = UUID()
            let waiting = lock.withLock {
                if !pendingLines.isEmpty { cont.resume(returning: pendingLines.removeFirst()); return false }
                guard conn != nil else { cont.resume(throwing: CancellationError()); return false }
                waiterID = id
                lineWaiter = { text in
                    if let text { cont.resume(returning: text) }
                    else { cont.resume(throwing: CancellationError()) }
                }
                return true
            }
            guard waiting else { return }
            let deadline = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lock.withLock {
                    guard self.waiterID == id, self.lineWaiter != nil else { return }
                    self.lineWaiter = nil
                    self.conn?.cancel()
                    self.conn = nil
                    cont.resume(throwing: POP3Error.timeout("response line"))
                }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + Double(timeout), execute: deadline)
        }
    }

    private var waiterID: UUID?

    @discardableResult
    private func command(_ cmd: String, prefix: String, timeout: Int) async throws -> String {
        guard let c = lock.withLock({ conn }) else { throw MailboxError.notSupported("not connected") }
        c.send(content: (cmd + "\r\n").data(using: .utf8), completion: .contentProcessed { _ in })
        let line = try await readLine(timeout: timeout)
        guard line.hasPrefix(prefix) else { throw POP3Error.server(line) }
        return line
    }
}

enum POP3Error: Error, CustomStringConvertible {
    case timeout(String)
    case server(String)

    var description: String {
        switch self {
        case .timeout(let c): return "pop3: timeout waiting for \(c)"
        case .server(let m): return "pop3: \(m)"
        }
    }
}

private extension NWConnection {
    func receive(handler: @escaping (Data?) -> Void) {
        self.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
            if let data { handler(data) }
            if complete || error != nil { handler(nil) }
            else { self.receive(handler: handler) }
        }
    }
}

// MARK: - RFC 822 parsing (headers + multipart body)

extension POP3Client {
    static func parseRFC822(uid: Int, raw: String) -> FetchedMessage {
        var m = FetchedMessage(uid: uid)
        m.raw = raw
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        var parts = normalized.components(separatedBy: "\n\n")
        let headerBlock = parts.removeFirst()
        let bodyRaw = parts.joined(separator: "\n\n")

        // Unfold headers.
        var fields: [String: String] = [:]
        var current: String? = nil
        for line in headerBlock.components(separatedBy: "\n") {
            if (line.hasPrefix(" ") || line.hasPrefix("\t")), let cur = current {
                fields[cur] = (fields[cur] ?? "") + " " + line.trimmingCharacters(in: .whitespaces)
            } else if let colon = line.firstIndex(of: ":") {
                let key = String(line[line.startIndex..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                current = key
                fields[key] = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
        }

        m.subject = rfc2047Decode(fields["subject"] ?? "")
        let from = fields["from"] ?? ""
        let (fn, fa) = splitAddress(from)
        m.fromName = rfc2047Decode(fn)
        m.fromAddress = fa
        m.toAddress = rfc2047Decode(fields["to"] ?? "")
        m.date = fields["date"] ?? ""
        m.messageID = fields["message-id"] ?? ""

        let ctype = fields["content-type"] ?? "text/plain"
        m.contentType = ctype
        if ctype.lowercased().contains("multipart") {
            let boundary = boundaryParam(ctype) ?? ""
            var texts: [String: String] = [:]
            for part in bodyRaw.components(separatedBy: "--\(boundary)") {
                let p = part.trimmingCharacters(in: CharacterSet(charactersIn: "-\r\n"))
                guard !p.isEmpty, p.contains(":") else { continue }
                let sub = parseRFC822(uid: uid, raw: p)
                if texts["plain"] == nil, !sub.bodyText.isEmpty,
                   sub.contentType.lowercased().contains("text/plain") { texts["plain"] = sub.bodyText }
                if texts["html"] == nil, !sub.bodyHTML.isEmpty,
                   sub.contentType.lowercased().contains("text/html") { texts["html"] = sub.bodyHTML }
            }
            m.bodyText = texts["plain"] ?? ""
            m.bodyHTML = texts["html"] ?? ""
        } else {
            let cte = (fields["content-transfer-encoding"] ?? "7bit").lowercased()
            let decoded = decodeBody(bodyRaw, cte: cte)
            if ctype.lowercased().contains("text/html") { m.bodyHTML = decoded } else { m.bodyText = decoded }
        }
        m.size = raw.utf8.count
        return m
    }
}

private func boundaryParam(_ ctype: String) -> String? {
    for piece in ctype.components(separatedBy: ";") {
        let kv = piece.components(separatedBy: "=")
        guard kv.count == 2, kv[0].trimmingCharacters(in: .whitespaces).lowercased() == "boundary" else { continue }
        return kv[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    }
    return nil
}

private func splitAddress(_ field: String) -> (String, String) {
    let f = field.trimmingCharacters(in: .whitespaces)
    if let lt = f.firstIndex(of: "<") {
        let name = String(f[f.startIndex..<lt]).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        let addr = String(f[f.index(after: lt)...]).trimmingCharacters(in: CharacterSet(charactersIn: "> "))
        return (name, addr)
    }
    return ("", f)
}

private func decodeBody(_ body: String, cte: String) -> String {
    String(decoding: TransferEncoding.decode(body, cte: cte), as: UTF8.self)
}

private func rfc2047Decode(_ s: String) -> String {
    guard s.contains("=?") else { return s }
    var out = ""
    var rest = Substring(s)
    while let start = rest.range(of: "=?") {
        out += rest[rest.startIndex..<start.lowerBound]
        guard let end = rest.range(of: "?=", range: start.upperBound..<rest.endIndex) else {
            out += rest[start.lowerBound...]
            return out
        }
        let token = rest[rest.index(after: start.lowerBound)..<end.upperBound]
        // =?charset?B|Q?text?=
        let pieces = token.components(separatedBy: "?")
        if pieces.count >= 4 {
            let enc = pieces[2].uppercased()
            let payload = pieces[3]
            if enc == "B", let data = Data(base64Encoded: payload) {
                out += String(decoding: data, as: UTF8.self)
            } else if enc == "Q" {
                let q = payload.replacingOccurrences(of: "_", with: " ")
                    .replacingOccurrences(of: "=", with: "%")
                out += q.removingPercentEncoding ?? q
            } else {
                out += payload
            }
        } else {
            out += token
        }
        rest = rest[end.upperBound...]
    }
    out += rest
    return out
}
extension POP3Client: MailboxProvider {}
