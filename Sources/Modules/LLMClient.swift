// LLMClient.swift — OpenAI-compatible chat completions client.
// Spec §6: local LLM, parallelism 1 → one semaphore guards every request.
// Thinking models are slow: default timeout comes from settings (300 s).

import Foundation

struct LLMToolCall {
    var id: String
    var name: String
    var argumentsJSON: String
}

struct LLMResponse {
    var text: String = ""
    var toolCalls: [LLMToolCall] = []
    var latencySeconds: Double = 0
    var tokensIn: Int? = nil
    var tokensOut: Int? = nil
}

struct LLMMessage {
    var role: String                 // system | user | assistant | tool
    var content: String? = nil
    var toolCallID: String? = nil
    var toolCalls: [LLMToolCall]? = nil

    func encode() -> [String: Any] {
        var d: [String: Any] = ["role": role]
        if let content { d["content"] = content }
        if let toolCallID { d["tool_call_id"] = toolCallID }
        if let toolCalls, !toolCalls.isEmpty {
            d["tool_calls"] = toolCalls.map { tc in
                ["id": tc.id, "type": "function",
                 "function": ["name": tc.name, "arguments": tc.argumentsJSON]] as [String: Any]
            }
        }
        return d
    }
}

struct LLMToolSpec {
    var name: String
    var description: String
    var parameters: [String: Any]    // JSON schema

    func encode() -> [String: Any] {
        ["type": "function", "function": ["name": name, "description": description, "parameters": parameters]]
    }
}

/// Serial LLM gate: parallelism 1 by spec. Mutations happen from the agent
/// loop (serial) and URLSession completion queues; Sendable is asserted, not
/// proven — same guarantee the semaphore gives at runtime.
final class LocalModelSession: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class LLMClient: @unchecked Sendable {
    private let settings: SettingsStore
    private let log: LogStore
    /// Parallelism 1 (SPEC §6): every request waits for the previous one.
    private let semaphore = DispatchSemaphore(value: 1)
    private let session: URLSession
    private var requestCount = 0
    private let requestLock = NSLock()
    private var active: URLSessionTask?
    private var currentTask: URLSessionTask? {
        get { requestLock.withLock { active } }
        set { requestLock.withLock { active = newValue } }
    }

    /// Cancels the in-flight request (used by Stop — immediate).
    func cancelCurrent() { currentTask?.cancel() }

    init(settings: SettingsStore, log: LogStore) {
        self.settings = settings
        self.log = log
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = TimeInterval(max(30, settings.settings.llm.requestTimeoutSeconds))
        config.timeoutIntervalForResource = TimeInterval(max(60, settings.settings.llm.requestTimeoutSeconds))
        config.connectionProxyDictionary = [:]
        session = URLSession(configuration: config, delegate: LocalModelSession(), delegateQueue: nil)
    }

    /// One chat-completions call. Blocks other callers until done (semaphore).
    func complete(messages: [LLMMessage], tools: [LLMToolSpec] = [],
                  temperature: Double = 0.2, timeoutSeconds: Int? = nil, profile: LLMProfile? = nil,
                  jsonVerdict: Bool = false) async throws -> LLMResponse {
        let s = profile ?? settings.settings.llm.activeProfile
        // Serial gate. semaphore.wait() is unavailable from async contexts,
        // so block on a side thread — the agent loop is serial anyway.
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                self.semaphore.wait()
                cont.resume()
            }
        }
        defer { semaphore.signal() }
        try Task.checkCancellation()
        requestCount += 1
        let n = requestCount

        var body: [String: Any] = [
            "model": s.model,
            "messages": messages.map { $0.encode() },
            "stream": false,
            "chat_template_kwargs": ["enable_thinking": false],
            "temperature": temperature,
        ]
        if jsonVerdict {
            body["response_format"] = ["type": "json_object"]
            body["max_tokens"] = 256
        }
        if !tools.isEmpty { body["tools"] = tools.map { $0.encode() } }

        guard let url = URL(string: s.baseURL.hasSuffix("/") ? s.baseURL + "chat/completions" : s.baseURL + "/chat/completions") else {
            throw LLMError.badURL(s.baseURL)
        }
        guard SetupDiscovery.local(url) else { throw LLMError.badURL("Local model required") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !s.apiKey.isEmpty { request.setValue("Bearer \(s.apiKey)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = TimeInterval(timeoutSeconds ?? settings.settings.llm.requestTimeoutSeconds)

        log.append(category: "llm", message: "llm request #\(n) → \(url) model=\(s.model) tools=\(tools.count) messages=\(messages.count)")
        let started = Date()
        let (data, response) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(Data, URLResponse), Error>) in
                let task = session.dataTask(with: request) { data, response, error in
                    self.currentTask = nil
                    if let error { cont.resume(throwing: error); return }
                    guard let data, let response else {
                        cont.resume(throwing: LLMClient.LLMError.badResponse("empty response"))
                        return
                    }
                    cont.resume(returning: (data, response))
                }
                self.currentTask = task
                if Task.isCancelled { task.cancel() } else { task.resume() }
            }
        } onCancel: {
            self.currentTask?.cancel()
        }
        let latency = Date().timeIntervalSince(started)

        guard let http = response as? HTTPURLResponse else { throw LLMError.badResponse("no HTTP response") }
        guard (200...299).contains(http.statusCode) else {
            let snippet = String(data: data.prefix(400), encoding: .utf8) ?? ""
            throw LLMError.http(http.statusCode, snippet)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LLMError.badResponse("not JSON")
        }
        var result = LLMResponse(latencySeconds: latency)
        if let usage = json["usage"] as? [String: Any] {
            result.tokensIn = usage["prompt_tokens"] as? Int
            result.tokensOut = usage["completion_tokens"] as? Int
        }
        guard let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any] else {
            throw LLMError.badResponse("no choices")
        }
        result.text = (message["content"] as? String) ?? ""
        if let tcs = message["tool_calls"] as? [[String: Any]] {
            for (i, tc) in tcs.enumerated() {
                guard let fn = tc["function"] as? [String: Any],
                      let name = fn["name"] as? String else { continue }
                let id = (tc["id"] as? String) ?? "call_\(n)_\(i)"
                let args = (fn["arguments"] as? String) ?? "{}"
                result.toolCalls.append(LLMToolCall(id: id, name: name, argumentsJSON: args))
            }
        }
        log.append(category: "llm",
                   message: "llm response #\(n) \(String(format: "%.1f", latency))s text=\(result.text.count)ch tool_calls=\(result.toolCalls.map(\.name).joined(separator: ",") ) tokens=\(result.tokensIn ?? -1)/\(result.tokensOut ?? -1)")
        return result
    }

    enum LLMError: Error, CustomStringConvertible {
        case badURL(String)
        case http(Int, String)
        case badResponse(String)
        var description: String {
            switch self {
            case .badURL(let u): return "bad LLM URL: \(u)"
            case .http(let code, let body): return "LLM HTTP \(code): \(body.prefix(200))"
            case .badResponse(let m): return "LLM bad response: \(m)"
            }
        }
    }

    /// First balanced JSON object in free text (verdicts often come wrapped).
    static func firstJSONObject(in text: String) -> [String: Any]? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0, inString = false, escaped = false
        var i = start
        while i < text.endIndex {
            let c = text[i]
            if inString {
                if escaped { escaped = false }
                else if c == "\\" { escaped = true }
                else if c == "\"" { inString = false }
            } else {
                if c == "\"" { inString = true }
                else if c == "{" { depth += 1 }
                else if c == "}" {
                    depth -= 1
                    if depth == 0 {
                        let sub = String(text[start...i])
                        guard let d = sub.data(using: .utf8),
                              let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
                        return obj
                    }
                }
            }
            i = text.index(after: i)
        }
        return nil
    }
}
