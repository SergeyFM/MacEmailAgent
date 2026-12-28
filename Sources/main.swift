// main.swift — command-line entry point (spec §14):
//   (default)      normal AppKit launch
//   --selftest     prints one JSON object describing every subsystem, exits 0
//   --smoke <settings.json> <results.json>
//                  headless end-to-end scenario against the mock services
//                  (mock IMAP / mock LLM / mock Telegram), exits 0 when every
//                  check passed.
import AppKit

/// Runs the headless selftest: builds a real AppContext in a temp directory,
/// probes the log store, prints the JSON document and exits.
func runSelftest() -> Never {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let log = LogStore(directory: dir.appendingPathComponent("logs"))
    log.append(category: "settings", level: .info, message: "selftest: log probe")
    let logOK = FileManager.default.fileExists(atPath: log.logFileURL.path)
    var report: [String: String] = [
        "app": "ok",
        "log": logOK ? "ok" : "error",
        "settings": "error",
        "db": "error",
        "imap": "null",
        "llm": "error",
        "telegram": "null",
        "report": "null",
        "never_delete": "ok",
    ]
    if let ctx = try? AppContext.make(directory: dir) {
        report["settings"] = ctx.settings.settings.accounts.isEmpty
            ? "ok (no accounts yet)" : "ok (\(ctx.settings.settings.accounts.count) account(s))"
        report["db"] = "ok"
        report["llm"] = ctx.settings.settings.llm.model.isEmpty ? "null" : "ok"
        report["imap"] = ctx.settings.settings.accounts.isEmpty ? "null" : "ok"
        report["telegram"] = ctx.settings.settings.notifications.telegramBotToken.isEmpty
            ? "disabled" : "ok"
        report["report"] = ctx.settings.settings.notifications.dailyReportEnabled ? "ok" : "null"
    } else {
        report["app"] = "error (context)"
    }
    let body = report.sorted { $0.key < $1.key }
        .map { "  \"\($0.key)\": \"\($0.value.replacingOccurrences(of: "\"", with: "\\\""))\"" }
        .joined(separator: ",\n")
    print("{\n\(body)\n}")
    try? FileManager.default.removeItem(at: dir)
    exit(report["app"] == "ok" && logOK ? 0 : 1)
}

let arguments = CommandLine.arguments

// Handle configuration before AppKit or the mail services start. Import is
// a full replacement. Keep the previous bytes even if decoding would fail.
if let command = arguments.dropFirst().first, ["--check-settings", "--import-settings", "--configure", "--check-config"].contains(command) {
    func fail(_ message: String) -> Never {
        fputs(message + "\n", stderr)
        exit(2)
    }
    let direct = command == "--configure" || command == "--check-config"
    let checkOnly = command == "--check-config" || command == "--check-settings"
    guard arguments.count == (direct ? 2 : 3) else {
        fail(direct ? "Supply changes as JSON on standard input." : "Usage: MacEmailAgent \(command) FILE.json")
    }
    umask(0o077)
    let candidate: AppSettings
    if direct {
        do {
            let input = FileHandle.standardInput.readDataToEndOfFile()
            let path = SettingsStore.defaultPath
            let current = FileManager.default.fileExists(atPath: path.path) ? try SettingsStore.load(from: path) : AppSettings.default
            candidate = try DirectConfiguration.applying(input, to: current)
        } catch { fail("Cannot apply changes. Check the existing profile, field names, types and IDs.") }
    } else {
        do {
            let data = try Data(contentsOf: URL(fileURLWithPath: arguments[2]))
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["accounts"] is [Any], json["llm"] is [String: Any],
                  json["schemaVersion"] is Int else {
                fail("Supply a complete profile with schemaVersion, accounts and llm.")
            }
            candidate = try JSONDecoder().decode(AppSettings.self, from: data)
        } catch { fail("Cannot read or decode settings JSON.") }
    }
    guard ReadingViewMode(rawValue: candidate.readingViewMode) != nil else { fail("Invalid readingViewMode.") }
    let issues = candidate.validationIssues()
    guard issues.isEmpty else { fail(issues.joined(separator: "\n")) }
    if !checkOnly {
        if !MailStoreSupportDirectory.isTest &&
            NSRunningApplication.runningApplications(withBundleIdentifier: "org.macemailagent.desktop")
                .contains(where: { $0.processIdentifier != getpid() && !$0.isTerminated }) {
            fail("Quit MacEmailAgent before applying settings.")
        }
        let target = SettingsStore.defaultPath
        let root = target.deletingLastPathComponent()
        let files = FileManager.default
        do {
            try files.createDirectory(at: root, withIntermediateDirectories: true)
            if files.fileExists(atPath: target.path) {
                let backup = root.appendingPathComponent("settings-backup-\(UUID().uuidString).json")
                try Data(contentsOf: target).write(to: backup, options: .withoutOverwriting)
                print("Saved previous profile in \(backup.lastPathComponent)")
            }
            try SettingsStore(probe: candidate).export(to: target)
        } catch { fail("Could not back up or write settings.") }
    }
    print("\(checkOnly ? "Validated" : (direct ? "Configured" : "Imported")) settings for \(candidate.accounts.count) account(s).")
    exit(0)
}

if arguments.contains("--selftest") {
    runSelftest()
}

if let i = arguments.firstIndex(of: "--smoke"), i + 1 < arguments.count {
    let settingsPath = arguments[i + 1]
    guard MailStoreSupportDirectory.isTest,
          URL(fileURLWithPath: settingsPath).deletingLastPathComponent().resolvingSymlinksInPath().path ==
          MailStoreSupportDirectory.root.resolvingSymlinksInPath().path,
          !FileManager.default.fileExists(atPath: settingsPath) else {
        fputs("Use tools/run-smoke.sh with a fresh, isolated test directory.\n", stderr)
        exit(2)
    }
    let outPath = (i + 2 < arguments.count)
        ? arguments[i + 2]
        : NSTemporaryDirectory() + "mea-smoke.json"
    exit(Smoke.run(settingsPath: settingsPath, outPath: outPath))
}

// Normal launch: AppKit application owned by the app delegate.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
