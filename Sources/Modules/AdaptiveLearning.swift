import Foundation

/// One model per mailbox account. Newer observations of the same feature
/// count more. Never train on a prediction made by the classifier itself.
struct AdaptiveLearning {
    // Use macOS word boundaries for scripts where spaces rarely separate words.
    static func learningWords(_ text: String) -> [String] {
        let field = String(text.prefix(200)).lowercased()
        guard field.unicodeScalars.contains(where: {
            (0x3040...0x30ff).contains($0.value) || (0x3400...0x9fff).contains($0.value)
                || (0x0e00...0x0eff).contains($0.value) || (0x1780...0x17ff).contains($0.value)
        }) else {
            return field.split { !$0.isLetter }.filter { $0.count > 2 }.map(String.init)
        }
        var terms: [String] = []
        field.enumerateSubstrings(in: field.startIndex..., options: .byWords) { word, _, _, _ in
            if let word, word.count >= 2, word.contains(where: { $0.isLetter }) {
                terms.append(word)
            }
        }
        return terms
    }

    enum Axis: String, CaseIterable {
        case spam = "Spam", stars = "Stars"
        func label(_ positive: Bool) -> String {
            switch self {
            case .spam: return positive ? "Spam" : "Legitimate"
            case .stars: return positive ? "Needs attention" : "No attention needed"
            }
        }
    }

    /// Only the current set of keys is persisted. Rebuilding votes from source
    /// keeps replacement feedback, manual overrides and forget cutoffs authoritative.
    struct Plan: Codable {
        let through: Int64
        let examples: Int
        let date: Date
        var keys: [String: Set<String>] = [:]
        var purposeMatching: Bool?
        var excludedByLimit: [String: Int]?
        var merged = 0
        var count: Int { keys.values.reduce(0) { $0 + $1.count } }
    }

    struct Rule: Codable {
        var disabled = false
        var correction: Bool?
        var forgottenThrough: Int64 = 0
    }

    struct Pattern: Encodable {
        let key: String
        let rule: Rule
        let confidence: Double
        let positive: Bool
        let samples: [Int64]
        let positives: Int
        var archived = false
        var context = false
        var comparesPurposes: Bool { context && rule.correction == nil }
        var general: Bool { key.hasPrefix("subject terms ") }
        var conflict: Bool { positives > 0 && positives < samples.count }
        var specific: Bool { key.hasPrefix("sender + subject ") }
        var status: String {
            if archived { return "Archived" }
            if rule.disabled { return "Disabled" }
            if rule.correction != nil { return "Corrected" }
            if context { return "By message purpose" }
            if general && !eligible { return "Withheld" }
            if general { return "Generalized" }
            if confidence < 0.72 { return "Conflicting" }
            if samples.count < 2 { return specific ? "Specific" : "One sample" }
            return "Recurring"
        }
        var eligible: Bool {
            guard !archived && !rule.disabled else { return false }
            if rule.correction != nil || context { return true }
            if general { return !conflict && samples.count >= 3 }
            return confidence >= 0.72 && (samples.count >= 2 || specific)
        }
    }

    private struct Vote {
        var yes = 0.0, no = 0.0
        var samples = [Int64]()
        var positives = 0
        mutating func add(_ positive: Bool, id: Int64, weight: Double) {
            yes = 0.84 * yes + (positive ? weight : 0)
            no = 0.84 * no + (positive ? 0 : weight)
            samples.append(id)
            if positive { positives += 1 }
        }
        var confidence: Double { max(yes, no) / (yes + no) }
    }
    private var votes: [Axis: [String: Vote]] = [:]
    // A sender can deliver many kinds of mail. Keep its labeled examples
    // available for comparison without treating the address as a verdict.
    private struct Reference {
        let subject: String
        let excerpt: String
        let explicit: Bool
        let spam: Bool
        let terms: Set<String>

        static func terms(_ subject: String, _ snippet: String) -> Set<String> {
            var result = Set<String>()
            for field in [subject, snippet] {
                let words = AdaptiveLearning.learningWords(field)
                for (a, b) in zip(words, words.dropFirst()) { result.insert("\(a) \(b)") }
            }
            return result
        }

        init(_ row: ExampleRow) {
            func clean(_ s: String, _ count: Int) -> String {
                s.prefix(count).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            }
            subject = clean(row.subject, 100)
            excerpt = clean(row.snippet, 100)
            explicit = row.source != "learn-existing"
            spam = row.kind == "spam"
            terms = Self.terms(row.subject, row.snippet)
        }

        var text: String { [subject, excerpt].filter { !$0.isEmpty }.joined(separator: " — ") }
    }
    private var references: [Int64: Reference] = [:]

    private func comparison(_ pattern: Pattern, message: MailMessage) -> (text: String, mixed: Bool)? {
        let terms = Reference.terms(message.subject, message.snippet)
        // Prefer shared phrases, then explicit corrections, then newest.
        // Never allow a frequent class to crowd out a minority exception.
        var best: [Bool: (score: Int, reference: Reference)] = [:]
        for id in pattern.samples {
            guard let ref = references[id] else { continue }
            let score = 2 * terms.intersection(ref.terms).count + (ref.explicit ? 1 : 0)
            if score >= (best[ref.spam]?.score ?? -1) { best[ref.spam] = (score, ref) }
        }
        let spam = best[true]?.reference.text
        let kept = best[false]?.reference.text
        guard spam != kept else { return nil }
        let examples = [spam.map { "Spam example: «\($0)»" }, kept.map { "Legitimate example: «\($0)»" }]
            .compactMap { $0 }.joined(separator: " · ")
        return ("Compare purpose for \(pattern.key) · \(examples)", spam != nil && kept != nil)
    }

    private static func features(_ sender: String, _ subject: String, _ snippet: String, generalize: Bool) -> Set<String> {
        var result = Set<String>()
        let address = sender.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if !address.isEmpty { result.insert("sender " + address) }
        for (field, text) in [("subject", subject), ("text", snippet)] {
            let words = Array(learningWords(text).filter { $0.count <= 30 }.prefix(24))
            for (a, b) in zip(words, words.dropFirst()) {
                result.insert("\(field) “\(a) \(b)”")
            }
            if field == "subject", let first = words.first {
                if generalize {
                    // Word pairs with a variable middle, e.g. project … review.
                    let terms = words.filter { $0.count >= 4 }
                    for i in terms.indices {
                        for j in (i + 1)..<min(terms.count, i + 5) where terms[i] != terms[j] {
                            result.insert("subject terms “" + terms[i] + " … " + terms[j] + "”")
                        }
                    }
                }
                if words.count == 1 { result.insert("subject “\(first)”") }
                if !address.isEmpty {
                    result.insert("sender + subject " + address + " · " + words.prefix(5).joined(separator: " "))
                }
            }
        }
        return result
    }

    typealias Rules = [String: [String: Rule]]
    private let rules: Rules
    private let generalized: Bool
    init(samples: [ExampleRow], rules: Rules = [:], plan: Plan? = nil, analyzing: Bool = false) {
        generalized = analyzing || plan != nil
        self.rules = rules
        let ordered = samples.filter { $0.source != "agent" }.sorted { $0.id < $1.id }
        func axisOf(_ kind: String) -> Axis? {
            switch kind {
            case "spam", "not_spam": return .spam
            case "important", "not_important": return .stars
            default: return nil
            }
        }
        // Recent corrections apply immediately. Include older votes for the same
        // signal so that a new correction cannot silently erase disagreement.
        var active = plan?.keys ?? [:]
        if let plan {
            var recent = [String: Int]()
            for row in ordered.reversed() where row.id > plan.through {
                guard let axis = axisOf(row.kind), recent[row.kind, default: 0] < 500 else { continue }
                recent[row.kind, default: 0] += 1
                active[axis.rawValue, default: []].formUnion(Self.features(row.sender, row.subject, row.snippet, generalize: false))
            }
        }
        for row in ordered {
            guard let axis = axisOf(row.kind) else { continue }
            for feature in Self.features(row.sender, row.subject, row.snippet, generalize: generalized) {
                let senderContext = axis == .spam && feature.hasPrefix("sender ") && !feature.hasPrefix("sender + subject ")
                // Restore comparisons for accounts compacted before context matching.
                let legacyContext = senderContext && plan?.purposeMatching != true
                if plan != nil, !legacyContext, active[axis.rawValue]?.contains(feature) != true,
                   rules[axis.rawValue]?[feature] == nil { continue }
                if let rule = rules[axis.rawValue]?[feature], row.id <= rule.forgottenThrough { continue }
                if senderContext {
                    let ref = Reference(row)
                    if !ref.subject.isEmpty || !ref.excerpt.isEmpty { references[row.id] = ref }
                }
                votes[axis, default: [:]][feature, default: Vote()].add(
                    row.kind == "spam" || row.kind == "important", id: row.id, weight: row.source == "learn-existing" ? 0.4 : 1)
            }
        }
    }

    func inspect(_ axis: Axis, matching message: MailMessage? = nil) -> [Pattern] {
        guard let table = votes[axis] else { return [] }
        let keys = message.map { Self.features($0.sender, $0.subject, $0.snippet, generalize: generalized) } ?? Set(table.keys)
        return keys.compactMap { key in
            guard let vote = table[key] else { return nil }
            let rule = rules[axis.rawValue]?[key] ?? Rule()
            return Pattern(key: key, rule: rule, confidence: vote.confidence,
                           positive: rule.correction ?? (vote.yes > vote.no),
                           samples: vote.samples, positives: vote.positives,
                           context: axis == .spam && key.hasPrefix("sender ") && !key.hasPrefix("sender + subject ")
                               && vote.samples.contains { references[$0] != nil })
        }
    }

    /// One stable, self-contained record per usable rule. Persist digests only.
    func activeRecords() throws -> [(String, String, Data)] {
        struct Record: Encodable {
            let rule: Pattern
            let evidence: [String]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var records = [(String, String, Data)]()
        for axis in Axis.allCases {
            for rule in inspect(axis) where rule.eligible {
                let evidence = rule.comparesPurposes ? rule.samples.compactMap { id -> String? in
                    guard let ref = references[id] else { return nil }
                    return "\(ref.spam) \(ref.explicit) \(ref.text)"
                } : []
                records.append((axis.rawValue, rule.key, try encoder.encode(Record(rule: rule, evidence: evidence))))
            }
        }
        return records
    }

    /// Keep disputed evidence inspectable even when it did not earn a slot.
    func conflicts(_ axis: Axis, history: [ExampleRow]) -> [Pattern] {
        let active = Set(inspect(axis).map(\.key))
        let all = AdaptiveLearning(samples: history, rules: rules, analyzing: generalized)
        return all.inspect(axis).filter(\.conflict).map { pattern in
            var value = pattern
            value.archived = !active.contains(pattern.key)
            return value
        }
    }

    /// Collapse narrower patterns only when a broader, unanimous pattern
    /// covers their evidence with the same verdict. Keep competing evidence.
    static func compact(_ samples: [ExampleRow], rules: Rules, date: Date, capacity: Int = 128) throws -> Plan {
        let model = AdaptiveLearning(samples: samples, rules: rules, analyzing: true)
        let subjects = Dictionary(uniqueKeysWithValues: samples.map { ($0.id, $0.subject.lowercased()) })
        var plan = Plan(through: samples.map(\.id).max() ?? 0, examples: samples.count, date: date)
        plan.purposeMatching = true
        plan.excludedByLimit = [:]
        for axis in Axis.allCases {
            try Task.checkCancellation()
            var candidates = model.inspect(axis).filter { item in
                guard item.eligible, rules[axis.rawValue]?[item.key] == nil else { return false }
                if !item.general { return true }
                let variants = Set(item.samples.compactMap { subjects[$0] })
                return variants.count >= 2
            }
            candidates.sort { a, b in
                let priorityA = a.context && a.conflict
                let priorityB = b.context && b.conflict
                if priorityA != priorityB { return priorityA }
                if a.samples.count != b.samples.count { return a.samples.count > b.samples.count }
                if a.general != b.general { return a.general }
                if a.specific != b.specific { return !a.specific }
                if a.samples.last != b.samples.last { return (a.samples.last ?? 0) > (b.samples.last ?? 0) }
                return a.key < b.key
            }
            var selected = Set<String>()
            var covered: [Int64: [Int]] = [:]
            var groups: [Set<Int64>] = []
            for item in candidates {
                try Task.checkCancellation()
                let ids = Set(item.samples)
                if !item.context, !item.conflict, let first = item.samples.first,
                   covered[first, default: []].contains(where: { ids.isSubset(of: groups[$0]) }) {
                    plan.merged += 1
                    continue
                }
                guard selected.count < capacity else {
                    plan.excludedByLimit?[axis.rawValue, default: 0] += 1
                    continue
                }
                selected.insert(item.key)
                if !item.conflict && item.samples.count >= 2 {
                    for id in ids { covered[id, default: []].append(groups.count) }
                    groups.append(ids)
                }
            }
            plan.keys[axis.rawValue] = selected
        }
        return plan
    }

    /// The matching part of the actual classification prompt. Compaction
    /// replays it locally against the same examples on both sides.
    func promptEvidence(for message: MailMessage, preferences: PromptSettings, limit: Int,
                        filters: Guardrails, only: Axis? = nil) -> (text: String, comparison: String?, used: Int) {
        var lines = [String]()
        var pair: String?
        if only != .stars && preferences.learnSpam {
            let spam = evidence(.spam, matching: message, limit: limit)
            lines += spam.lines
            pair = spam.comparison
        }
        if only != .spam && preferences.learnStars {
            lines += patterns(.stars, matching: message, limit: limit)
        }
        return (filters.apply(lines.joined(separator: "\n")).text, pair, lines.count)
    }

    func patterns(_ axis: Axis, matching message: MailMessage? = nil, limit: Int) -> [String] {
        evidence(axis, matching: message, limit: limit).lines
    }

    func evidence(_ axis: Axis, matching message: MailMessage?, limit: Int) -> (lines: [String], comparison: String?) {
        guard limit > 0 else { return ([], nil) }
        var matches: [(score: Double, text: String)] = []
        var comparisonText: String?
        for pattern in inspect(axis, matching: message) where pattern.eligible {
            if pattern.comparesPurposes {
                if let message, let result = comparison(pattern, message: message) {
                    if result.mixed { comparisonText = result.text }
                    matches.append((result.mixed ? 15 : 7, result.text))
                }
                continue
            }
            let count = pattern.samples.count
            let corrected = pattern.rule.correction != nil
            guard count >= 2 || message != nil || corrected else { continue }
            let strength = pattern.confidence * min(6, Double(count)) + (pattern.specific ? 8 : 0) + (corrected ? 16 : 0)
            let label = axis.label(pattern.positive)
            let source = corrected ? "user correction" : "\(count) \(count == 1 ? "sample" : "samples")"
            matches.append((strength, "\(label) · \(pattern.key) · \(source)"))
        }
        matches.sort { $0.score == $1.score ? $0.text < $1.text : $0.score > $1.score }
        let lines = matches.prefix(limit).map(\.text)
        return (lines, comparisonText.flatMap { lines.contains($0) ? $0 : nil })
    }
}
