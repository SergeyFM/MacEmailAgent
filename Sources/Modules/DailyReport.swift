// Counts are rendered locally and never sent to a model.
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

    /// Due when enabled, the time has passed today, and no report was sent
    /// for the current period yet (state lives in meta). Weekly periods also
    /// require today to be the configured weekday.
    func isDue() -> Bool {
        guard settings.settings.notifications.dailyReportEnabled, settings.settings.notifications.enabled || telegram.isConfigured else { return false }
        let n = settings.settings.notifications
        let now = Date()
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
        let pairs = ["new_messages", "spam_moved", "important_flagged"].map { ($0, store.counter($0)) }
        let rendered = "New: \(pairs[0].1) · Spam: \(pairs[1].1) · Attention: \(pairs[2].1)"
        let n = settings.settings.notifications
        let weekly = n.reportPeriod == "weekly"
        let key = periodKey(Date())
        try Task.checkCancellation()
        let text = rendered
        let title = weekly ? "Weekly email report" : "Daily email report"
        let local = await notifier.post(id: "report-\(n.reportPeriod)-\(key)", title: title, body: text)
        try Task.checkCancellation()
        var remote = false
        if telegram.isConfigured {
            remote = await telegram.send("MacEmailAgent \(n.reportPeriod) report (\(key)):\n\(text)")
        }
        try Task.checkCancellation()
        guard remote || local else {
            throw AgentLoop.AgentError.simple("No report delivery confirmed. Counts retained. Check Alerts & reports or Telegram.")
        }
        // One SQLite statement advances the period and subtracts only the
        // snapshot that was delivered. Arrivals during delivery stay counted.
        try store.db.run("""
        INSERT INTO meta(key,value) VALUES ('counter.new_messages',?1), ('counter.spam_moved',?2),
            ('counter.important_flagged',?3), ('report.lastPeriod',?4)
        ON CONFLICT(key) DO UPDATE SET value=CASE WHEN excluded.key='report.lastPeriod'
            THEN excluded.value ELSE MAX(0,CAST(meta.value AS INTEGER)-CAST(excluded.value AS INTEGER)) END
        """) { s in
            s.bindInt(pairs[0].1, 1).bindInt(pairs[1].1, 2).bindInt(pairs[2].1, 3).bindText("\(n.reportPeriod):\(key)", 4)
        }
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
