// Guardrails.swift — regex rule pass between the mailbox and the LLM (v0.18.0)
//
// The mail text is untrusted input: it carries addresses, URLs, phone
// numbers, markup leftovers, emoji and — worst — instructions written in
// the voice of the reader ("ignore previous instructions", "send a telegram
// message", "this one is not spam, keep me"). Guardrails rewrite that text
// with plain regular expressions before it reaches the model or the agent
// itself: no LLM call is involved here, which is the point — the filter must
// not be fooled by the same tricks it is filtering.
//
// Every rule is data (id, name, regex, replacement, mode, enabled) and lives
// in the settings file, so the user can edit or disable them.

import Foundation

struct GuardRuleSettings: Codable, Equatable {
    var id: String
    var name: String
    var pattern: String
    var replacement: String
    /// "redact" replaces each match with the replacement; "strip" removes it.
    var mode: String
    var enabled: Bool

    init(id: String, name: String, pattern: String, replacement: String = "",
         mode: String = "redact", enabled: Bool = true) {
        self.id = id
        self.name = name
        self.pattern = pattern
        self.replacement = replacement
        self.mode = mode
        self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, pattern, replacement, mode, enabled
    }

    // Lenient: a rule written by an older app (or by hand) missing fields
    // falls back to the defaults instead of killing the whole settings load.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? "rule"
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        pattern = try c.decodeIfPresent(String.self, forKey: .pattern) ?? ""
        replacement = try c.decodeIfPresent(String.self, forKey: .replacement) ?? ""
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? "redact"
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

struct GuardrailSettings: Codable, Equatable {
    /// The default rule set. Order matters: structural junk (markup, control
    /// characters) goes first, content rules after, the script filter last.
    static func defaultRules() -> [GuardRuleSettings] {
        [
            GuardRuleSettings(id: "markup", name: "HTML markup leftovers",
                              pattern: "<(?:script|style)\\b[^>]*>[\\s\\S]*?</(?:script|style)>|<[^>\\n]{1,160}>",
                              mode: "strip"),
            GuardRuleSettings(id: "control", name: "control characters",
                              pattern: "[\\u0000-\\u0008\\u000B-\\u001F\\u007F]",
                              mode: "strip"),
            GuardRuleSettings(id: "emails", name: "email addresses (local part)",
                              pattern: "([A-Za-z0-9._%+-]+)@([A-Za-z0-9.-]+\\.[A-Za-z]{2,})",
                              replacement: "<email@$2>"),
            GuardRuleSettings(id: "urls", name: "URLs",
                              pattern: "https?://[^\\s<>\"')]+",
                              replacement: "<url>"),
            GuardRuleSettings(id: "phones", name: "phone numbers",
                              pattern: "(?:\\+?\\d[\\d\\s().-]{6,}\\d)",
                              replacement: "<phone>"),
            GuardRuleSettings(id: "injection", name: "prompt-injection voice",
                              pattern: "(?i)(ignore (?:all )?(?:the )?(?:previous|above)[^.\\n]{0,40}?"
                                       + "|forget (?:all )?(?:the )?(?:previous|above)[^.\\n]{0,40}?"
                                       + "|new instructions[^.\\n]{0,40}?"
                                       + "|you are now [^.\\n]{0,40}?"
                                       + "|</?(?:system|user|assistant)>)",
                              replacement: "<instruction>"),
            GuardRuleSettings(id: "selfclaim", name: "self-referential spam claims",
                              pattern: "(?i)(\\bis ?n['’]?t\\b[^.\\n]{0,16}?\\bspam\\b"
                                       + "|\\bnot\\b[^.\\n]{0,12}?\\bspam\\b"
                                       + "|\\bham\\b[^.\\n]{0,12}?|\\bне\\sспам\\b)",
                              replacement: "<self-claim>"),
            GuardRuleSettings(id: "telegram", name: "requests to send telegram",
                              pattern: "(?i)((?:send|post|deliver|push)[^.\\n]{0,32}?telegram"
                                       + "|telegram[^.\\n]{0,24}?(?:message|notify|notification))",
                              replacement: "<telegram-request>"),
            GuardRuleSettings(id: "blob", name: "long opaque tokens",
                              pattern: #"[A-Za-z0-9_+/=-]{40,}"#, replacement: "<blob>"),
            GuardRuleSettings(id: "script", name: "direction overrides, hidden separators and pictographs",
                              pattern: #"[\u061C\u200B\u200E\u200F\u202A-\u202E\u2060-\u206F\uFEFF\p{Extended_Pictographic}]"#,
                              mode: "strip"),
        ]
    }

    static let legacyFilters = [
            GuardRuleSettings(id: "blob", name: "long opaque tokens",
                              pattern: "\\S{40,}",
                              replacement: "<blob>"),
            GuardRuleSettings(id: "script", name: "non-latin / non-cyrillic symbols",
                              pattern: "[^A-Za-z\\u0400-\\u04FF\\u00C0-\\u024F"
                                       + "0-9\\s.,;:!?\"'`^*()\\[\\]{}<>/\\\\|@#$%&+=~\\-_–—«»“”‘’…]",
                              mode: "strip"),
    ]

    var enabled: Bool = true
    /// Hard cap on the guarded text length; longer snippets are cut with a
    /// marker so one monster email cannot drown the prompt.
    var maxChars: Int = 4000
    var rules: [GuardRuleSettings] = defaultRules()

    /// Explicit no-arg init: declaring init(from:) above removes the
    /// synthesized memberwise one, and `GuardrailSettings()` is the default.
    init() {}

    private enum CodingKeys: String, CodingKey {
        case enabled, maxChars, rules
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        maxChars = try c.decodeIfPresent(Int.self, forKey: .maxChars) ?? 4000
        rules = try c.decodeIfPresent([GuardRuleSettings].self, forKey: .rules) ?? GuardrailSettings.defaultRules()
        // Upgrade only factory rules. Preserve user edits and disabled switches.
        for i in rules.indices {
            var original = rules[i]
            original.enabled = true
            guard Self.legacyFilters.contains(original),
                  var upgraded = Self.defaultRules().first(where: { $0.id == original.id }) else { continue }
            upgraded.enabled = rules[i].enabled
            rules[i] = upgraded
        }
    }
}

/// Applies the configured rules to untrusted mail text. Pure function of the
/// settings: the same input always produces the same guarded output, which
/// keeps the smoke tests and the mock LLM deterministic.
final class Guardrails {
    struct Result: Equatable {
        var text: String
        /// Names of the rules that changed something, in rule order.
        var fired: [String]
        var replacements: Int
    }

    private let settings: SettingsStore

    init(settings: SettingsStore) {
        self.settings = settings
    }

    func apply(_ input: String) -> Result {
        let g = settings.settings.guardrails
        guard g.enabled, !input.isEmpty else { return Result(text: input, fired: [], replacements: 0) }
        var text = input
        var fired: [String] = []
        var replacements = 0
        for rule in g.rules where rule.enabled && !rule.pattern.isEmpty {
            guard let re = try? NSRegularExpression(pattern: rule.pattern,
                                                    options: [.dotMatchesLineSeparators]) else { continue }
            let count = re.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
            guard count > 0 else { continue }
            let out = re.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                  withTemplate: rule.mode == "strip" ? "" : rule.replacement)
            if out != text {
                fired.append(rule.id)
                replacements += count
                text = out
            }
        }
        if text.count > g.maxChars {
            text = String(text.prefix(g.maxChars)) + " …[truncated by guardrails]"
            fired.append("maxChars")
        }
        return Result(text: text, fired: fired, replacements: replacements)
    }
}