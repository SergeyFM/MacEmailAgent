// Chat can inspect messages, record user feedback and answer locally.

import Foundation

struct ToolResult {
    var ok: Bool
    var summary: String
}

// MARK: Argument coercion helpers (file-private, usable from escaping closures)

func str(_ args: [String: Any], _ key: String) -> String? {
    if let s = args[key] as? String { return s }
    if let n = args[key] as? NSNumber { return n.stringValue }
    return nil
}

func int(_ args: [String: Any], _ key: String) -> Int? {
    if let n = args[key] as? Int { return n }
    if let n = args[key] as? NSNumber { return n.intValue }
    if let s = args[key] as? String { return Int(s) }
    return nil
}

func compactArgs(_ args: [String: Any]) -> String {
    args.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " ").prefix(120).description
}

final class ToolRegistry {
    typealias Handler = (AppContext, String, [String: Any]) async throws -> ToolResult

    private struct Tool {
        var name: String
        var description: String
        var parameters: [String: Any]
        var handler: Handler
    }

    private var tools: [String: Tool] = [:]
    private var ctx: AppContext?

    init() {}

    func wire(_ ctx: AppContext) {
        self.ctx = ctx
        registerBuiltins()
    }

    // MARK: Lookup / execution

    func spec(named name: String) -> LLMToolSpec? {
        guard let t = tools[name] else { return nil }
        return LLMToolSpec(name: t.name, description: t.description, parameters: t.parameters)
    }

    func specs(names: [String]) -> [LLMToolSpec] { names.compactMap { spec(named: $0) } }
    var allNames: [String] { tools.keys.sorted() }

    /// Executes one tool call. JSON arguments, forgiving coercion, never throws.
    @discardableResult
    func execute(name: String, argumentsJSON: String, accountID: String) async throws -> ToolResult {
        guard let ctx else { return ToolResult(ok: false, summary: "tools not wired") }
        guard let t = tools[name] else { return ToolResult(ok: false, summary: "unknown tool '\(name)' (known: \(tools.keys.sorted().joined(separator: ", ")))") }
        let data = Data(argumentsJSON.utf8)
        let args = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
        do {
            let result = try await t.handler(ctx, accountID, args)
            ctx.log.append(category: "agent",
                           message: "tool \(name)(\(compactArgs(args))) → \(result.ok ? "ok" : "fail"): \(result.summary.prefix(200))")
            return result
        } catch {
            ctx.log.append(category: "errors", level: .warn, message: "tool \(name) threw: \(error)")
            return ToolResult(ok: false, summary: "error: \(error)")
        }
    }

    // MARK: Built-in tools

    private func registerBuiltins() {
        register(name: "list_messages",
                 description: "List messages of a mailbox, newest first. Use to see what exists before acting.",
                 parameters: ["type": "object",
                              "properties": ["mailbox": ["type": "string", "description": "mailbox name, e.g. INBOX"],
                                             "limit": ["type": "integer"]],
                              "required": ["mailbox"]],
                 handler: { ctx, accountID, args in
                     guard let mb = str(args, "mailbox") else { return ToolResult(ok: false, summary: "missing 'mailbox'") }
                     let limit = max(1, min(int(args, "limit") ?? 20, 100))
                     let resolved = ctx.sync.resolveMailbox(accountID: accountID, request: mb) ?? mb
                     let msgs = try ctx.store.messages(accountID: accountID, mailbox: resolved, limit: limit)
                     guard !msgs.isEmpty else { return ToolResult(ok: true, summary: "no messages in \(resolved)") }
                     let lines = msgs.map { "#\($0.shortHex) uid \($0.uid) · \($0.localMailDate): \($0.subject.isEmpty ? "(no subject)" : $0.subject) — \($0.senderName.isEmpty ? $0.sender : $0.senderName) [\($0.mailbox)]\($0.isFlagged ? " ⭐" : "")" }
                     return ToolResult(ok: true, summary: lines.joined(separator: "\n"))
                 })

        register(name: "get_message",
                 description: "Look up a message by the hexadecimal short ID shown in the list, e.g. #1A.",
                 parameters: ["type": "object", "properties": ["short_id": ["type": "string"]], "required": ["short_id"]],
                 handler: { ctx, accountID, args in
                     guard let hex = str(args, "short_id")?.trimmingCharacters(in: CharacterSet(charactersIn: "# ")),
                           let m = try ctx.store.message(shortHex: hex), m.accountID == accountID else {
                         return ToolResult(ok: false, summary: "Unknown short ID for this account")
                     }
                     var s = "#\(m.shortHex) uid \(m.uid) in \(m.mailbox)\nFrom: \(m.senderName) <\(m.sender)>\nDate: \(m.localMailDate)\nSubject: \(m.subject)\nFlags: \(m.flags.joined(separator: " "))\nAttachments: \(m.hasAttachments ? m.attachmentsJSON : "none")\nSnippet: \(m.snippet)"
                     if !m.bodyText.isEmpty { s += "\nBody (first 800 chars):\n" + String(m.bodyText.prefix(800)) }
                     return ToolResult(ok: true, summary: s)
                 })

        register(name: "add_note",
                 description: "Attach a user-taught note to a message: kind = spam-exception or importance-exception.",
                 parameters: ["type": "object",
                              "properties": ["short_id": ["type": "string", "description": "Hex message ID, e.g. #1A"], "kind": ["type": "string"], "text": ["type": "string"]],
                              "required": ["short_id", "kind", "text"]],
                 handler: { ctx, accountID, args in
                     guard let hex = str(args, "short_id")?.trimmingCharacters(in: CharacterSet(charactersIn: "# ")),
                           let m = try ctx.store.message(shortHex: hex), m.accountID == accountID, let kind = str(args, "kind"), let text = str(args, "text") else {
                         return ToolResult(ok: false, summary: "invalid 'short_id', 'kind' or 'text'")
                     }
                     guard ["spam-exception", "importance-exception"].contains(kind) else {
                         return ToolResult(ok: false, summary: "kind must be spam-exception or importance-exception, got '\(kind)'")
                     }
                     var n = NoteRow()
                     n.accountID = accountID; n.uid = m.uid; n.mailbox = m.mailbox; n.kind = kind; n.text = text
                     try ctx.store.addNote(n)
                     return ToolResult(ok: true, summary: "note added to #\(m.shortHex): \(text)")
                 })

        register(name: "chat_respond",
                 description: "Deliver the agent's answer in the chat window. Use exactly once per chat question, with the final text.",
                 parameters: ["type": "object", "properties": ["text": ["type": "string"]], "required": ["text"]],
                 handler: { ctx, _, args in
                     guard let text = str(args, "text"), !text.isEmpty else { return ToolResult(ok: false, summary: "missing 'text'" ) }
                     try ctx.store.addChatMessage(role: "assistant", content: text)
                     return ToolResult(ok: true, summary: "chat answer delivered")
                 })
    }

    private func register(name: String, description: String, parameters: [String: Any], handler: @escaping Handler) {
        tools[name] = Tool(name: name, description: description, parameters: parameters, handler: handler)
    }
}
