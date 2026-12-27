// LogStore.swift — the rolling event log (spec §9).
//
// Owns ~/Library/Application Support/MacEmailAgent/logs/macemailagent.log:
// one line per event (`timestamp [category] level message`), and a size cap
// that drops the oldest ~10% of lines on overflow so the file never grows
// past `maxSizeMB` (default 10). v0.1 skeleton: append + probe + cap. The
// per-category filters (settings-driven) and the log-viewer window arrive
// with the logging sprint; the line format and path are already final.
import Foundation

/// Severity of a log line (spec §9 line format). Ordered for filtering.
enum LogLevel: String, CaseIterable {
    case debug, info, warn, error
    var rank: Int {
        switch self { case .debug: 0; case .info: 1; case .warn: 2; case .error: 3 }
    }
}

/// Appends events to the single rolling log file and enforces the size cap.
final class LogStore {
    /// Shared store — one log file per app installation.
    static let shared = LogStore()

    /// Directory holding the log file; created on demand by `init`.
    let logsDirectory: URL

    /// Maximum file size in megabytes before trimming kicks in (spec §9).
    @LockedValue var maxSizeMB: Double = 10

    /// Minimum severity written to disk (settings → Logging → level).
    @LockedValue var minimumLevel: LogLevel = .info

    /// Guards append/trim — the log is written from actors and the main thread.
    private let lock = NSLock()

    /// The rolling log file path.
    var logFileURL: URL { logsDirectory.appendingPathComponent("macemailagent.log") }

    /// Creates the store and ensures the logs directory exists. Pass
    /// `directory` only from tests; production uses the default path.
    init(directory: URL? = nil) {
        let base = directory ?? MailStoreSupportDirectory.root
            .appendingPathComponent("logs", isDirectory: true)
        logsDirectory = base
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }

    /// v0.15.6: gates the per-pass flood; AppContext keeps it in sync with
    /// logging.logAgentPass so the settings checkbox means something.
    @LockedValue var logAgentPass: Bool = true
    @LockedValue var categories = Set(LoggingSettings.defaultCategories)

    /// Appends one event line and trims the oldest ~10% when over the cap.
    func append(category: String, level: LogLevel = .info, message: String) {
        guard level.rank >= minimumLevel.rank else { return }
        if category == "agentpass" && !logAgentPass { return }
        if LoggingSettings.defaultCategories.contains(category) && !categories.contains(category) { return }
        let line = "\(timestamp()) [\(category)] \(level.rawValue) \(message)\n"
        lock.lock(); defer { lock.unlock() }
        let url = logFileURL
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
        } else {
            try? Data(line.utf8).write(to: url)
        }
        trimIfNeeded()
    }

    /// ISO-8601 timestamp with milliseconds (spec §9 example format).
    private func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSZ"
        return formatter.string(from: Date())
    }

    /// Drops the oldest ~10% of lines when the file exceeds `maxSizeMB`.
    private func trimIfNeeded() {
        let url = logFileURL
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64,
              Double(size) > maxSizeMB * 1_048_576,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        var lines = Array(text.split(separator: "\n", omittingEmptySubsequences: false))
        guard lines.count > 10 else { return }
        lines = Array(lines[(lines.count / 10)...]) // drop the oldest tenth
        let joined = lines.joined(separator: "\n")
        try? joined.hasSuffix("\n") ? joined.write(to: url, atomically: true, encoding: .utf8)
            : (joined + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// One parsed log line (log viewer).
    struct Entry {
        var timestamp: String
        var category: String
        var level: String
        var message: String
    }

    /// Reads the most recent lines (oldest first, capped) for the log viewer.
    func entries(limit: Int = 5000) -> [Entry] {
        lock.lock(); defer { lock.unlock() }
        guard let text = try? String(contentsOf: logFileURL, encoding: .utf8) else { return [] }
        var out: [Entry] = []
        for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = String(raw)
            guard let tsEnd = line.firstIndex(of: " ") else { continue }
            let ts = String(line[..<tsEnd])
            let rest = line[line.index(after: tsEnd)...]
            guard rest.hasPrefix("["), let catEnd = rest.firstIndex(of: "]") else { continue }
            let category = String(rest[rest.index(after: rest.startIndex)..<catEnd])
            let after = String(rest[rest.index(after: catEnd)...])
                .trimmingCharacters(in: CharacterSet(charactersIn: " "))
            let level: String
            let message: String
            if let sp = after.firstIndex(of: " ") {
                level = String(after[..<sp])
                message = String(after[after.index(after: sp)...])
            } else { level = after; message = "" }
            out.append(Entry(timestamp: ts, category: category, level: level, message: message))
        }
        return out.count > limit ? Array(out.suffix(limit)) : out
    }
}
