// Telegram.swift — Telegram bot notifications (SPEC §8). No token yet →
// messages go to a local outbox file instead of HTTP, so the app never talks
// to the internet unless the user configures the bot.

import Foundation

final class Telegram {
    static let outboxFile = MailStoreSupportDirectory.root
        .appendingPathComponent("telegram-outbox.jsonl", isDirectory: false)

    private let settings: SettingsStore
    private let log: LogStore
    private let session: URLSession

    init(settings: SettingsStore, log: LogStore) {
        self.settings = settings
        self.log = log
        session = URLSession(configuration: .ephemeral, delegate: LocalModelSession(), delegateQueue: nil)
    }

    var isConfigured: Bool {
        let n = settings.settings.notifications
        return !n.telegramBotToken.isEmpty && !n.telegramChatID.isEmpty
    }

    // Only IDs in app-generated message labels are commands. A number
    // inside a subject (e.g. Invoice #2211) must remain part of the subject.
    static func shortcutRanges(_ text: String) -> [NSRange] {
        let pattern = #"(?m)^(?:Needs attention · [^\n]+? |[^\n·]+? · |Unknown message )?(#[A-Fa-f0-9]{2,16})\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { $0.range(at: 1) }
    }

    static func shortcuts(_ text: String) -> String {
        let result = NSMutableString(string: text)
        for id in shortcutRanges(text) {
            result.replaceCharacters(in: NSRange(location: id.location, length: 1), with: "/")
        }
        return result as String
    }

    /// Sends one message; falls back to the outbox when not configured.
    @discardableResult
    func send(_ text: String, replyingTo: NotificationSettings? = nil) async -> Bool {
        let n = settings.settings.notifications
        guard !Task.isCancelled else { return false }
        let ids = Self.shortcutRanges(text)
        let text = Self.shortcuts(text)
        guard replyingTo == nil || replyingTo == n, !text.isEmpty else { return false }
        guard !n.telegramBotToken.isEmpty && !n.telegramChatID.isEmpty else {
            appendOutbox(text)
            log.append(category: "telegram", message: "telegram: outbox (bot not configured) — \(text.prefix(100))")
            return false
        }
        let base = n.telegramBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard SetupDiscovery.validTelegramBase(base), let url = URL(string: "\(base)/bot\(n.telegramBotToken)/sendMessage") else {
            log.append(category: "errors", level: .warn, message: "telegram: invalid API address")
            return false
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload: [String: Any] = ["chat_id": n.telegramChatID, "text": text, "link_preview_options": ["is_disabled": true]]
        if !ids.isEmpty {
            payload["entities"] = ids.prefix(95).map {
                ["type": "bot_command", "offset": $0.location, "length": $0.length] as [String: Any]
            }
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        do {
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            let ok = (200...299).contains(code) && ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["ok"] as? Bool ?? false)
            log.append(category: "telegram", level: ok ? .info : .warn,
                       message: "telegram: send \(ok ? "ok" : "failed HTTP \(code)")")
            if !ok { appendOutbox(text) }
            return ok
        } catch {
            guard !Task.isCancelled else { return false }
            log.append(category: "errors", level: .warn, message: "telegram: connection failed — saved to outbox")
            appendOutbox(text)
            return false
        }
    }

    private func appendOutbox(_ text: String) {
        let entry: [String: Any] = ["ts": MailStore.now, "text": text]
        guard let data = try? JSONSerialization.data(withJSONObject: entry),
              var line = String(data: data, encoding: .utf8) else { return }
        line += "\n"
        let url = Self.outboxFile
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}

extension Telegram {
    /// Long polling is started only by the GUI. Alerts remain independent.
    func listen(in ctx: AppContext) async {
        var backoff = 1
        var online = false
        while !Task.isCancelled {
            let config = settings.settings.notifications
            guard config.telegramCommandsSince != nil, isConfigured else {
                online = false
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                continue
            }
            do {
                try await poll(config, in: ctx)
                if !online { log.append(category: "telegram", message: "Telegram private chat connected") }
                online = true
                backoff = 1
                try? await Task.sleep(nanoseconds: 250_000_000)
            } catch {
                if Task.isCancelled { return }
                if backoff == 1 { log.append(category: "errors", level: .warn, message: "Telegram chat unavailable. Retrying. Check bot credentials and other polling clients.") }
                online = false
                try? await Task.sleep(nanoseconds: UInt64(backoff) * 1_000_000_000)
                backoff = min(30, backoff * 2)
            }
        }
    }

    static func privateText(_ update: [String: Any], owner: Int64, since: Int64, now: Int64) -> String? {
        guard owner > 0, let m = update["message"] as? [String: Any],
              let chat = m["chat"] as? [String: Any], chat["type"] as? String == "private",
              chat["id"] as? Int64 == owner,
              let from = m["from"] as? [String: Any], from["id"] as? Int64 == owner,
              from["is_bot"] as? Bool == false,
              m["forward_origin"] == nil, m["forward_date"] == nil, m["via_bot"] == nil,
              m["sender_chat"] == nil, m["edit_date"] == nil, m["business_connection_id"] == nil,
              let date = m["date"] as? Int64, date >= max(since, now - 600), date <= now + 60,
              let text = m["text"] as? String, !text.isEmpty else { return nil }
        return text
    }

    func poll(_ config: NotificationSettings, in ctx: AppContext) async throws {
        let token = config.telegramBotToken
        let base = config.telegramBaseURL
        guard let since = config.telegramCommandsSince,
              let owner = Int64(config.telegramChatID), owner > 0,
              SetupDiscovery.validTelegramBase(base),
              token.range(of: #"^[0-9]+:[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil,
              let botID = token.split(separator: ":").first,
              let url = URL(string: base)?.appendingPathComponent("bot" + token).appendingPathComponent("getUpdates")
        else { throw URLError(.badURL) }
        let key = "telegram.offset.\(botID)"
        var offset = Int64(try ctx.store.meta(key) ?? "") ?? 0
        var request = URLRequest(url: url, timeoutInterval: 35)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "timeout": 20, "offset": offset, "allowed_updates": ["message"]
        ])
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let body = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              body["ok"] as? Bool == true, let updates = body["result"] as? [[String: Any]]
        else { throw URLError(.badServerResponse) }
        for update in updates {
            try Task.checkCancellation()
            guard config == settings.settings.notifications else { return }
            guard let id = update["update_id"] as? Int64, id >= offset, id < Int64.max else { continue }
            // Persist before any side effect. A crash must not replay a move or run.
            offset = id + 1
            try ctx.store.setMeta(key, String(offset))
            guard let text = Self.privateText(update, owner: owner, since: since, now: Int64(Date().timeIntervalSince1970)) else { continue }
            _ = await ctx.chat.submit(text, in: ctx, remote: config)
        }
    }

    /// The chat queue owns delivery order. Sending a transcript never submits
    /// another command. Split long responses without cutting Unicode scalars.
    func deliverChat(_ text: String, to config: NotificationSettings) async {
        guard config.telegramCommandsSince != nil, (Int64(config.telegramChatID) ?? 0) > 0 else { return }
        _ = await sendParts(text, to: config)
    }

    func sendParts(_ text: String, to config: NotificationSettings) async -> Bool {
        var part = ""
        var units = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if !part.isEmpty && units + line.utf16.count + 1 > 3900 {
                guard await send(part, replyingTo: config) else { return false }
                part = ""
                units = 0
            }
            if !part.isEmpty { part += "\n"; units += 1 }
            for scalar in line.unicodeScalars {
                let width = scalar.utf16.count
                if units + width > 4000 {
                    guard await send(part, replyingTo: config) else { return false }
                    part = ""
                    units = 0
                }
                part.unicodeScalars.append(scalar)
                units += width
            }
        }
        guard !part.isEmpty else { return false }
        return await send(part, replyingTo: config)
    }
}
