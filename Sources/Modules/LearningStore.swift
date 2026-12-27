// LearningStore.swift — examples, notes, narration (SPEC §7).
// Every learned fact produces a narrated log line ("I learned that messages
// from <company> are not spam") so the user can see the agent's memory grow.

import Foundation

final class LearningStore {
    private let store: MailStore
    private let settings: SettingsStore
    private let log: LogStore

    init(store: MailStore, settings: SettingsStore, log: LogStore) {
        self.store = store
        self.settings = settings
        self.log = log
    }

    /// Adds an example (deduplicated per kind+uid). Returns true when added.
    @discardableResult
    func addExample(kind: String, from m: MailMessage, source: String) throws -> Bool {
        let correction = ["user-move", "user-unmove", "user-flag"].contains(source)
        if !correction, try store.hasExample(kind: kind, accountID: m.accountID, uid: m.uid, mailbox: m.mailbox) { return false }
        if !correction {
            let opposite = ["spam": "not_spam", "not_spam": "spam", "important": "not_important", "not_important": "important"]
            if let other = opposite[kind], try store.hasExample(kind: other, accountID: m.accountID, uid: m.uid, mailbox: m.mailbox) { return false }
        }
        var e = ExampleRow()
        e.kind = kind
        e.accountID = m.accountID
        e.uid = m.uid
        e.mailbox = m.mailbox
        e.sender = m.sender
        e.senderName = m.senderName
        e.subject = m.subject
        e.snippet = String(m.snippet.prefix(200))
        e.source = source
        _ = try store.addExample(e)
        log.append(category: "learning", message: narration(kind: kind, m: m))
        return true
    }

    func narration(kind: String, m: MailMessage) -> String {
        let who = company(of: m)
        switch kind {
        case "spam": return "Saved #\(m.shortHex) from \(who) as a spam example."
        case "not_spam": return "Saved #\(m.shortHex) from \(who) as a legitimate example."
        case "important": return "I learned that messages from \(who) like this one are important."
        case "not_important": return "Messages like this from \(who) may be routine."
        default: return "I learned something about \(who)."
        }
    }

    /// Company/sender label for narration: email domain, else display name.
    func company(of m: MailMessage) -> String {
        if let at = m.sender.firstIndex(of: "@") {
            return String(m.sender[m.sender.index(after: at)...])
        }
        if !m.senderName.isEmpty { return m.senderName }
        return "an unknown sender"
    }

    func fewShot(kind: String, accountID: String?, limit: Int) -> [ExampleRow] {
        guard limit > 0 else { return [] }
        return (try? store.examples(kind: kind, accountID: accountID, limit: limit)) ?? []
    }

    /// "Learn from current mailbox" (SPEC v0.3 item 4 — explicit, never
    /// automatic): seeds examples from what the folders already contain.
    @discardableResult
    func learnFromCurrentMailbox(accountID: String) throws -> String {
        let seed = settings.settings.classification.seedLimit
        var counts: [String: Int] = [:]
        let configured = settings.settings.accounts.first { $0.id == accountID }?.spamFolderName ?? ""
        let boxes = try store.mailboxes(accountID: accountID)
        let spam = SyncEngine.spamTarget(configured: configured, boxes: boxes)
        for mb in boxes {
            let isSpamFolder = mb.name == spam
            guard isSpamFolder || mb.name.uppercased() == "INBOX" else { continue }
            let msgs = try store.messages(accountID: accountID, mailbox: mb.name, limit: seed)
            for m in msgs {
                try Task.checkCancellation()
                guard isSpamFolder || m.agentDone else { continue }
                let kind = isSpamFolder ? "spam" : "not_spam"
                if try addExample(kind: kind, from: m, source: "learn-existing") {
                    counts[kind, default: 0] += 1
                }
                if !isSpamFolder && m.isFlagged, try addExample(kind: "important", from: m, source: "learn-existing") {
                    counts["important", default: 0] += 1
                }
            }
        }
        let summary = counts.isEmpty
            ? "learn from current mailbox: nothing new (all messages already known)"
            : "learn from current mailbox: " + counts.sorted { $0.key < $1.key }.map { "\($0.value) × \($0.key)" }.joined(separator: ", ")
        log.append(category: "learning", message: summary)
        return summary
    }
}
