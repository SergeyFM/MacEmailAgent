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

    /// Deduplicated error notice: key stored in meta; refires only after
    /// `cooldownSeconds` or once `recovered` flips the state.
    func postDeduped(key: String, title: String, body: String, accountID: String, cooldownSeconds: Int = 1800) async {
        let now = Int(Date().timeIntervalSince1970)
        let last = (try? meta.meta("notify.\(key)").flatMap(Int.init)) ?? 0
        guard now - last >= cooldownSeconds else { return }
        try? meta.setMeta("notify.\(key)", String(now))
        _ = await post(id: "dedup-\(key)", title: title, body: body)
        await serviceAlert(title, accountID: accountID)
    }

    private func serviceAlert(_ title: String, accountID: String) async {
        // Only fixed service names and the configured ID may leave the Mac.
        await mirrorAlert("\(title) · \(accountID)")
    }

    func mirrorAlert(_ text: String) async {
        guard !Task.isCancelled else { return }
        do { try meta.addChatMessage(role: "assistant", content: text) }
        catch { log.append(category: "errors", level: .warn, message: "Could not save alert in Agent chat.") }
        if telegram.isConfigured { await telegram.send(text) }
    }

    func modelRestored(accountID: String) async {
        guard let last = try? meta.meta("notify.model"), !last.isEmpty else { return }
        try? meta.setMeta("notify.model", "")
        let title = "Local model restored"
        await post(id: "model-restored", title: title, body: accountID)
        await serviceAlert(title, accountID: accountID)
    }

    func connectionLost(accountID: String, host: String, error: String, now: Date = Date()) async {
        guard !Task.isCancelled else { return }
        // Confirm on a failed sync after the grace period. A timer alone
        // cannot tell whether an idle mailbox is still unreachable.
        let pending = "notify.pendingConnection.\(accountID)"
        let timestamp = now.timeIntervalSince1970
        if let started = try? meta.meta(pending).flatMap(Double.init), started <= timestamp {
            guard timestamp - started >= 120 else { return }
        } else {
            try? meta.setMeta(pending, String(timestamp))
            return
        }
        await postDeduped(key: "conn.\(accountID)", title: "Mail connection lost",
                          body: "\(accountID) (\(host)): \(error)", accountID: accountID)
    }

    func connectionRestored(accountID: String) async {
        try? meta.setMeta("notify.pendingConnection.\(accountID)", "")
        let key = "conn.\(accountID)"
        guard let value = try? meta.meta("notify.\(key)"), !value.isEmpty else { return }   // never lost → nothing to restore
        try? meta.setMeta("notify.\(key)", "")
        _ = await post(id: "restored-\(accountID)", title: "Mail connection restored",
                       body: "\(accountID) is syncing again")
        await serviceAlert("Mail connection restored", accountID: accountID)
    }
}
