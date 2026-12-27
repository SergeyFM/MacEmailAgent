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
        case "important": return "I learned that messages from \(who) like this one need attention."
        case "not_important": return "Messages like this from \(who) may not need attention."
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

    struct Statistics {
        struct Learning {
            var feedback = 0, eligible = 0, mixed = 0, corrected = 0
        }
        var learning: [AdaptiveLearning.Axis: Learning] = [:]
        var userMessages = 0, assistantMessages = 0, chatBytes = 0
    }

    func statistics() throws -> Statistics {
        var result = Statistics()
        for account in settings.settings.accounts {
            let index = try model(for: account.id)
            for axis in AdaptiveLearning.Axis.allCases {
                var totals = result.learning[axis] ?? .init()
                let kinds = axis == .spam ? ["spam", "not_spam"] : ["important", "not_important"]
                totals.feedback += try store.db.int("SELECT count(*) FROM examples WHERE account_id=?1 AND source!='agent' AND kind IN (?2,?3)") {
                    $0.bindText(account.id, 1)
                    $0.bindText(kinds[0], 2)
                    $0.bindText(kinds[1], 3)
                }
                for pattern in index.inspect(axis) {
                    if pattern.conflict { totals.mixed += 1 }
                    if pattern.eligible {
                        totals.eligible += 1
                        if pattern.rule.correction != nil { totals.corrected += 1 }
                    }
                }
                result.learning[axis] = totals
            }
        }
        result.userMessages = try store.db.int("SELECT count(*) FROM chat_messages WHERE role='user'")
        result.assistantMessages = try store.db.int("SELECT count(*) FROM chat_messages WHERE role='assistant'")
        result.chatBytes = try store.db.int("SELECT coalesce(sum(length(CAST(content AS BLOB))),0) FROM chat_messages")
        return result
    }

    private let patternLock = NSLock()
    private var models: [String: (revision: Int, model: AdaptiveLearning)] = [:]

    private func rules(_ account: String) throws -> AdaptiveLearning.Rules {
        guard let json = try store.meta("patternRules." + account) else { return [:] }
        return try JSONDecoder().decode(AdaptiveLearning.Rules.self, from: Data(json.utf8))
    }

    func setRule(_ rule: AdaptiveLearning.Rule, account: String, axis: AdaptiveLearning.Axis, key: String) throws {
        try patternLock.withLock {
            var updated = try rules(account)
            updated[axis.rawValue, default: [:]][key] = rule
            let json = try JSONEncoder().encode(updated)
            try store.setMeta("patternRules." + account, String(decoding: json, as: UTF8.self))
            models[account] = nil
        }
    }

    private func feedback(_ account: String, limit: Int) throws -> [ExampleRow] {
        try ["spam", "not_spam", "important", "not_important"].flatMap {
            try store.examples(kind: $0, accountID: account, limit: limit, feedbackOnly: true)
        }
    }

    private func revision(_ account: String) throws -> Int {
        try store.db.int("SELECT coalesce(max(id),0) FROM examples WHERE account_id=?1 AND source!='agent'") { $0.bindText(account, 1) }
    }

    func model(for account: String) throws -> AdaptiveLearning {
        try patternLock.withLock {
            let version = try revision(account)
            if let cached = models[account], cached.revision == version { return cached.model }
            let plan = try lastCompaction()?.accounts[account]
            let samples = try feedback(account, limit: plan == nil ? 500 : -1)
            let model = AdaptiveLearning(samples: samples, rules: try rules(account), plan: plan)
            models[account] = (version, model)
            return model
        }
    }

    struct Compaction: Codable {
        let date: Date
        var accounts: [String: AdaptiveLearning.Plan] = [:]
        var summary: String {
            let examples = accounts.values.reduce(0) { $0 + $1.examples }
            let merged = accounts.values.reduce(0) { $0 + $1.merged }
            let active = accounts.values.reduce(0) { $0 + $1.count }
            return "\(date.formatted(date: .abbreviated, time: .shortened)) · \(examples) examples · \(merged) merged · \(active) automatic patterns"
        }
    }
    private let runLock = NSLock()
    private var schedule: Timer?
    func lastCompaction() throws -> Compaction? {
        guard let data = try store.meta("learning.compaction.v1") else { return nil }
        return try JSONDecoder().decode(Compaction.self, from: Data(data.utf8))
    }

    /// Build off the UI thread, then swap the whole plan in one database write.
    /// No mailbox operations, model calls or edits to original instructions.
    func compact(now: Date = Date(), automatic: Bool = false) throws -> Compaction {
        func checkPermission() throws {
            try Task.checkCancellation()
            let snapshot = settings.settings
            if automatic && (!snapshot.llm.autoRun || !snapshot.prompts.compactDaily) {
                throw CancellationError()
            }
        }
        try checkPermission()
        guard runLock.try() else { throw AgentLoop.AgentError.simple("Learning analysis is already running.") }
        defer { runLock.unlock() }
        var result = Compaction(date: now)
        let accounts = settings.settings.accounts.map(\.id)
        var versions = [String: Int]()
        var controls = [String: String]()
        for account in accounts {
            try checkPermission()
            versions[account] = try revision(account)
            controls[account] = try store.meta("patternRules." + account) ?? ""
            let samples = try feedback(account, limit: -1)
            result.accounts[account] = try AdaptiveLearning.compact(samples, rules: rules(account), date: now)
        }
        let json = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        try patternLock.withLock {
            guard settings.settings.accounts.map(\.id) == accounts else {
                throw AgentLoop.AgentError.simple("Account list changed during analysis. Please retry.")
            }
            for id in accounts {
                guard try revision(id) == versions[id], (try store.meta("patternRules." + id) ?? "") == controls[id] else {
                    throw AgentLoop.AgentError.simple("Feedback changed during analysis. Please retry.")
                }
            }
            try checkPermission()
            try store.setMeta("learning.compaction.v1", json)
            models.removeAll()
        }
        log.append(category: "learning", message: "Compaction complete · " + result.summary)
        return result
    }

    static func due(last: Date, now: Date, hour: Int, calendar: Calendar = .current, completed: Bool = true) -> Bool {
        // A successful catch-up or manual analysis covers that local day.
        let after = completed ? (calendar.dateInterval(of: .day, for: last)?.end.addingTimeInterval(-1) ?? last) : last
        guard let next = calendar.nextDate(after: after, matching: DateComponents(hour: hour, minute: 0),
                                           matchingPolicy: .nextTime, repeatedTimePolicy: .first) else { return false }
        return next <= now
    }

    private var scheduledTask: Task<Void, Never>?
    @MainActor func updateSchedule(timerOn: Bool) {
        schedule?.invalidate()
        schedule = nil
        let config = settings.settings
        guard timerOn, config.llm.autoRun, config.prompts.compactDaily else {
            scheduledTask?.cancel()
            return
        }
        checkSchedule()
        let tick: @MainActor @Sendable () -> Void = { [weak self] in self?.checkSchedule() }
        schedule = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in tick() }
        }
    }

    @MainActor private func checkSchedule() {
        let config = settings.settings
        let prefs = config.prompts
        guard config.llm.autoRun, prefs.compactDaily, !config.accounts.isEmpty, scheduledTask == nil else { return }
        do {
            let now = Date()
            let key = "learning.scheduleStarted"
            let last: Date
            let completed = try lastCompaction()?.date
            if let date = completed { last = date }
            else if let raw = try store.meta(key), let timestamp = Double(raw) { last = Date(timeIntervalSince1970: timestamp) }
            else { try store.setMeta(key, String(now.timeIntervalSince1970)); return }
            guard Self.due(last: last, now: now, hour: prefs.compactHour, completed: completed != nil) else { return }
            scheduledTask = Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                do { _ = try self.compact(automatic: true) }
                catch is CancellationError { /* The timer or daily schedule was switched off. */ }
                catch { self.log.append(category: "learning", level: .warn, message: "Nightly analysis failed: \(error)") }
                await MainActor.run { self.scheduledTask = nil }
            }
        } catch { log.append(category: "learning", level: .warn, message: "Learning schedule unavailable: \(error)") }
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
