import Foundation

/// Setup probes read server metadata only. Never follow a redirect with credentials.
enum SetupDiscovery {
    struct Problem: LocalizedError {
        let message: String
        init(_ text: String) { message = text }
        var errorDescription: String? { message }
    }

    static func local(_ url: URL) -> Bool {
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host?.lowercased() ?? "") &&
        ["http", "https"].contains(url.scheme) && url.user == nil && url.password == nil &&
        url.query == nil && url.fragment == nil
    }

    private static func read(_ url: URL, key: String = "") async throws -> [String: Any] {
        let session = URLSession(configuration: .ephemeral, delegate: LocalModelSession(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, timeoutInterval: 12)
        if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        let response: (Data, URLResponse)
        do { response = try await session.data(for: request) }
        catch { throw Problem("Could not reach the server. Check the address and connection.") }
        let status = (response.1 as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            if status == 409 { throw Problem("Telegram updates are in use. Enter the chat ID manually.") }
            throw Problem("Server returned HTTP \(status). Check the address and credentials.")
        }
        guard let json = try? JSONSerialization.jsonObject(with: response.0) as? [String: Any] else {
            throw Problem("The server returned an unexpected response.")
        }
        return json
    }

    static func models(_ profile: LLMProfile) async throws -> [String] {
        guard let url = URL(string: profile.baseURL), local(url) else {
            throw Problem("Enter a local server address such as http://127.0.0.1:1235/v1.")
        }
        let json = try await read(url.appendingPathComponent("models"), key: profile.apiKey)
        let rows = json["data"] as? [[String: Any]] ?? []
        let ids = Set(rows.compactMap { row -> String? in
            if let type = row["model_type"] as? String,
               ["audio_tts", "audio_stt", "embedding", "reranker", "markitdown"].contains(type) { return nil }
            return row["id"] as? String
        }.filter { !$0.isEmpty })
        guard !ids.isEmpty else { throw Problem("No models found. Load a model on the server or enter its ID manually.") }
        return ids.sorted()
    }

    static func reasoningLevels(_ profile: LLMProfile) async -> [String: [String]] {
        guard let base = URL(string: profile.baseURL), local(base),
              let json = try? await read(base.appendingPathComponent("models/status"), key: profile.apiKey),
              let rows = json["models"] as? [[String: Any]] else { return [:] }
        var result = [String: [String]]()
        for row in rows {
            guard let id = row["id"] as? String, let levels = row["reasoning_levels"] as? [String] else { continue }
            result[id] = levels
        }
        return result
    }

    static func validTelegramBase(_ base: String) -> Bool {
        guard let url = URL(string: base) else { return false }
        return local(url) || (url.scheme == "https" && url.host == "api.telegram.org" && url.user == nil &&
            url.password == nil && url.port == nil && url.query == nil && url.fragment == nil && ["", "/"].contains(url.path))
    }

    static func telegram(_ token: String, base: String) async throws -> (String, [(String,String)]) {
        guard let url = URL(string: base), validTelegramBase(base),
              !token.isEmpty, token.allSatisfy({ $0.isLetter || $0.isNumber || ":-_".contains($0) }) else {
            throw Problem("Enter the bot token from BotFather and use the Telegram server address.")
        }
        let endpoint = url.appendingPathComponent("bot" + token)
        let me = try await read(endpoint.appendingPathComponent("getMe"))
        guard let bot = me["result"] as? [String: Any], let name = bot["username"] as? String else {
            throw Problem("Telegram could not verify this bot.")
        }
        let updates = try await read(endpoint.appendingPathComponent("getUpdates"))
        var chats: [String:String] = [:]
        for update in updates["result"] as? [[String:Any]] ?? [] {
            guard let msg = (update["message"] ?? update["channel_post"]) as? [String:Any],
                  let chat = msg["chat"] as? [String:Any], let id = (chat["id"] as? NSNumber)?.stringValue else { continue }
            chats[id] = (chat["title"] ?? chat["username"] ?? chat["first_name"]) as? String ?? "Chat"
        }
        return (name, chats.map { ($0.key, $0.value) }.sorted { $0.1 < $1.1 })
    }
}
