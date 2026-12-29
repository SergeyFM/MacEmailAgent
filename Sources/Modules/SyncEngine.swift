// IMAP identity is account + mailbox + UID within one UIDVALIDITY epoch.
// Different live deliveries may share a Message-ID.

import Foundation

actor SyncEngine {
    struct SyncReport: Equatable {
        var fetched = 0
        var newUIDs: [Int] = []
        var statusChanged: [Int] = []
        var error: String? = nil
    }

    struct MoveResult: Equatable {
        var ok: Bool
        var reason: String
        var destinationUID: Int? = nil
        var destinationMailbox: String? = nil
    }

    // Immutable, plain-class references: safe for the nonisolated mailbox
    // name resolvers the UI calls from synchronous table-cell code.
    nonisolated let store: MailStore
    nonisolated let settings: SettingsStore
    private let log: LogStore
    private let oauth: OAuthService
    // A selected mailbox is connection state. Keep SELECT and its dependent
    // commands together across actor suspension points, independently per account.
    private var held = Set<String>()
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private func acquire(_ id: String) async {
        if held.insert(id).inserted { return }
        await withCheckedContinuation { waiters[id, default: []].append($0) }
    }
    private func release(_ id: String) {
        if waiters[id]?.isEmpty == false { waiters[id]!.removeFirst().resume() }
        else { held.remove(id) }
    }

    private var connecting: [String: any MailboxProvider] = [:]
    private var clients: [String: any MailboxProvider] = [:]

    init(store: MailStore, settings: SettingsStore, log: LogStore, oauth: OAuthService) {
        self.store = store
        self.settings = settings
        self.log = log
        self.oauth = oauth
    }

    // MARK: Connections

    private func account(_ id: String) -> AccountSettings? {
        settings.settings.accounts.first { $0.id == id }
    }

    /// Provider seam (provider sprint): one connection cache, but the client
    /// is whatever protocol the account asks for. POP3 uid stability comes
    /// from the UIDL ↔ Int map persisted in meta.
    func client(for acc: AccountSettings) async throws -> any MailboxProvider {
        try Task.checkCancellation()
        if let c = clients[acc.id], await c.isConnected { try Task.checkCancellation(); return c }
        let c: any MailboxProvider
        if acc.provider == "pop3" {
            let prefix = "pop3.\(acc.id).uidl."
            let last = try store.mailboxRow(accountID: acc.id, name: "INBOX")?.lastUID ?? 0
            c = POP3Client(firstUnused: last + 1, host: acc.host, port: acc.port, useTLS: acc.useTLS,
                           uidLookup: { uidl in
                               if let saved = try? self.store.meta(prefix + uidl) { return Int(saved) }
                               guard last > 0, let legacy = try? self.store.meta("pop3.uidl.\(uidl)"),
                                     let n = Int(legacy), n <= last else { return nil }
                               try? self.store.setMeta(prefix + uidl, legacy)
                               return n
                           },
                           uidRecord: { uidl, n in
                               try? self.store.setMeta(prefix + uidl, String(n))
                           },
                           log: log,
                           ignoreCert: settings.settings.tlsIgnoreCertErrors)
        } else {
            c = IMAPClient(host: acc.host, port: acc.port, useTLS: acc.useTLS, ignoreCert: settings.settings.tlsIgnoreCertErrors)
        }
        try Task.checkCancellation()
        connecting[acc.id] = c
        defer { connecting[acc.id] = nil }
        try await c.connect(timeoutSeconds: 30)
        try Task.checkCancellation()
        if acc.authMethod == "oauth2" {
            let token = try await oauth.token(for: acc)
            try await c.xoauth2(username: acc.username, token: token)
        } else {
            try await c.login(username: acc.username, password: acc.password)
        }
        try Task.checkCancellation()
        guard connecting[acc.id] != nil else { throw CancellationError() }
        clients[acc.id] = c
        return c
    }

    func disconnect(accountID: String? = nil) async {
        let ids = accountID.map { Set([$0]) } ?? Set(clients.keys).union(connecting.keys)
        for id in ids {
            let active = clients.removeValue(forKey: id)
            let pending = connecting.removeValue(forKey: id)
            await active?.disconnect()
            await pending?.disconnect()
        }
    }

    // MARK: Mailbox name resolution

    // MailStore/SettingsStore are plain classes, so these are safe off-actor
    // (the UI reads spamMailbox from synchronous table-cell code).
    nonisolated func mailboxNames(accountID: String) -> [String] {
        (try? store.mailboxes(accountID: accountID).map(\.name)) ?? []
    }

    nonisolated func resolveMailbox(accountID: String, request: String) -> String? {
        guard !request.isEmpty else { return nil }
        let names = mailboxNames(accountID: accountID)
        if names.contains(request) { return request }
        if let matching = names.first(where: { $0.caseInsensitiveCompare(request) == .orderedSame }) { return matching }
        if ["spam", "junk"].contains(request.lowercased()) {
            let folder = spamMailbox(accountID: accountID)
            return names.contains(folder) ? folder : nil
        }
        if request.lowercased() == "trash" { return trashMailbox(accountID: accountID) }
        return nil
    }

    /// Never guess a destructive destination by substring. A provider can
    /// advertise a localized trash folder with the IMAP special-use flag.
    nonisolated func trashMailbox(accountID: String) -> String? {
        guard let acc = settings.settings.accounts.first(where: { $0.id == accountID }), acc.provider == "imap",
              let boxes = try? store.mailboxes(accountID: accountID) else { return nil }
        let usable = boxes.filter { !$0.attributes.lowercased().contains("\\noselect") }
        let configured = acc.trashFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        let exact = usable.first { $0.name.caseInsensitiveCompare(configured) == .orderedSame }
        let marked = usable.first { $0.attributes.lowercased().contains("\\trash") }
        let trash = exact ?? (configured.isEmpty || configured.lowercased() == "trash" ? marked : nil)
        guard let trash, !["INBOX", spamMailbox(accountID: accountID), acc.sentFolderName].contains(where: {
            $0.caseInsensitiveCompare(trash.name) == .orderedSame
        }), !trash.attributes.lowercased().contains("\\drafts"),
            !trash.attributes.lowercased().contains("\\sent"),
            !trash.attributes.lowercased().contains("\\junk") else { return nil }
        return trash.name
    }

    nonisolated func spamMailbox(accountID: String) -> String {
        let configured = settings.settings.accounts.first { $0.id == accountID }?.spamFolderName ?? ""
        return Self.spamTarget(configured: configured, boxes: (try? store.mailboxes(accountID: accountID)) ?? [])
    }

    nonisolated static func spamTarget(configured: String, boxes: [(name: String, attributes: String)]) -> String {
        let folders = boxes.filter { !$0.attributes.lowercased().contains("\\noselect") }
        let setting = configured.trimmingCharacters(in: .whitespacesAndNewlines)
        if !setting.isEmpty {
            if folders.contains(where: { $0.name == setting }) { return setting }
            return folders.first { $0.name.caseInsensitiveCompare(setting) == .orderedSame }?.name ?? setting
        }
        if let marked = folders.first(where: { $0.attributes.lowercased().contains("\\junk") }) { return marked.name }
        for name in ["junk", "spam", "junk email", "junk e-mail", "[gmail]/spam"] {
            if let match = folders.first(where: { $0.name.lowercased() == name }) { return match.name }
        }
        return "Junk"
    }

    // MARK: Initial sync

    /// Fetch active headers, limiting only Inbox. Existing mail starts Done.
    func initialSync(_ acc: AccountSettings) async throws -> SyncReport {
        await acquire(acc.id)
        defer { release(acc.id) }
        try Task.checkCancellation()
        let c = try await client(for: acc)
        let mailboxes = try await c.listMailboxes()
        for mb in mailboxes {
            try store.upsertMailbox(accountID: acc.id, name: mb.name,
                                    attributes: mb.attributes.joined(separator: " "),
                                    uidvalidity: 0, lastUID: 0)
        }
        log.append(category: "imap",
                   message: "account \(acc.id): \(mailboxes.count) mailboxes — \(mailboxes.map(\.name).joined(separator: ", "))")
        var report = SyncReport()
        // INBOX first, then junk/trash, then the rest alphabetically.
        let sorted = mailboxes.sorted { a, b in
            let rank = { (m: IMAPMailbox) -> Int in
                if m.name.caseInsensitiveCompare("INBOX") == .orderedSame { return 0 }
                if m.isSpam { return 1 }
                if m.isTrash { return 2 }
                return 3
            }
            return rank(a) < rank(b) || (rank(a) == rank(b) && a.name < b.name)
        }
        for mb in sorted where !mb.attributes.contains("\\Noselect") {
            try Task.checkCancellation()
            do {
                let selected = try await c.select(mb.name, examine: true)
                let all = try await c.searchUID(acc.provider == "imap" ? "UNDELETED" : "ALL").sorted()
                let limit = mb.name.caseInsensitiveCompare("INBOX") == .orderedSame ? acc.initialSyncLimit : all.count
                let uids = Array(all.suffix(max(1, limit)))
                guard !uids.isEmpty else {
                    try store.upsertMailbox(accountID: acc.id, name: mb.name,
                                            attributes: mb.attributes.joined(separator: " "),
                                            uidvalidity: selected.uidValidity, lastUID: max(0, selected.uidNext - 1))
                    continue
                }
                // Chunked: one 500-message FETCH is a ~350 KB single response;
                // in 100-uid batches the socket stays healthy and progress is
                // visible per batch (big-mailbox sprint).
                var fetched: [FetchedMessage] = []
                for start in stride(from: 0, to: uids.count, by: 100) {
                    try Task.checkCancellation()
                    let chunk = Array(uids[start..<min(start + 100, uids.count)])
                    // Headers first, bodies on click (v0.19.0): a real
                    // 40 MB inbox made a bodies-included first sync look
                    // like a hang; ensureBody fetches on selection.
                    fetched.append(contentsOf: try await c.fetch(uids: chunk, includeBody: false))
                }
                guard Set(uids).isSubset(of: Set(fetched.map(\.uid))) else {
                    throw AgentLoop.AgentError.simple("Incomplete initial fetch. Sync will retry.")
                }
                for f in fetched where !f.flags.contains(where: { $0.lowercased() == "\\deleted" }) {
                    try Task.checkCancellation()
                    var m = MailMessage(accountID: acc.id, uid: f.uid, mailbox: mb.name)
                    apply(f, to: &m)
                    m.snippet = snippet(of: m.bodyText.isEmpty ? m.bodyHTML : m.bodyText)
                    m.agentDone = true
                    m.agentDoneBy = "system"
                    try store.upsertMessage(m)
                    report.fetched += 1
                }
                try store.upsertMailbox(accountID: acc.id, name: mb.name,
                                        attributes: mb.attributes.joined(separator: " "),
                                        uidvalidity: selected.uidValidity, lastUID: max(selected.uidNext - 1, uids.max() ?? 0))
                log.append(category: "imap",
                           message: "initial sync \(acc.id)/\(mb.name): \(fetched.count) messages (uids \(uids.first ?? 0)...\(uids.last ?? 0))")
            } catch {
                report.error = "\(mb.name): \(error)"
                log.append(category: "errors", level: .warn,
                           message: "initial sync \(acc.id)/\(mb.name) failed: \(error)")
            }
        }
        return report
    }

    // MARK: Delta sync

    /// v0.25.4: transport-level failures (peer closed the socket) are worth
    /// one reconnect + retry; protocol/server errors are not.
    private func isDeadSocket(_ error: Error) -> Bool {
        if let e = error as? IMAPError {
            switch e {
            case .closed, .notConnected: return true
            default: return false
            }
        }
        return false
    }

    /// Reconcile membership by folder. Only new Inbox arrivals enter the queue.
    func deltaSync(_ acc: AccountSettings) async throws -> SyncReport {
        await acquire(acc.id)
        defer { release(acc.id) }
        try Task.checkCancellation()
        var c = try await client(for: acc)
        var report = SyncReport()
        var rows = try store.mailboxes(accountID: acc.id)
        if acc.provider == "imap" {
            let listed = try await c.listMailboxes()
            let known = Set(rows.map { $0.name })
            for box in listed where !known.contains(box.name) {
                try store.upsertMailbox(accountID: acc.id, name: box.name, attributes: box.attributes.joined(separator: " "), uidvalidity: 0, lastUID: 0)
            }
            rows = listed.map { ($0.name, $0.attributes.joined(separator: " ")) }
        }
        guard !rows.isEmpty else { return report }
        for row in rows {
            try Task.checkCancellation()
            // \Noselect mailboxes are store-side virtual folders (POP3 has no
            // server folders): re-syncing them as "new" queued the whole
            // mailbox for classification on every launch (v0.19.0).
            if row.attributes.contains("Noselect") { continue }
            // v0.25.4: a peer-closed socket used to poison the cached client
            // for the whole pass — every folder then failed with "socket is
            // not connected" on every pass, forever. IMAPClient now clears
            // `conn` on a dead socket; retry the folder once on a fresh
            // connection so a single pass self-heals.
            for attempt in 0...1 {
            do {
                let sel = try await c.select(row.name, examine: true)
                let previous = try store.mailboxRow(accountID: acc.id, name: row.name)
                if let valid = previous?.uidvalidity, valid > 0, sel.uidValidity > 0, valid != sel.uidValidity {
                    throw AgentLoop.AgentError.simple("Mailbox identity changed. Refresh the account cache before sorting.")
                }
                let lastUID = previous?.lastUID ?? 0
                let inbox = row.name.caseInsensitiveCompare("INBOX") == .orderedSame
                let baseline = lastUID == 0 && (previous?.uidvalidity ?? 0) == 0
                let uids: [Int]
                if acc.provider == "pop3" {
                    // POP3 filings are local. Never recreate moved messages in Inbox.
                    uids = try await c.searchUID("UID \(lastUID + 1):*").filter { $0 > lastUID }
                } else {
                    let live = Set(try await c.searchUID("ALL"))
                    guard !live.isEmpty || sel.exists == 0 else {
                        throw AgentLoop.AgentError.simple("Inconsistent mailbox count. Sync will retry.")
                    }
                    let deleted = Set(try await c.searchUID("DELETED"))
                    let flagged = Set(try await c.searchUID("FLAGGED"))
                    let cached = try store.cachedFlags(accountID: acc.id, mailbox: row.name)
                    let visible = live.subtracting(deleted).sorted()
                    // The initial limit applies to historical Inbox rows only.
                    // Never drop a burst of new arrivals larger than that limit.
                    let window = inbox ? max(1, acc.initialSyncLimit) : visible.count
                    let floor = visible.suffix(window).first ?? 0
                    uids = visible.filter { cached[$0] == nil && ($0 >= floor || (!baseline && $0 > lastUID)) }
                    for (uid, old) in cached {
                        try Task.checkCancellation()
                        guard live.contains(uid) else {
                            try store.deleteMessage(accountID: acc.id, mailbox: row.name, uid: uid)
                            continue
                        }
                        let flags = Set(old.map { $0.lowercased() })
                        guard deleted.contains(uid) != flags.contains("\\deleted") ||
                              flagged.contains(uid) != flags.contains("\\flagged") else { continue }
                        var updated = old.filter { !["\\flagged", "\\deleted"].contains($0.lowercased()) }
                        if flagged.contains(uid) { updated.append("\\Flagged") }
                        if deleted.contains(uid) { updated.append("\\Deleted") }
                        try store.setFlags(accountID: acc.id, uid: uid, flags: updated, mailbox: row.name)
                        report.statusChanged.append(uid)
                    }
                }
                for start in stride(from: 0, to: uids.count, by: 100) {
                    try Task.checkCancellation()
                    let chunk = Array(uids[start..<min(start + 100, uids.count)])
                    let fetched = try await c.fetch(uids: chunk, includeBody: false)
                    var missing = Set(chunk)
                    for f in fetched where missing.remove(f.uid) != nil {
                        try Task.checkCancellation()
                        if f.flags.contains(where: { $0.lowercased() == "\\deleted" }) { continue }
                        var m = MailMessage(accountID: acc.id, uid: f.uid, mailbox: row.name)
                        apply(f, to: &m)
                        m.snippet = snippet(of: m.bodyText.isEmpty ? m.bodyHTML : m.bodyText)
                        let arrival = inbox && !baseline && f.uid > lastUID
                        m.agentDone = !arrival
                        m.agentDoneBy = arrival ? "" : "system"
                        try store.upsertMessage(m)
                        if arrival { report.newUIDs.append(f.uid) }
                        report.fetched += 1
                    }
                    guard missing.isEmpty else {
                        throw AgentLoop.AgentError.simple("Incomplete fetch: \(missing.count) missing headers. Sync will retry.")
                    }
                }
                try store.upsertMailbox(accountID: acc.id, name: row.name, attributes: row.attributes,
                                        uidvalidity: sel.uidValidity,
                                        lastUID: max(uids.max() ?? lastUID, sel.uidNext - 1))
                break
            } catch {
                try Task.checkCancellation()
                if attempt == 0, isDeadSocket(error) {
                    c = try await client(for: acc)
                    continue
                }
                report.error = "\(row.name): \(error)"
                log.append(category: "errors", level: .warn,
                           message: "delta sync \(acc.id)/\(row.name) failed: \(error)")
            }
            }
        }
        return report
    }

    private func apply(_ f: FetchedMessage, to m: inout MailMessage) {
        m.subject = decodeMIMEWords(f.subject)
        m.sender = f.fromAddress
        m.senderName = decodeMIMEWords(f.fromName)
        m.to = f.toAddress
        m.date = f.date
        m.flags = f.flags
        m.size = f.size
        if !f.messageID.isEmpty { m.messageID = f.messageID }
        if !f.bodyText.isEmpty { m.bodyText = f.bodyText }
        if !f.bodyHTML.isEmpty { m.bodyHTML = f.bodyHTML }
        // v0.25.6: a fetch that still returns a bare "{n}" marker must not
        // clobber a good stored raw source.
        if !f.raw.isEmpty, !IMAPClient.isLiteralMarker(f.raw) { m.rawSource = f.raw }
        if !f.attachments.isEmpty {
            m.hasAttachments = true
            m.attachmentsJSON = encodeAttachments(f.attachments)
        }
    }

    // MARK: Delete sprint (SPEC §5.3)

    // Only the desktop folder menu supplies confirmation. Never register as an agent tool.
    func clearFolder(account: AccountSettings, folder: String,
                     confirm: @Sendable (Int) async throws -> Bool) async throws -> Int? {
        let preview = try await folderSnapshot(account, folder, approved: nil)
        guard try await confirm(preview.uids.count), !preview.uids.isEmpty else { return nil }
        _ = try await folderSnapshot(account, folder, approved: preview)
        log.append(category: "mail", message: "User cleared \(folder) · \(preview.uids.count) messages")
        return preview.uids.count
    }

    // Bulk cleanup is available only through the manual sidebar action.
    nonisolated static func cleanupTarget(_ box: IMAPMailbox, account: AccountSettings) -> Bool {
        let flags = Set(box.attributes.map { $0.lowercased() })
        let name = box.name.lowercased()
        let protected = ["inbox", "sent", "sent mail", "sent items", "drafts", "archive", "all mail",
                         account.sentFolderName.lowercased()]
        guard account.provider == "imap", !name.isEmpty, !protected.contains(name),
              flags.isDisjoint(with: ["\\noselect", "\\sent", "\\drafts", "\\all", "\\archive", "\\flagged", "\\important", "\\inbox"]),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        let configured = [account.trashFolderName, account.spamFolderName].map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return !flags.isDisjoint(with: ["\\trash", "\\junk", "\\spam"]) ||
            ["trash", "junk", "spam", "junk email", "junk e-mail", "[gmail]/spam", "[gmail]/trash"].contains(name) ||
            configured.contains(box.name)
    }

    struct CleanupPreview {
        fileprivate struct Entry {
            let account: AccountSettings
            let folder: String
            let snapshot: FolderSnapshot
        }
        fileprivate var entries = [Entry]()
        fileprivate(set) var skipped = [String]()
        var total: Int { entries.reduce(0) { $0 + $1.snapshot.uids.count } }
        var lines: [String] {
            entries.map { "\($0.account.id) · \($0.folder) — \($0.snapshot.uids.count)" }
        }
    }

    private func cleanupFolders(_ acc: AccountSettings) async throws -> [String] {
        await acquire(acc.id)
        defer { release(acc.id) }
        guard account(acc.id) == acc else { throw AgentLoop.AgentError.simple("Account changed.") }
        let c = try await client(for: acc)
        let boxes = try await c.listMailboxes()
        return Set(boxes.filter { Self.cleanupTarget($0, account: acc) }.map(\.name)).sorted()
    }

    func clearWasteFolders(confirm: @Sendable (CleanupPreview) async -> Bool) async throws -> [String]? {
        var preview = CleanupPreview()
        for acc in settings.settings.accounts where acc.provider == "imap" {
            try Task.checkCancellation()
            do {
                for folder in try await cleanupFolders(acc) {
                    do {
                        let snapshot = try await folderSnapshot(acc, folder, approved: nil)
                        preview.entries.append(.init(account: acc, folder: folder, snapshot: snapshot))
                    } catch { preview.skipped.append("\(acc.id) · \(folder) — \(error)") }
                }
            } catch { preview.skipped.append("\(acc.id) — \(error)") }
        }
        try Task.checkCancellation()
        guard await confirm(preview), preview.total > 0 else { return nil }
        var failures = [String]()
        for entry in preview.entries where !entry.snapshot.uids.isEmpty {
            try Task.checkCancellation()
            do {
                _ = try await folderSnapshot(entry.account, entry.folder, approved: entry.snapshot, cleanupOnly: true)
                log.append(category: "mail", message: "Emptied \(entry.account.id) · \(entry.folder) · \(entry.snapshot.uids.count) messages")
            } catch { failures.append("\(entry.account.id) · \(entry.folder) — \(error)") }
        }
        return failures
    }

    fileprivate struct FolderSnapshot {
        let validity: Int
        let uids: [Int]
    }

    // Release the account lock while the user is deciding. Revalidate under lock before STORE.
    private func folderSnapshot(_ acc: AccountSettings, _ folder: String,
                                approved: FolderSnapshot?, cleanupOnly: Bool = false) async throws -> FolderSnapshot {
        await acquire(acc.id)
        defer { release(acc.id) }
        try Task.checkCancellation()
        guard account(acc.id) == acc, acc.provider == "imap",
              !folder.contains("\r"), !folder.contains("\n"),
              let row = try store.mailboxRow(accountID: acc.id, name: folder),
              row.uidvalidity > 0, let box = try store.mailboxes(accountID: acc.id).first(where: { $0.name == folder }),
              !box.attributes.lowercased().contains("\\noselect"),
              let c = try await client(for: acc) as? IMAPClient else {
            throw AgentLoop.AgentError.simple("Check your IMAP account and sync this folder first.")
        }
        if cleanupOnly {
            let boxes = try await c.listMailboxes()
            guard boxes.contains(where: { $0.name == folder && Self.cleanupTarget($0, account: acc) }) else {
                throw AgentLoop.AgentError.simple("Folder role changed. Sync and retry.")
            }
        }
        let capabilities = try await c.command("CAPABILITY")
        guard capabilities.contains(where: { line in
            line.uppercased().hasPrefix("* CAPABILITY ") &&
            line.uppercased().split(separator: " ").contains(where: { $0 == "UIDPLUS" || $0 == "IMAP4REV2" })
        }) else { throw AgentLoop.AgentError.simple("This server does not support deleting only confirmed messages (UID EXPUNGE).") }
        let selected = try await c.select(folder, examine: approved == nil)
        let ids = Set(try await c.searchUID("ALL"))
        guard selected.uidValidity == row.uidvalidity, ids.count == selected.exists,
              account(acc.id) == acc else {
            throw AgentLoop.AgentError.simple("Folder or account changed. Sync and try again.")
        }
        let current = FolderSnapshot(validity: selected.uidValidity, uids: ids.sorted())
        guard let approved else { return current }
        guard !selected.readOnly, approved.validity == current.validity, approved.uids == current.uids else {
            throw AgentLoop.AgentError.simple("Folder changed or is read-only. Nothing deleted. Review it and try again.")
        }
        for start in stride(from: 0, to: current.uids.count, by: 250) {
            try Task.checkCancellation()
            let batch = Array(current.uids[start...].prefix(250))
            try await c.store(uids: batch, add: ["\\Deleted"], remove: [], silent: true)
            _ = try await c.command("UID EXPUNGE " + batch.map(String.init).joined(separator: ","))
        }
        let remaining = Set(try await c.searchUID("ALL"))
        for uid in ids.subtracting(remaining) {
            try store.deleteMessage(accountID: acc.id, mailbox: folder, uid: uid)
        }
        guard remaining.isDisjoint(with: ids) else {
            throw AgentLoop.AgentError.simple("Some confirmed messages remain on the server.")
        }
        return current
    }


    /// Only invoked for a user-confirmed Trash folder. For age-limited
    /// maintenance, unknown dates and uncached messages must be preserved.
    @discardableResult
    func expungeTrash(accountID: String, expectedFolder: String? = nil, olderThanDays: Int? = nil) async throws -> Int {
        await acquire(accountID)
        defer { release(accountID) }
        try Task.checkCancellation()
        guard let acc = account(accountID) else { return 0 }
        guard let trash = trashMailbox(accountID: acc.id), expectedFolder == nil || expectedFolder == trash else {
            throw AgentLoop.AgentError.simple("Choose an existing, separate Trash folder in Mailboxes.")
        }
        let c = try await client(for: acc)
        guard c.capabilities.canExpunge else { return 0 }
        let selection = try await c.select(trash, examine: false)
        let saved = try store.mailboxRow(accountID: acc.id, name: trash)?.uidvalidity ?? 0
        guard saved > 0, selection.uidValidity == saved else {
            throw AgentLoop.AgentError.simple("Trash folder identity changed. Sync before emptying it.")
        }
        let all = Set(try await c.searchUID("ALL"))
        var targets = all
        if let days = olderThanDays {
            let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
            let msgs = try store.messages(accountID: acc.id, mailbox: trash, includeDeleted: true, limit: -1)
            targets = Set(msgs.compactMap { m in
                guard let date = parseIMAPDate(m.date), date <= cutoff else { return nil }
                return m.uid
            }).intersection(all)
            guard Set(try await c.searchUID("DELETED")).isSubset(of: targets) else {
                throw AgentLoop.AgentError.simple("Trash contains other messages awaiting deletion. No changes made.")
            }
        }
        guard !targets.isEmpty else { return 0 }
        try Task.checkCancellation()
        try await c.store(uids: targets.sorted(), add: ["\\Deleted"], remove: [], silent: true)
        try Task.checkCancellation()
        _ = try await c.expunge()
        let removedUids = targets.subtracting(try await c.searchUID("ALL"))
        for uid in removedUids { try store.deleteMessage(accountID: acc.id, mailbox: trash, uid: uid) }
        log.append(category: "mail", message: "expunged \(removedUids.count) \\Deleted message(s) from \(trash)")
        return removedUids.count
    }

    // MARK: Body on demand

    private func selectChecked(_ client: any MailboxProvider, message m: MailMessage, readOnly: Bool) async throws {
        let selection = try await client.select(m.mailbox, examine: readOnly)
        let saved = try store.mailboxRow(accountID: m.accountID, name: m.mailbox)?.uidvalidity ?? 0
        guard saved == 0 || selection.uidValidity == saved else {
            throw AgentLoop.AgentError.simple("Mailbox identity changed. Sync before accessing this message.")
        }
        try Task.checkCancellation()
    }

    /// The caller holds the per-account lock. FETCH can contain unrelated
    /// unsolicited flag updates. Never pick the first response blindly.
    private func download(_ m: MailMessage, from c: any MailboxProvider) async throws -> MailMessage {
        try await selectChecked(c, message: m, readOnly: true)
        let fetched = try await c.fetch(uids: [m.uid], includeBody: true)
        try Task.checkCancellation()
        guard let f = fetched.first(where: { $0.uid == m.uid && !IMAPClient.isLiteralMarker($0.raw)
            && (!$0.raw.isEmpty || !$0.bodyText.isEmpty || !$0.bodyHTML.isEmpty) }),
              !f.flags.contains(where: { $0.lowercased() == "\\deleted" }) else {
            throw AgentLoop.AgentError.simple("Could not verify the downloaded message. Sync and retry.")
        }
        var fresh = m
        if !f.bodyText.isEmpty { fresh.bodyText = f.bodyText }
        if !f.bodyHTML.isEmpty { fresh.bodyHTML = f.bodyHTML }
        if !f.raw.isEmpty { fresh.rawSource = f.raw }
        fresh.repairShiftedHeaders()
        guard m.messageID.isEmpty || f.messageID.isEmpty || m.messageID == f.messageID || fresh.messageID == f.messageID else {
            throw AgentLoop.AgentError.simple("Could not verify the downloaded message. Sync and retry.")
        }
        if !f.attachments.isEmpty {
            fresh.hasAttachments = true
            fresh.attachmentsJSON = encodeAttachments(f.attachments)
        }
        fresh.snippet = snippet(of: fresh.bodyText.isEmpty ? fresh.bodyHTML : fresh.bodyText)
        try store.upsertMessage(fresh)
        log.append(category: "imap", message: "fetched body uid \(m.uid) in \(m.mailbox)")
        return fresh
    }

    @discardableResult
    func ensureBody(accountID: String, uid: Int, mailbox: String? = nil) async throws -> Bool {
        await acquire(accountID)
        defer { release(accountID) }
        try Task.checkCancellation()
        guard let m = try store.message(accountID: accountID, uid: uid, mailbox: mailbox), !m.isDeleted else { return false }
        if !m.bodyText.isEmpty || !m.bodyHTML.isEmpty ||
            (!m.rawSource.isEmpty && !IMAPClient.isLiteralMarker(m.rawSource)) { return true }
        guard let acc = account(accountID) else { return false }
        let c = try await client(for: acc)
        _ = try await download(m, from: c)
        return true
    }

    @discardableResult
    func ensureRawSource(accountID: String, uid: Int, mailbox: String? = nil) async -> String {
        await acquire(accountID)
        defer { release(accountID) }
        guard !Task.isCancelled, let m = try? store.message(accountID: accountID, uid: uid, mailbox: mailbox),
              !m.isDeleted, let acc = account(accountID) else { return "" }
        if !m.rawSource.isEmpty, !IMAPClient.isLiteralMarker(m.rawSource) { return m.rawSource }
        do {
            let c = try await client(for: acc)
            return try await download(m, from: c).rawSource
        } catch {
            log.append(category: "errors", level: .warn, message: "Source #\(m.shortHex) unavailable: \(error)")
            return ""
        }
    }

    func repairRawSources(accountID: String, limit: Int) async -> Int {
        guard let rows = try? store.messagesWithJunkRaw(accountID: accountID, limit: limit) else { return 0 }
        var fixed = 0
        for m in rows where !m.isDeleted {
            if Task.isCancelled { break }
            let raw = await ensureRawSource(accountID: accountID, uid: m.uid, mailbox: m.mailbox)
            if !raw.isEmpty && !IMAPClient.isLiteralMarker(raw) { fixed += 1 }
        }
        return fixed
    }

    // MARK: Move / flag (used by agent tools and the UI)

    /// Copy to target + \Deleted on source (never EXPUNGE → never delete).
    func moveMessage(accountID: String, uid: Int, mailbox: String? = nil, to request: String, automatic: Bool = false, expectedID: Int? = nil, exactFolder: Bool = false) async throws -> MoveResult {
        await acquire(accountID)
        defer { release(accountID) }
        try Task.checkCancellation()
        guard let acc = account(accountID) else { return .init(ok: false, reason: "unknown account \(accountID)") }
        guard var m = try store.message(accountID: accountID, uid: uid, mailbox: mailbox) else {
            return .init(ok: false, reason: "message \(uid) not found in store")
        }
        if let expectedID, m.shortID != expectedID { return .init(ok: false, reason: "Message changed. Sync and retry.") }
        // Spam goes to the account's OWN spam folder even when the provider
        // has no folders at all (POP3): the folder then lives in the store,
        // because the display folder IS the mailbox column.
        guard !m.isDeleted else { return .init(ok: false, reason: "Message already moved or deleted") }
        var target: String?
        if exactFolder {
            target = mailboxNames(accountID: accountID).contains(request) ? request : nil
        } else {
            target = request == "trash" ? trashMailbox(accountID: accountID) : resolveMailbox(accountID: accountID, request: request)
        }
        var localFolder = false
        if acc.provider == "pop3" && target == nil && (request == spamMailbox(accountID: accountID) || (!exactFolder && ["spam", "junk"].contains(request.lowercased()))) {
            let sp = spamMailbox(accountID: accountID)
            let known = (try? store.mailboxes(accountID: accountID)) ?? []
            localFolder = !known.contains { $0.name == sp }
            target = sp
        }
        guard let target else {
            return .init(ok: false, reason: "no mailbox matching \(request) on \(accountID)")
        }
        if automatic, let attributes = try store.mailboxes(accountID: accountID).first(where: { $0.name == target })?.attributes.lowercased(),
           ["\\sent", "\\drafts", "\\trash"].contains(where: { attributes.contains($0) }) {
            throw AgentLoop.AgentError.simple("Spam cannot point to Sent, Drafts or Trash.")
        }
        if automatic, target.caseInsensitiveCompare(spamMailbox(accountID: accountID)) != .orderedSame ||
            target.caseInsensitiveCompare("INBOX") == .orderedSame || target == trashMailbox(accountID: accountID) ||
            target.caseInsensitiveCompare(acc.sentFolderName) == .orderedSame ||
            target.caseInsensitiveCompare(acc.trashFolderName) == .orderedSame {
            throw AgentLoop.AgentError.simple("Choose a separate Spam folder for this mailbox.")
        }
        guard m.mailbox != target else {
            return .init(ok: false, reason: "uid \(uid) is already in \(target)")
        }
        if localFolder {
            try store.upsertMailbox(accountID: accountID, name: target, attributes: "\\Noselect",
                                    uidvalidity: 0, lastUID: 0)
            try store.setMailbox(accountID: accountID, uid: uid, from: m.mailbox, mailbox: target)
            m.mailbox = target
            log.append(category: "mail",
                       message: "moved uid \(uid) \(m.subject.isEmpty ? "(no subject)" : m.subject.prefix(60)) → \(target) (local spam folder, no server folders)")
            return .init(ok: true, reason: "moved uid \(uid) to \(target) (local)", destinationMailbox: target)
        }
        let c = try await client(for: acc)
        guard c.capabilities.canMove else {
            // v0.25.4: a provider without MOVE can still file a message into
            // a folder that lives in the store (the display folder IS the
            // mailbox column) — the local-spam-folder path above only ran
            // while the folder did not exist yet. Only a target the server
            // would have to know about stays put.
            let known = (try? store.mailboxes(accountID: accountID)) ?? []
            if known.contains(where: { $0.name == target }) {
                try store.setMailbox(accountID: accountID, uid: uid, from: m.mailbox, mailbox: target)
                m.mailbox = target
                log.append(category: "mail",
                           message: "moved uid \(uid) \(m.subject.isEmpty ? "(no subject)" : m.subject.prefix(60)) → \(target) (local move, provider has no MOVE)")
                return .init(ok: true, reason: "moved uid \(uid) to \(target) (local)", destinationMailbox: target)
            }
            log.append(category: "mail", level: .warn,
                       message: "provider \(c.providerLabel) cannot move — uid \(uid) stays in \(m.mailbox)")
            return .init(ok: false, reason: "provider \(c.providerLabel) cannot move messages")
        }
        try await selectChecked(c, message: m, readOnly: false)
        // A dropped reply can mean COPY succeeded. Never repeat it on a timer.
        let validity = try store.mailboxRow(accountID: accountID, name: m.mailbox)?.uidvalidity ?? 0
        let key = "pendingCopy." + (try JSONEncoder().encode([accountID, m.mailbox, String(validity), String(uid)])).base64EncodedString()
        if automatic, let prior = try store.meta(key) {
            throw AgentLoop.AgentError.simple("Unconfirmed move. Check \(prior) before manually moving this message.")
        }
        try Task.checkCancellation()
        try store.setMeta(key, target)
        guard let copiedUID = try await c.copy(uids: [uid], to: target) else {
            throw AgentLoop.AgentError.simple("Server omitted COPYUID. Source retained. Check destination before retrying.")
        }
        guard try store.message(accountID: accountID, uid: copiedUID, mailbox: target) == nil else {
            throw AgentLoop.AgentError.simple("Destination UID already cached. Source retained.")
        }
        try Task.checkCancellation()
        try await c.store(uids: [uid], add: ["\\Deleted"], remove: [], silent: true)
        let srcMailbox = m.mailbox
        m.mailbox = target
        m.flags = m.flags.filter { $0 != "\\Deleted" }
        try store.setMailbox(accountID: accountID, uid: uid, from: srcMailbox, mailbox: target, newUID: copiedUID)
        try? store.db.run("DELETE FROM meta WHERE key = ?1") { $0.bindText(key, 1) }
        log.append(category: "mail", message: "moved uid \(uid) \(m.subject.isEmpty ? "(no subject)" : m.subject.prefix(60)) → \(target)")
        return .init(ok: true, reason: "moved uid \(uid) to \(target)", destinationUID: copiedUID, destinationMailbox: target)
    }

    func markFlagged(accountID: String, uid: Int, mailbox: String? = nil, flagged: Bool, expectedID: Int? = nil, allowUnchanged: Bool = false) async throws -> MoveResult {
        await acquire(accountID)
        defer { release(accountID) }
        try Task.checkCancellation()
        guard let acc = account(accountID) else { return .init(ok: false, reason: "unknown account \(accountID)") }
        guard var m = try store.message(accountID: accountID, uid: uid, mailbox: mailbox) else {
            return .init(ok: false, reason: "message \(uid) not found in store")
        }
        guard !m.isDeleted else { return .init(ok: false, reason: "Message already moved or deleted") }
        if let expectedID, m.shortID != expectedID { return .init(ok: false, reason: "Message changed. Sync and retry.") }
        let hasFlag = m.isFlagged
        if hasFlag == flagged {
            if allowUnchanged { return .init(ok: true, reason: "Star already matches preference") }
            return .init(ok: false, reason: "uid \(uid) already \(flagged ? "flagged" : "unflagged")")
        }
        let c = try await client(for: acc)
        if !c.capabilities.canFlag {
            // Global processing: the flag is display state, so a folder-less
            // provider (POP3) still records it in the store.
            if flagged { m.flags.append("\\Flagged") } else { m.flags.removeAll { $0.lowercased() == "\\flagged" } }
            try store.setFlags(accountID: accountID, uid: uid, flags: m.flags, mailbox: m.mailbox)
            log.append(category: "mail",
                       message: "\(flagged ? "flagged" : "unflagged") uid \(uid) (local, provider cannot set flags)")
            return .init(ok: true, reason: flagged ? "uid \(uid) flagged (local)" : "uid \(uid) unflagged (local)")
        }
        try await selectChecked(c, message: m, readOnly: false)
        try await c.store(uids: [uid], add: flagged ? ["\\Flagged"] : [],
                          remove: flagged ? [] : ["\\Flagged"], silent: true)
        if flagged { m.flags.append("\\Flagged") } else { m.flags.removeAll { $0.lowercased() == "\\flagged" } }
        try store.setFlags(accountID: accountID, uid: uid, flags: m.flags, mailbox: m.mailbox)
        log.append(category: "mail", message: "\(flagged ? "flagged" : "unflagged") uid \(uid) (\(m.subject.prefix(60)))")
        return .init(ok: true, reason: flagged ? "uid \(uid) flagged" : "uid \(uid) unflagged")
    }

    // MARK: Formatting helpers

    func snippet(of text: String) -> String {
        let collapsed = text.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\t" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return String(collapsed.prefix(240))
    }

    /// Saves attachment files under <support>/attachments and returns JSON
    /// [{name, mime, size, path}].
    func encodeAttachments(_ parts: [AttachmentPart]) -> String {
        let root = URL(fileURLWithPath: store.db.path).deletingLastPathComponent().appendingPathComponent("attachments")
        var out: [[String: Any]] = []
        for part in parts {
            guard let data = part.data else { continue }
            // Per-part directories prevent same-name attachments from overwriting
            // each other, even across folders with identical numeric UIDs.
            let dir = root.appendingPathComponent(UUID().uuidString)
            let name = part.name.components(separatedBy: CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:")))
                .joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
            let safe = name.isEmpty || name == "." || name == ".." || name.utf8.count > 240 ? "attachment" : name
            let url = dir.appendingPathComponent(safe)
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try data.write(to: url, options: .withoutOverwriting)
                out.append(["name": safe, "mime": part.mime, "size": data.count, "path": url.path])
            } catch {
                log.append(category: "errors", level: .warn, message: "Attachment could not be cached: \(error.localizedDescription)")
            }
        }
        if let data = try? JSONSerialization.data(withJSONObject: out),
           let s = String(data: data, encoding: .utf8) { return s }
        return "[]"
    }

    /// Decodes RFC 2047 words: =?charset?B|Q?text?= in subjects/names.
    private func decodeMIMEWords(_ s: String) -> String {
        guard s.contains("=?") else { return s }
        var out = ""
        var rest = Substring(s)
        while let start = rest.range(of: "=?"), let qmark1 = rest.range(of: "?", range: start.upperBound..<rest.endIndex) {
            out += rest[rest.startIndex..<start.lowerBound]
            let afterEq = rest[qmark1.upperBound...]
            guard let encEnd = afterEq.range(of: "?") else { out += rest[start.lowerBound...]; break }
            let encoding = String(afterEq[afterEq.startIndex..<encEnd.lowerBound]).uppercased()
            let afterEnc = afterEq[encEnd.upperBound...]
            guard let qmark2 = afterEnc.range(of: "?=") else { out += rest[start.lowerBound...]; break }
            let payload = String(afterEnc[afterEnc.startIndex..<qmark2.lowerBound])
            let decoded: String?
            switch encoding {
            case "B":
                decoded = Data(base64Encoded: payload).flatMap { String(data: $0, encoding: .utf8) }
            case "Q":
                var bytes: [UInt8] = []
                var it = payload.makeIterator()
                while let ch = it.next() {
                    if ch == "_" { bytes.append(0x20) }
                    else if ch == "=", let h = it.next(), let h2 = it.next() {
                        if let byte = UInt8("\(h)\(h2)", radix: 16) { bytes.append(byte) }
                    } else { bytes.append(UInt8(ch.asciiValue ?? 63)) }
                }
                decoded = String(decoding: bytes, as: UTF8.self)
            default:
                decoded = payload
            }
            out += decoded ?? payload
            rest = afterEnc[qmark2.upperBound...]
        }
        out += rest
        return out
    }
}

/// Filesystem locations shared by the store and engine.
enum MailStoreSupportDirectory {
    static let liveRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/MacEmailAgent", isDirectory: true)
    static let root: URL = {
        guard let path = ProcessInfo.processInfo.environment["MEA_TEST_ROOT"], !path.isEmpty else { return liveRoot }
        return URL(fileURLWithPath: path, isDirectory: true)
    }()
    static let isTest = root.resolvingSymlinksInPath().standardizedFileURL.path != liveRoot.resolvingSymlinksInPath().standardizedFileURL.path
    static var attachments: URL { root.appendingPathComponent("attachments", isDirectory: true) }
}
