// Report headers are rendered locally without model inference.
import Foundation

final class DailyReport {
    private let store: MailStore
    private let settings: SettingsStore
    private let notifier: Notifier
    private let telegram: Telegram
    private let log: LogStore

    init(store: MailStore, settings: SettingsStore,
         notifier: Notifier, telegram: Telegram, log: LogStore) {
        self.store = store
        self.settings = settings
        self.notifier = notifier
        self.telegram = telegram
        self.log = log
    }

    func nextCheck(after now: Date, interval: TimeInterval) -> Date {
        let regular = now.addingTimeInterval(interval)
        let n = settings.settings.notifications
        guard n.dailyReportEnabled else { return regular }
        var match = DateComponents(hour: n.dailyReportHour, minute: n.dailyReportMinute, second: 0)
        if n.reportPeriod == "weekly" { match.weekday = n.weeklyDay }
        let scheduled = Calendar.current.nextDate(after: now, matching: match, matchingPolicy: .nextTime)
        return min(regular, scheduled ?? regular)
    }

    /// Due when enabled, the time has passed today, and no report was sent
    /// for the current period yet (state lives in meta). Weekly periods also
    /// require today to be the configured weekday.
    func isDue(at now: Date = Date()) -> Bool {
        guard settings.settings.notifications.dailyReportEnabled else { return false }
        let n = settings.settings.notifications
        let weekly = n.reportPeriod == "weekly"
        if weekly {
            let wd = Calendar.current.component(.weekday, from: now)
            guard wd == n.weeklyDay else { return false }
        }
        guard (try? store.meta("report.lastPeriod")) != "\(n.reportPeriod):\(periodKey(now))" else { return false }
        let comps = Calendar.current.dateComponents([.hour, .minute], from: now)
        guard let hour = comps.hour, let minute = comps.minute else { return false }
        return hour > n.dailyReportHour || (hour == n.dailyReportHour && minute >= n.dailyReportMinute)
    }

    /// Count mail since the last report and preserve increments during delivery.
    @discardableResult
    func run(force: Bool = false) async throws -> String {
        let db = try DB(path: store.db.path)
        try db.exec("BEGIN")
        let pairs = try ["new_messages", "spam_moved", "important_flagged"].map { key in
            (key, try db.int("SELECT CAST(value AS INTEGER) FROM meta WHERE key=?1") { $0.bindText("counter." + key, 1) })
        }
        let query = try db.stmt("SELECT key FROM meta WHERE key GLOB 'arrival.[0-9]*' ORDER BY CAST(substr(key,9) AS INTEGER) DESC")
        var keys = [String]()
        var inbox = [String]()
        let filters = Guardrails(settings: settings)
        let accounts = Set(settings.settings.accounts.map(\.id))
        while query.step() {
            guard let key = query.text(0), let number = Int(key.dropFirst(8)) else { continue }
            keys.append(key)
            guard let m = try store.message(shortHex: String(number, radix: 16)),
                  accounts.contains(m.accountID), m.mailbox == "INBOX" else { continue }
            inbox.append("\(m.accountID) · " + m.chatListing(filters))
        }
        try db.exec("COMMIT")
        let rendered = "New arrivals: \(pairs[0].1) · Moved to Spam: \(pairs[1].1)"
        var lines = [rendered, "New mail still in Inbox: \(inbox.count) · ★ Attention"] + inbox
        if pairs[0].1 > keys.count {
            lines.append("\(pairs[0].1 - keys.count) earlier arrivals have counts only.")
        }
        let n = settings.settings.notifications
        let weekly = n.reportPeriod == "weekly"
        let key = periodKey(Date())
        try Task.checkCancellation()
        let text = lines.joined(separator: "\n")
        let title = weekly ? "Weekly email report" : "Daily email report"
        let local = await notifier.post(id: "report-\(n.reportPeriod)-\(key)", title: title, body: text)
        try Task.checkCancellation()
        var remote = false
        if telegram.isConfigured {
            remote = await telegram.sendParts("MacEmailAgent \(n.reportPeriod) report (\(key)):\n\(text)", to: n)
        }
        try Task.checkCancellation()
        let chatOnly = !n.enabled && !telegram.isConfigured
        guard remote || local || chatOnly else {
            throw AgentLoop.AgentError.simple("No report delivery confirmed. Counts retained. Check Alerts & reports or Telegram.")
        }
        // A separate connection keeps this transaction isolated from sync.
        try db.exec("BEGIN IMMEDIATE")
        var committed = false
        defer { if !committed { _ = try? db.exec("ROLLBACK") } }
        for key in keys {
            try db.run("DELETE FROM meta WHERE key=?1") { $0.bindText(key, 1) }
        }
        try db.run("INSERT INTO chat_messages(role,content,created_at) VALUES ('report',?1,?2)") {
            $0.bindText(title + "\n" + text, 1).bindText(MailStore.now, 2)
        }
        try db.run("""
        INSERT INTO meta(key,value) VALUES ('counter.new_messages',?1), ('counter.spam_moved',?2),
            ('counter.important_flagged',?3), ('report.lastPeriod',?4)
        ON CONFLICT(key) DO UPDATE SET value=CASE WHEN excluded.key='report.lastPeriod'
            THEN excluded.value ELSE MAX(0,CAST(meta.value AS INTEGER)-CAST(excluded.value AS INTEGER)) END
        """) { s in
            s.bindInt(pairs[0].1, 1).bindInt(pairs[1].1, 2).bindInt(pairs[2].1, 3).bindText("\(n.reportPeriod):\(key)", 4)
        }
        try db.exec("COMMIT")
        committed = true
        log.append(category: "notify", message: "\(title.lowercased())\(force ? " (forced)" : "") sent — \(rendered)")
        return text
    }

    /// Period key: daily → yyyy-MM-dd; weekly → ISO-style yyyy-Www (week of
    /// year on the current calendar). Switching the period changes the key,
    /// so a period switch makes the report due again.
    private func periodKey(_ date: Date) -> String {
        let cal = Calendar.current
        if settings.settings.notifications.reportPeriod == "weekly" {
            let c = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
            return String(format: "%d-W%02d", c.yearForWeekOfYear ?? 0, c.weekOfYear ?? 0)
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}
