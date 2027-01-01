// Notifier.swift — macOS user notifications (SPEC §8). Error notifications
// are deduplicated: one "connection lost" per outage, one "restored" after.

import Foundation
import UserNotifications

final class Notifier {
    private lazy var center = UNUserNotificationCenter.current()
    private let settings: SettingsStore
    private let log: LogStore
    private let meta: MailStore
    private let telegram: Telegram
    private(set) var authorized = false
    private var asked = false

    init(settings: SettingsStore, log: LogStore, meta: MailStore, telegram: Telegram) {
        self.settings = settings
        self.log = log
        self.meta = meta
        self.telegram = telegram
    }

    /// Runs a UNUserNotificationCenter call with a deadline. In headless
    /// processes the system callbacks arrive on a queue nobody services, so a
    /// deadline keeps the agent loop moving (unconfirmed delivery returns false).
    private func withDeadline<T>(_ timeout: TimeInterval = 3,
                                 _ body: (@escaping (Result<T, Error>) -> Void) -> Void) async -> T? {
        guard !Task.isCancelled else { return nil }
        // AsyncStream ends immediately on task cancellation even when the OS
        // does not provide a way to cancel a pending notification callback.
        let stream = AsyncStream<T> { continuation in
            body { result in
                if case .success(let value) = result { continuation.yield(value) }
                continuation.finish()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { continuation.finish() }
        }
        var iterator = stream.makeAsyncIterator()
        return await iterator.next()
    }

    /// Requests permission once (first launch / first use). Safe to call often.
    func ensureAuthorization() async {
        guard settings.settings.notifications.enabled, !asked else { return }
        asked = true
        let granted: Bool? = await withDeadline { cont in
            center.requestAuthorization(options: [.alert, .sound, .badge]) { ok, error in
                cont(error == nil ? .success(ok) : .failure(error ?? LLMClient.LLMError.badResponse("auth")))
            }
        }
        if let granted {
            authorized = granted
            log.append(category: "notify", message: "notification permission: \(granted ? "granted" : "denied")")
        } else {
            log.append(category: "notify", message: "notification permission: no system callback (headless)")
        }
    }

    @discardableResult
    func post(id: String, title: String, body: String, sound: Bool? = nil) async -> Bool {
        guard settings.settings.notifications.enabled else { return false }
        await ensureAuthorization()
        guard authorized, !Task.isCancelled else { return false }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound ?? settings.settings.notifications.playSound { content.sound = .default }
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        let ok: Bool? = await withDeadline { cont in
            center.add(request) { error in
                cont(.success(error == nil))
            }
        }
        switch ok {
        case .some(true):
            log.append(category: "notify", message: "notification: \(title) — \(body.prefix(120))")
            return true
        case .some(false):
            log.append(category: "errors", level: .warn, message: "notification add failed: \(title)")
            return false
        case .none:
            log.append(category: "notify", level: .warn, message: "notification unconfirmed: \(title)")
            return false
        }
    }

    // A later failure must confirm the problem. An idle account or model
    // provides no evidence of an outage, even after the delay has elapsed.
    private func failure(key: String, pending: String, delay: Int, title: String,
                         accountID: String, reason: String, now: Date) async {
        guard !Task.isCancelled else { return }
        let timestamp = now.timeIntervalSince1970
        let start = try? meta.meta(pending).flatMap(Double.init)
        let elapsed: TimeInterval
        if let start, start <= timestamp {
            elapsed = timestamp - start
        } else {
            try? meta.setMeta(pending, String(timestamp))
            elapsed = 0
        }
        guard elapsed >= Double(delay) * 60 else { return }
        if let last = try? meta.meta("notify.\(key)").flatMap(Double.init),
           last <= timestamp, timestamp - last < 1800 { return }
        try? meta.setMeta("notify.\(key)", String(timestamp))
        let since = elapsed < 60 ? "" : " · first failure \(Int(elapsed / 60)) min ago"
        let body = "\(accountID) · \(reason)\(since)"
        _ = await post(id: "dedup-\(key)", title: title, body: body)
        await mirrorAlert("\(title) · \(body)")
    }

    private func recovered(key: String, pending: String, title: String, body: String) async {
        guard !Task.isCancelled else { return }
        if let start = try? meta.meta(pending), !start.isEmpty { try? meta.setMeta(pending, "") }
        guard let last = try? meta.meta("notify.\(key)"), !last.isEmpty else { return }
        try? meta.setMeta("notify.\(key)", "")
        _ = await post(id: "restored-\(key)", title: title, body: body)
        await mirrorAlert("\(title) · \(body)")
    }

    func mirrorAlert(_ text: String) async {
        guard !Task.isCancelled else { return }
        do { try meta.addChatMessage(role: "assistant", content: text) }
        catch { log.append(category: "errors", level: .warn, message: "Could not save alert in Agent chat.") }
        if telegram.isConfigured { await telegram.send(text) }
    }

    // Only fixed explanations go into service alerts. Never forward a
    // model response, server error, host, or message text to Telegram.
    enum ModelIssue: String {
        case unreachable = "Cannot reach the local model server"
        case timeout = "The local model request timed out"
        case authorization = "Model server rejected access. Check the API key"
        case server = "Model server rejected the request. Check the activity log"
        case invalid = "Model replied without a usable result"
        case limit = "Model reached its output limit without a usable decision"
    }

    func modelFailed(accountID: String, issue: ModelIssue, now: Date = Date()) async {
        await failure(key: "model", pending: "notify.pendingModel", delay: settings.settings.notifications.modelDelay,
                      title: "Local model processing delayed", accountID: accountID,
                      reason: issue.rawValue, now: now)
    }

    func modelRestored(accountID: String) async {
        await recovered(key: "model", pending: "notify.pendingModel", title: "Local model processing resumed",
                        body: "Valid result received for \(accountID)")
    }

    func connectionLost(accountID: String, host: String, error: String, now: Date = Date()) async {
        let detail = error.lowercased()
        let reason: String
        if detail.contains("timeout") || detail.contains("timed out") { reason = "Mail server timed out" }
        else if detail.contains("reset by peer") || detail.contains("closed") || detail.contains("end of stream") {
            reason = "Connection closed unexpectedly"
        } else { reason = "Sync failed. Check the activity log" }
        await failure(key: "conn.\(accountID)", pending: "notify.pendingConnection.\(accountID)",
                      delay: settings.settings.notifications.mailDelay, title: "Mail sync delayed",
                      accountID: accountID, reason: reason, now: now)
    }

    func connectionRestored(accountID: String) async {
        await recovered(key: "conn.\(accountID)", pending: "notify.pendingConnection.\(accountID)",
                        title: "Mail sync restored", body: accountID)
    }
}
