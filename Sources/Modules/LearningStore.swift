// LearningStore.swift — examples, notes, narration (SPEC §7).
// Every learned fact produces a narrated log line ("I learned that messages
// from <company> are not spam") so the user can see the agent's memory grow.

import Foundation
import CryptoKit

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

    static let didCompact = Notification.Name("MacEmailAgent.learningDidCompact")

    struct Footprint: Codable {
        var usableRules = 0
        var ruleBytes = 0  // old reports stored only pattern names
        var totalBytes = 0
        var peakBytes = 0
        var knowledgeBytes: Int?
        var tokens: Int?
        var peakTokens: Int?
        var used: Int?

        mutating func recordMatch(_ text: String, matches: Int, tokenizer: LearningTokens?) {
            let bytes = text.utf8.count
            let count = tokenizer?.count(text) ?? (bytes + 2) / 3
            totalBytes += bytes
            peakBytes = max(peakBytes, bytes)
            tokens = (tokens ?? 0) + count
            peakTokens = max(peakTokens ?? 0, count)
            used = (used ?? 0) + matches
        }
    }

    struct Comparison: Codable {
        var before = Footprint()
        var after = Footprint()
        var tested = 0
        let limit: Int
        var tokenizerID: String?

        var rows: [[String]] {
            let size: (Int?) -> String = { bytes in
                guard let bytes else { return "—" }
                var value = Double(bytes)
                var unit = "B"
                for next in ["KB", "MB", "GB"] where value >= 1000 {
                    value /= 1000
                    unit = next
                }
                return value.formatted(.number.precision(.fractionLength(0...2))) + " " + unit
            }
            func column(_ value: Footprint) -> [String] {
                let average: (Int) -> String = {
                    guard tested > 0 else { return "—" }
                    return (Double($0) / Double(tested)).formatted(.number.precision(.fractionLength(0...1)))
                }
                return [value.usableRules.formatted(), size(value.knowledgeBytes),
                        value.used.map(average) ?? "—",
                        average(value.tokens ?? ((value.totalBytes + 2) / 3)),
                        tested == 0 ? "—" : (value.peakTokens ?? ((value.peakBytes + 2) / 3)).formatted()]
            }
            let titles = ["Active rules", "Active knowledge base size", "Rules used per email · average",
                          "Learning tokens · average", "Learning tokens · peak"]
            let left = column(before), right = column(after)
            return titles.indices.map { [titles[$0], left[$0], right[$0]] }
        }
        var context: String {
            let basis = tokenizerID.map { "Local tokenizer · " + $0 } ?? "Estimated at 3 UTF-8 bytes per token"
            return "Based on \(tested.formatted()) feedback examples · up to \(limit) matches per agent\n" + basis
        }
    }

    struct Changes: Codable {
        var newExamples = 0, added = 0, removed = 0, modified = 0
        var text: String {
            if newExamples + added + removed + modified == 0 { return "No changes since the previous compaction." }
            return "Since previous run · \(newExamples) new example\(newExamples == 1 ? "" : "s") · rules: \(added) added, \(removed) removed, \(modified) modified"
        }
    }

    struct Compaction: Codable {
        let date: Date
        var accounts: [String: AdaptiveLearning.Plan] = [:]
        var comparison: Comparison?
        var signatures: [String: String]?
        var inputDigest: String?
        var changes: Changes?
        var lastSkipped: Date?
        var examples: Int { accounts.values.reduce(0) { $0 + $1.examples } }
        var details: String {
            var lines = ["\(examples.formatted()) feedback examples"]
            if let changes { lines.append(changes.text) }
            else { lines.append("No prior rule snapshot for comparison.") }
            if comparison?.after.knowledgeBytes == nil { lines.append("Rebuild to measure knowledge size and rule usage.") }
            if let lastSkipped, lastSkipped > date {
                lines.append("Checked \(lastSkipped.formatted(date: .abbreviated, time: .shortened)) · unchanged, rebuild skipped")
            }
            return lines.joined(separator: "\n")
        }
        var summary: String {
            "\(date.formatted(date: .abbreviated, time: .shortened)) · \(details)"
        }
        var diagnostics: String {
            var lines = ["Full history reviewed · \(examples) examples"]
            for id in accounts.keys.sorted() {
                guard let plan = accounts[id] else { continue }
                lines.append("\n\(id) · \(plan.examples) examples · \(plan.merged) overlapping candidates skipped")
                for axis in AdaptiveLearning.Axis.allCases {
                    let count = plan.keys[axis.rawValue]?.count ?? 0
                    let excluded = plan.excludedByLimit.map { String($0[axis.rawValue] ?? 0) } ?? "unknown"
                    lines.append("\(axis.rawValue) · \(count) of 128 automatic slots used · \(excluded) excluded by limit")
                }
            }
            lines.append("\nThese counts cover the full rebuild. Active rules also reflect manual corrections. Knowledge size measures encoded active rules and supporting evidence, excluding archived feedback and database overhead.")
            lines.append("Context measures matching guidance only. Email text, instructions and separate purpose comparisons are excluded. A dash means no measurement was saved.")
            return lines.joined(separator: "\n")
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
        let snapshot = settings.settings
        let accounts = snapshot.accounts.map(\.id)
        let filters = Guardrails(settings: SettingsStore(probe: snapshot))
        let previous = try lastCompaction()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        func digest(_ data: Data) -> String { Data(SHA256.hash(data: data)).base64EncodedString() }
        var comparison = Comparison(limit: snapshot.classification.fewShotExamples)
        var versions = [String: Int]()
        var controls = [String: String]()
        var inputs = [String: [ExampleRow]]()
        var fingerprints = ["rules-v1", snapshot.llm.activeModel, String(comparison.limit),
                            String(snapshot.prompts.learnSpam), String(snapshot.prompts.learnStars),
                            digest(try encoder.encode(snapshot.guardrails))]
        for account in accounts {
            try checkPermission()
            versions[account] = try revision(account)
            controls[account] = try store.meta("patternRules." + account) ?? ""
            let samples = try feedback(account, limit: -1)
            inputs[account] = samples
            fingerprints += [account, controls[account] ?? ""]
            for row in samples {
                fingerprints += [String(row.id), row.kind, row.sender, row.subject, row.snippet, row.source]
            }
        }
        result.inputDigest = digest(try encoder.encode(fingerprints))
        if automatic, var prior = previous, prior.inputDigest == result.inputDigest {
            try checkPermission()
            prior.lastSkipped = now
            try store.setMeta("learning.compaction.v1", String(decoding: try encoder.encode(prior), as: UTF8.self))
            log.append(category: "learning", message: "Compaction skipped · unchanged feedback and rules")
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didCompact, object: self) }
            return prior
        }
        let tokenizer = LearningTokens(model: snapshot.llm.activeModel)
        comparison.tokenizerID = tokenizer == nil ? nil : snapshot.llm.activeModel
        comparison.before.knowledgeBytes = 0
        comparison.after.knowledgeBytes = 0
        var signatures = [String: String]()
        var changes = Changes()
        for account in accounts {
            try checkPermission()
            let samples = inputs[account] ?? []
            let through = previous?.accounts[account]?.through ?? 0
            changes.newExamples += samples.filter { $0.id > through }.count
            let overrides = try rules(account)
            let before = try model(for: account)
            let plan = try AdaptiveLearning.compact(samples, rules: overrides, date: now)
            let after = AdaptiveLearning(samples: samples, rules: overrides, plan: plan)
            result.accounts[account] = plan
            let initial = try before.activeRecords()
            let final = try after.activeRecords()
            comparison.before.usableRules += initial.count
            comparison.after.usableRules += final.count
            comparison.before.knowledgeBytes! += initial.reduce(0) { $0 + $1.2.count }
            comparison.after.knowledgeBytes! += final.reduce(0) { $0 + $1.2.count }
            for (axis, key, record) in final {
                signatures[digest(try encoder.encode([account, axis, key]))] = digest(record)
            }
            for row in samples.sorted(by: { $0.id > $1.id }).prefix(100) {
                try checkPermission()
                let mail = MailMessage(accountID: account, uid: row.uid, subject: row.subject,
                                       sender: row.sender, snippet: row.snippet)
                func match(_ model: AdaptiveLearning) -> (text: String, comparison: String?, used: Int) {
                    model.promptEvidence(for: mail, preferences: snapshot.prompts,
                                         limit: comparison.limit, filters: filters)
                }
                let first = match(before), last = match(after)
                comparison.before.recordMatch(first.text, matches: first.used, tokenizer: tokenizer)
                comparison.after.recordMatch(last.text, matches: last.used, tokenizer: tokenizer)
                comparison.tested += 1
            }
        }
        result.signatures = signatures
        if let prior = previous?.signatures {
            let old = Set(prior.keys), new = Set(signatures.keys)
            changes.added = new.subtracting(old).count
            changes.removed = old.subtracting(new).count
            changes.modified = new.intersection(old).filter { prior[$0] != signatures[$0] }.count
            result.changes = changes
        }
        result.comparison = comparison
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
        if automatic {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Self.didCompact, object: self)
            }
        }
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
            let prior = try lastCompaction()
            let completed = prior?.lastSkipped ?? prior?.date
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

extension LearningStore {
    struct Trial {
        let before: AdaptiveLearning
        let after: AdaptiveLearning
        let test: [ExampleRow]
    }

    /// Keep all copies of the test messages out of both training sets. Use
    /// neutral Inbox prompts so that a Junk folder cannot disclose the label.
    static func trial(_ rows: [ExampleRow], controls: AdaptiveLearning.Rules, limit: Int = 12) throws -> Trial? {
        let ordered = rows.sorted { $0.id > $1.id }
        func identity(_ row: ExampleRow) -> [String] {
            [row.sender.lowercased(), row.subject.lowercased(), row.snippet.lowercased()]
        }
        let kinds = ["spam", "not_spam", "important", "not_important"]
        var chosen = [ExampleRow]()
        var held = Set<[String]>()
        let target = min(limit, max(1, rows.count / 5))
        while chosen.count < target {
            let count = chosen.count
            for kind in kinds where chosen.count < target {
                if let row = ordered.first(where: { $0.kind == kind && !held.contains(identity($0)) }) {
                    held.insert(identity(row))
                    chosen.append(row)
                }
            }
            if chosen.count == count { break }
        }
        let train = ordered.filter { !held.contains(identity($0)) }
        guard !chosen.isEmpty, train.count >= 3 else { return nil }
        // Keep disabled rules and forget boundaries, omit explicit verdict overrides.
        let rules = controls.mapValues { group in group.mapValues { rule in
            var clean = rule
            clean.correction = nil
            return clean
        }}
        let recent = kinds.flatMap { kind in train.filter { $0.kind == kind }.prefix(500) }
        let plan = try AdaptiveLearning.compact(train, rules: rules, date: Date())
        return Trial(before: AdaptiveLearning(samples: recent, rules: rules),
                     after: AdaptiveLearning(samples: train, rules: rules, plan: plan), test: chosen)
    }

    func evaluate(using loop: AgentLoop) async throws -> String {
        let snapshot = settings.settings
        var profile = snapshot.llm.activeProfile
        profile.preferLoadedModel = false
        var scores = [String: (before: Int, after: Int, total: Int)]()
        for account in snapshot.accounts {
            try Task.checkCancellation()
            guard let trial = try Self.trial(feedback(account.id, limit: -1), controls: rules(account.id)) else { continue }
            for row in trial.test {
                try Task.checkCancellation()
                let spam = ["spam", "not_spam"].contains(row.kind)
                guard spam ? snapshot.prompts.learnSpam : snapshot.prompts.learnStars else { continue }
                let mail = MailMessage(accountID: account.id, uid: row.uid, mailbox: "INBOX", subject: row.subject,
                                       sender: row.sender, senderName: row.senderName, snippet: row.snippet)
                func correct(_ model: AdaptiveLearning) async throws -> Int {
                    let verdict = try await loop.classify(mail, evaluation: (model, profile))
                    return (verdict.kind == (spam ? "spam" : "important")) == !row.kind.hasPrefix("not_") ? 1 : 0
                }
                let axis = spam ? "Spam" : "Attention"
                var score = scores[axis] ?? (0, 0, 0)
                score.before += try await correct(trial.before)
                score.after += try await correct(trial.after)
                score.total += 1
                scores[axis] = score
            }
        }
        guard !scores.isEmpty else { return "Not enough distinct feedback with learning enabled to compare." }
        var lines = ["Held-out accuracy · " + profile.model, "Uncompacted → compacted"]
        for axis in ["Spam", "Attention"] {
            guard let score = scores[axis] else { lines.append(axis + " · No test examples"); continue }
            func rate(_ n: Int) -> String {
                "\(n)/\(score.total) (" + (Double(n) / Double(score.total)).formatted(.percent.precision(.fractionLength(0))) + ")"
            }
            lines.append(axis + " · " + rate(score.before) + " → " + rate(score.after))
        }
        lines.append("Small sample of saved excerpts, separate from training. No changes were made to mail or learning.")
        return lines.joined(separator: "\n")
    }
}
