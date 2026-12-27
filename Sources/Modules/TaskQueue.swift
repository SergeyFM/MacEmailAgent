// TaskQueue.swift — durable FIFO task queue on top of MailStore (SPEC §6.2).
// Kinds: classify_message | learn_from_existing | daily_report | chat_reply.
// Dedup: the partial unique index (kind, account, uid) while queued/running
// makes re-enqueues no-ops, so double-clicking "Run now" can't double-work.

import Foundation

enum TaskKind {
    static let classifyMessage = "classify_message"
    static let learnExisting = "learn_from_existing"
    static let dailyReport = "daily_report"
    static let chatReply = "chat_reply"
}

final class TaskQueue {
    private let store: MailStore
    private let log: LogStore

    init(store: MailStore, log: LogStore) {
        self.store = store
        self.log = log
    }

    @discardableResult
    func enqueueClassify(accountID: String, uid: Int, mailbox: String) throws -> Bool {
        let added = try store.enqueueTask(TaskRow(kind: TaskKind.classifyMessage, accountID: accountID,
                                      uid: uid, mailbox: mailbox))
        if added {
            log.append(category: "agent", message: "task queued: classify uid \(uid) (\(mailbox))")
        }
        return added
    }

    @discardableResult
    func enqueueLearnExisting(accountID: String) throws -> Bool {
        let added = try store.enqueueTask(TaskRow(kind: TaskKind.learnExisting, accountID: accountID))
        if added { log.append(category: "agent", message: "task queued: learn from current mailbox (\(accountID))") }
        return added
    }

    @discardableResult
    func enqueueDailyReport(force: Bool = false) throws -> Bool {
        var t = TaskRow(kind: TaskKind.dailyReport, accountID: "")
        if force { t.payload = "{\"force\":true}" }
        let added = try store.enqueueTask(t)
        if added { log.append(category: "agent", message: "task queued: daily report\(force ? " (forced)" : "")") }
        return added
    }

    @discardableResult
    func enqueueChatReply(questionID: Int64) throws -> Bool {
        var t = TaskRow(kind: TaskKind.chatReply, accountID: "", uid: Int(questionID))
        t.payload = "{\"question_id\":\(questionID)}"
        let added = try store.enqueueTask(t)
        if added { log.append(category: "agent", message: "task queued: chat reply #\(questionID)") }
        return added
    }

    func queuedCount() -> Int {
        (try? store.queuedTaskCount()) ?? 0
    }

    func interrupt(_ t: TaskRow) throws {
        try store.markTask(t.id, state: "queued")
    }

    func markRunning(_ t: TaskRow) throws {
        try store.markTask(t.id, state: "running")
    }

    func markDone(_ t: TaskRow) throws {
        try store.markTask(t.id, state: "done")
        log.append(category: "agent", message: "task done: \(t.kind) uid \(t.uid) (attempt \(t.attempts + 1))")
    }

    func markFailed(_ t: TaskRow, error: String) throws {
        let retry = t.attempts + 1 < 3
        try store.markTask(t.id, state: retry ? "queued" : "failed", error: error, bumpAttempts: true)
        log.append(category: "errors", level: .warn,
                   message: "task \(t.kind) uid \(t.uid) failed (attempt \(t.attempts + 1)\(retry ? ", requeue" : ", gave up")): \(error)")
    }
}
