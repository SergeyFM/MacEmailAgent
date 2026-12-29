// AppContext.swift — dependency wiring: one place that constructs and connects
// all services (SPEC §4). GUI and smoke mode build the same context.

import Foundation

struct AppContext {
    let settings: SettingsStore
    let log: LogStore
    let store: MailStore
    let llm: LLMClient
    let sync: SyncEngine
    let tasks: TaskQueue
    let tools: ToolRegistry
    let classifiers: Classifiers
    let learning: LearningStore
    let notifier: Notifier
    let chat = AgentChat()
    let jobs = InterruptibleJobs()
    let telegram: Telegram
    let reports: DailyReport
    let loop: AgentLoop
    let oauth: OAuthService
    let guardrails: Guardrails

    /// Builds a full context. `directory` overrides the app-support location
    /// (smoke tests use a temp dir); nil → default user location.
    static func make(directory: URL? = nil, logDirectory: URL? = nil) throws -> AppContext {
        let root = directory ?? MailStoreSupportDirectory.root
        // The entire profile can contain private mail, including the WAL,
        // legacy attachments and log files. Restrict only the app-owned root.
        if directory == nil && !MailStoreSupportDirectory.isTest {
            let files = FileManager.default
            try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        }
        let path = root.appendingPathComponent("settings.json")
        if FileManager.default.fileExists(atPath: path.path) { _ = try SettingsStore.load(from: path) }
        let settings = SettingsStore(path: path)
        let log = LogStore(directory: logDirectory ?? root.appendingPathComponent("logs", isDirectory: true))
        // Apply logging settings to the store.
        if let level = LogLevel(rawValue: settings.settings.logging.level) { log.minimumLevel = level }
        log.maxSizeMB = Double(max(1, settings.settings.logging.maxSizeMB))
        log.logAgentPass = settings.settings.logging.logAgentPass
        log.categories = Set(settings.settings.logging.categories)

        let store = try MailStore(directory: root)
        let llm = LLMClient(settings: settings, log: log)
        let oauth = OAuthService(log: log)
        let sync = SyncEngine(store: store, settings: settings, log: log, oauth: oauth)
        let tasks = TaskQueue(store: store, log: log)
        let telegram = Telegram(settings: settings, log: log)
        let notifier = Notifier(settings: settings, log: log, meta: store, telegram: telegram)
        let learning = LearningStore(store: store, settings: settings, log: log)
        let guardrails = Guardrails(settings: settings)
        let classifiers = Classifiers(store: store, settings: settings, log: log, guardrails: guardrails)
        let tools = ToolRegistry()   // wired below, once AppContext exists
        let reports = DailyReport(store: store, settings: settings,
                                  notifier: notifier, telegram: telegram, log: log)
        let loop = AgentLoop()

        let ctx = AppContext(settings: settings, log: log, store: store, llm: llm,
                             sync: sync, tasks: tasks, tools: tools, classifiers: classifiers,
                             learning: learning, notifier: notifier, telegram: telegram,
                             reports: reports, loop: loop, oauth: oauth,
                             guardrails: guardrails)
        tools.wire(ctx)
        loop.wire(ctx)
        settings.onChange = {
            log.append(category: "settings", message: "settings saved (\(settings.settings.accounts.count) account(s), LLM \(settings.settings.llm.baseURL) model=\(settings.settings.llm.model))")
            if let level = LogLevel(rawValue: settings.settings.logging.level) { log.minimumLevel = level }
            log.maxSizeMB = Double(max(1, settings.settings.logging.maxSizeMB))
            log.logAgentPass = settings.settings.logging.logAgentPass
            log.categories = Set(settings.settings.logging.categories)
        }
        log.append(category: "app", message: "context built at \(root.path)")
        return ctx
    }
}

/// Jobs outside the serial agent pass, including queued chat commands.
final class InterruptibleJobs {
    private let lock = NSLock()
    private var cancellations = [UUID: () -> Void]()
    var count: Int { lock.withLock { cancellations.count } }

    func register<T>(_ task: Task<T, Never>) -> UUID {
        let id = UUID()
        lock.withLock { cancellations[id] = { task.cancel() } }
        return id
    }

    func finish(_ id: UUID) { lock.withLock { cancellations[id] = nil } }

    func run(_ body: @escaping @MainActor () async -> Void) {
        let task = Task { @MainActor in await body() }
        let id = register(task)
        Task { await task.value; finish(id) }
    }

    func cancelAll() {
        let jobs = lock.withLock { Array(cancellations.values) }
        for cancel in jobs { cancel() }
    }
}
