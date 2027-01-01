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

    // Keep the last delivered batch separate from pending counters. A chat
    // preview extends that batch without acknowledging any new arrivals.
    private struct Batch: Codable {
        var start: Date?
        var end: Date
        var arrivals: Int
        var moves: Int
        var keys: [String]
    }

    static func intervalLabel(from start: Date?, to end: Date) -> String {
        let format = DateFormatter()
        format.dateFormat = "d MMM HH:mm"
        guard let start else { return "Since tracking began through " + format.string(from: end) }
        let minutes = max(0, Int((end.timeIntervalSince(start) / 60).rounded()))
        let duration = "\(minutes / 60)h" + (minutes % 60 == 0 ? "" : " \(minutes % 60)m")
        return "Last \(duration) · \(format.string(from: start)) – \(format.string(from: end)) local"
    }

    private func lastBatch(_ db: DB) throws -> Batch? {
        if let json = try db.string("SELECT value FROM meta WHERE key='report.batch'") {
            return try JSONDecoder().decode(Batch.self, from: Data(json.utf8))
        }
        // Upgrade from reports saved only as chat entries.
        let rows = try db.stmt("SELECT created_at,content FROM chat_messages WHERE role='report' ORDER BY id DESC LIMIT 2")
        let iso = ISO8601DateFormatter()
        guard rows.step(), let end = iso.date(from: rows.text(0) ?? "") else { return nil }
        let lines = (rows.text(1) ?? "").components(separatedBy: "\n")
        let start = rows.step() ? iso.date(from: rows.text(0) ?? "") : nil
        let counts = lines.first { $0.hasPrefix("New arrivals: ") }?.split(separator: " ").compactMap { Int($0) } ?? []
        let keys = lines.compactMap { line -> String? in
            guard let marker = line.range(of: " · #"),
                  let id = Int(line[marker.upperBound...].prefix(while: { $0.isHexDigit }), radix: 16) else { return nil }
            return "arrival.\(id)"
        }
        return Batch(start: start, end: end, arrivals: counts.first ?? 0,
                     moves: counts.count > 1 ? counts[1] : 0, keys: keys)
    }

    @discardableResult
    func run(force: Bool = false, preview: Bool = false, full: Bool = false) async throws -> String {
        let db = try DB(path: store.db.path)
        try db.exec("BEGIN")
        let prior = try lastBatch(db)
        let now = Date()
        let pairs = try ["new_messages", "spam_moved", "important_flagged"].map { key in
            (key, try db.int("SELECT CAST(value AS INTEGER) FROM meta WHERE key=?1") { $0.bindText("counter." + key, 1) })
        }
        let query = try db.stmt("SELECT key FROM meta WHERE key GLOB 'arrival.[0-9]*' ORDER BY CAST(substr(key,9) AS INTEGER) DESC")
        var keys = [String]()
        var inbox = [String]()
        let filters = Guardrails(settings: settings)
        let accounts = Set(settings.settings.accounts.map(\.id))
        while query.step() {
            guard let key = query.text(0), Int(key.dropFirst(8)) != nil else { continue }
            keys.append(key)
        }
        let batch = Batch(start: prior?.end, end: now, arrivals: pairs[0].1, moves: pairs[1].1, keys: keys)
        var display = batch
        if preview, let prior {
            display.start = prior.start
            display.arrivals += prior.arrivals
            display.moves += prior.moves
            display.keys += prior.keys
        }
        var folders = [String: [String: [String]]]()
        var seen = Set<String>()
        for key in display.keys where seen.insert(key).inserted {
            guard let number = Int(key.dropFirst(8)),
                  let m = try store.message(shortHex: String(number, radix: 16)),
                  accounts.contains(m.accountID) else { continue }
            if preview && full {
                folders[m.accountID, default: [:]][m.mailbox, default: []].append(m.chatListing(filters))
                continue
            }
            guard m.mailbox == "INBOX" else { continue }
            inbox.append("\(m.accountID) · " + m.chatListing(filters))
        }
        try db.exec("COMMIT")
        let rendered = "New arrivals: \(display.arrivals) · Moved to Spam: \(display.moves)"
        var lines = [Self.intervalLabel(from: display.start, to: now), rendered]
        if display.moves > 0 { lines.append("Spam moves can include older mail.") }
        if preview && full {
            var listed = 0
            for account in settings.settings.accounts {
                guard let boxes = folders[account.id] else { continue }
                let order = ["INBOX"] + boxes.keys.filter { $0 != "INBOX" }.sorted()
                for box in order {
                    guard let rows = boxes[box] else { continue }
                    listed += rows.count
                    lines.append("\n\(account.id) · \(box) · \(rows.count)")
                    lines += rows
                }
            }
            if listed == 0 { lines.append("No report arrivals available to list.") }
            if display.arrivals > listed {
                lines.append("\(display.arrivals - listed) arrivals have no available message details.")
            }
            return "Full report · arrivals by current folder\n" + lines.joined(separator: "\n")
        }
        lines.append("New mail still in Inbox: \(inbox.count)" + (inbox.isEmpty ? "" : " · ★ Attention"))
        lines += inbox
        if display.arrivals > display.keys.count && !(preview && prior != nil) {
            lines.append("\(display.arrivals - display.keys.count) earlier arrivals have counts only.")
        }
        let n = settings.settings.notifications
        let weekly = n.reportPeriod == "weekly"
        let key = periodKey(now)
        try Task.checkCancellation()
        lines.append("For more details, use /rf to list report arrivals by folder.")
        let text = lines.joined(separator: "\n")
        let title = weekly ? "Weekly email report" : "Daily email report"
        if preview { return title + "\n" + text }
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
        let json = String(decoding: try JSONEncoder().encode(batch), as: UTF8.self)
        try db.run("INSERT OR REPLACE INTO meta(key,value) VALUES ('report.batch',?1)") { $0.bindText(json, 1) }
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
