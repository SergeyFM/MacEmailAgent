// Classifiers.swift — spam heuristics from learned examples + prompt
// builders for the LLM pass (SPEC §7.1–7.2). Heuristic answers short-circuit
// the LLM entirely when material exists (minimal technical load, SPEC §1.3).

import Foundation

final class Classifiers {
    struct HeuristicResult {
        var pSpam: Double
        var reason: String
    }

    private let store: MailStore
    private let settings: SettingsStore
    private let log: LogStore
    /// v0.18.0: regex guardrails applied to every untrusted mail text before
    /// it joins a prompt (settings-configurable, no LLM involved).
    let guardrails: Guardrails

    init(store: MailStore, settings: SettingsStore, log: LogStore, guardrails: Guardrails? = nil) {
        self.store = store
        self.settings = settings
        self.log = log
        self.guardrails = guardrails ?? Guardrails(settings: settings)
    }

    /// Sender/domain-based spam rate from learned examples.
    /// nil = "no material yet" → the LLM judges with its own judgment.
    func heuristicSpam(accountID: String, sender: String, subject: String) -> HeuristicResult? {
        let c = settings.settings.classification
        let pos = (try? store.exampleCount(kind: "spam", accountID: accountID)) ?? 0
        let neg = (try? store.exampleCount(kind: "not_spam", accountID: accountID)) ?? 0
        guard pos + neg >= c.minExamplesForHeuristic else { return nil }
        let domain = domainOf(sender)
        var mPos = 0, mNeg = 0
        for e in (try? store.examples(kind: "spam", accountID: accountID, limit: 500)) ?? [] {
            if matches(e, domain: domain, sender: sender) { mPos += 1 }
        }
        for e in (try? store.examples(kind: "not_spam", accountID: accountID, limit: 500)) ?? [] {
            if matches(e, domain: domain, sender: sender) { mNeg += 1 }
        }
        guard mPos + mNeg > 0 else { return nil }
        let p = Double(mPos) / Double(mPos + mNeg)
        return HeuristicResult(pSpam: p, reason: "\(mPos) spam vs \(mNeg) not-spam examples from \(domain.isEmpty ? sender : domain)")
    }

    func domainOf(_ address: String) -> String {
        guard let at = address.firstIndex(of: "@") else { return "" }
        return String(address[address.index(after: at)...]).lowercased()
    }

    private func matches(_ e: ExampleRow, domain: String, sender: String) -> Bool {
        let eDomain = domainOf(e.sender)
        if !domain.isEmpty && eDomain == domain { return true }
        if e.sender.lowercased() == sender.lowercased() { return true }
        if !e.senderName.isEmpty && !domain.isEmpty && e.senderName.lowercased().contains(domain) { return true }
        return false
    }

    /// The single user message for the combined spam+importance LLM pass.
    /// Every mail-derived field passes through the guardrails first
    /// (v0.18.0); the fired rule names come back so the caller can log them.
    func classifyPromptUser(message m: MailMessage, spamExamples: [ExampleRow],
                            importantExamples: [ExampleRow], notes: [NoteRow]) -> (prompt: String, fired: [String], replacements: Int) {
        var fired: [String] = []
        var replacements = 0
        func guarded(_ text: String) -> String {
            let r = guardrails.apply(text)
            for f in r.fired where !fired.contains(f) { fired.append(f) }
            replacements += r.replacements
            return r.text
        }
        let fromLine = m.senderName.isEmpty ? m.sender : "\(m.senderName) <\(m.sender)>"
        var s = """
        Message to classify (uid \(m.uid), account mailbox \(guarded(m.mailbox))):
        From: \(guarded(fromLine))
        Date: \(guarded(m.date))
        Subject: \(guarded(m.subject.isEmpty ? "(no subject)" : m.subject))
        Snippet: \(guarded(m.snippet.isEmpty ? "(empty)" : m.snippet))

        """
        if !notes.isEmpty {
            s += "User notes about this exact message:\n"
            s += notes.map { "- [\($0.kind)] \($0.text)" }.joined(separator: "\n") + "\n\n"
        }
        if !spamExamples.isEmpty {
            s += "Known spam examples:\n"
            s += spamExamples.map { "- \(guarded($0.sender)) | \(guarded($0.subject))" }.joined(separator: "\n") + "\n\n"
        }
        if !importantExamples.isEmpty {
            s += "Examples needing attention:\n"
            s += importantExamples.map { "- \(guarded($0.sender)) | \(guarded($0.subject))" }.joined(separator: "\n") + "\n\n"
        }
        return (s, fired, replacements)
    }
}
