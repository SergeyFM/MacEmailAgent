// MailStore.swift — cached mail, feedback, tasks and chat.
// IMAP UIDs are scoped to one mailbox on one account.
import Foundation
import SQLite3

// MARK: - Row types

struct MailMessage: Equatable {
    var accountID: String
    var uid: Int
    var mailbox: String = ""
    var subject: String = ""
    var sender: String = ""
    var senderName: String = ""
    var to: String = ""          // recipients as written (v0.20.0)
    var date: String = ""
    var snippet: String = ""
    var bodyText: String = ""
    var bodyHTML: String = ""
    var hasAttachments: Bool = false
    var attachmentsJSON: String = "[]"
    var flags: [String] = []
    var size: Int = 0
    var messageID: String = ""
    var agentDone: Bool = false
    var agentDoneBy: String = ""     // agent | user | system | "" (never processed)
    var firstSeen: String = ""
    var updatedAt: String = ""
    /// App-assigned short identifier (v0.15.0): hex, from 0x10 upward, stable
    /// per message. Also the handle the user types in chat ("#1A").
    var shortID: Int = 0
    var rawSource: String = ""       // RFC 5322 blob, for the source view

    // Older envelope parsing could shift the encoded Subject into From.
    // Require corroboration from the outer headers before changing any field.
    @discardableResult
    mutating func repairShiftedHeaders() -> Bool {
        let shifted = sender.hasPrefix("=?") && (subject == "NIL" || subject.isEmpty)
        guard !rawSource.isEmpty else { return false }
        let prefix = rawSource.prefix(65536)
        guard let boundary = prefix.range(of: "\r\n\r\n") ?? prefix.range(of: "\n\n") else { return false }
        let block = prefix[..<boundary.lowerBound].replacingOccurrences(of: "\r\n", with: "\n")
        let fields = IMAPClient.parseHeaders(block)
        func unique(_ key: String) -> String? {
            let values = fields.filter { $0.0 == key }
            return values.count == 1 ? values[0].1 : nil
        }
        var changed = false
        // The raw To header is authoritative. A previous envelope parser
        // sometimes used the Sender list and omitted additional recipients.
        if let recipients = unique("to"), !recipients.isEmpty {
            let decoded = IMAPClient.decodeWords(recipients)
            if !decoded.isEmpty, !decoded.contains("�"), decoded != to {
                to = decoded
                changed = true
            }
        }
        // Never overwrite an unrelated ID with a different message's ID.
        if messageID.isEmpty || messageID == "NIL" || unique("in-reply-to") == messageID,
           let own = unique("message-id"), own != messageID, own.hasPrefix("<"), own.hasSuffix(">") {
            messageID = own
            changed = true
        }
        guard shifted else { return changed }
        guard let encoded = unique("subject"), encoded == sender, let from = unique("from") else { return changed }
        let decoded = IMAPClient.decodeWords(encoded)
        let (name, address) = splitAddress(from)
        guard !decoded.isEmpty, decoded != encoded,
              address.range(of: #"^[^\s<>,;@]+@[^\s<>,;@]+$"#, options: .regularExpression) != nil else { return changed }
        subject = decoded
        sender = address
        senderName = IMAPClient.decodeWords(name)
        return true
    }

    var shortHex: String { String(shortID, radix: 16, uppercase: true) }

    var flagSet: Set<String> { Set(flags) }
    var isDeleted: Bool { flags.contains { $0.caseInsensitiveCompare("\\Deleted") == .orderedSame } }
    var isFlagged: Bool { flags.contains { $0.caseInsensitiveCompare("\\Flagged") == .orderedSame } }
}

struct ExampleRow: Equatable {
    var id: Int64 = 0
    var kind: String = ""          // "spam" | "not_spam" | "important"
    var accountID: String = ""
    var uid: Int = 0
    var mailbox: String = ""
    var sender: String = ""
    var senderName: String = ""
    var subject: String = ""
    var snippet: String = ""
    var source: String = ""        // agent | user-move | user-unmove | user-flag | user-unflag | chat | learn-existing
    var createdAt: String = ""
}

struct NoteRow: Equatable {
    var id: Int64 = 0
    var accountID: String = ""
    var uid: Int = 0
    var mailbox: String = ""
    var kind: String = ""          // spam-exception | importance-exception
    var text: String = ""
    var createdAt: String = ""
}

struct TaskRow: Equatable {
    var id: Int64 = 0
    var kind: String = ""
    var accountID: String = ""
    var uid: Int = 0
    var mailbox: String = ""
    var payload: String = "{}"
    var state: String = "queued"   // queued | running | done | failed
    var attempts: Int = 0
    var lastError: String = ""
    var createdAt: String = ""
    var updatedAt: String = ""
}

struct ChatRow: Equatable {
    var id: Int64 = 0
    var role: String = ""          // user | assistant | system | tool
    var content: String = ""
    var createdAt: String = ""
}

// MARK: - Low-level SQLite helpers

final class DB {
    let handle: OpaquePointer?
    let path: String
    private let revisionLock = NSLock()
    private var revision: UInt64 = 0
    var messageRevision: UInt64 { revisionLock.withLock { revision } }


    init(path: String) throws {
        self.path = path
        var h: OpaquePointer?
        guard sqlite3_open_v2(path, &h,
                              SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let h else {
            throw MailStoreError.open(path)
        }
        handle = h
        // SQLite's built-in lower() only folds ASCII. Use the same Unicode
        // conversion as the search box for international names and subjects.
        let rc = sqlite3_create_function_v2(h, "mail_lower", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC,
                                           nil, { context, _, arguments in
            guard let text = sqlite3_value_text(arguments?[0]) else { sqlite3_result_null(context); return }
            let folded = String(cString: text).lowercased()
            sqlite3_result_text(context, folded, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }, nil, nil, nil)
        guard rc == SQLITE_OK else { throw MailStoreError.open(path) }
        // Observe cache changes only. A timer tick, log line or task write
        // should never trigger a full search or disturb the current selection.
        sqlite3_update_hook(h, { pointer, _, _, table, _ in
            guard let pointer, let table, strcmp(table, "messages") == 0 else { return }
            let db = Unmanaged<DB>.fromOpaque(pointer).takeUnretainedValue()
            db.revisionLock.withLock { db.revision &+= 1 }
        }, Unmanaged.passUnretained(self).toOpaque())
        try exec("PRAGMA journal_mode = WAL;")
        try exec("PRAGMA busy_timeout = 5000;")
        try exec("PRAGMA foreign_keys = ON;")
    }

    deinit {
        sqlite3_update_hook(handle, nil, nil)
        sqlite3_close(handle)
    }

    @discardableResult
    func exec(_ sql: String) throws -> Bool {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(handle, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "unknown error"
            sqlite3_free(err)
            throw MailStoreError.sql(msg, sql)
        }
        return true
    }

    /// Prepared statement wrapper with bound parameters.
    final class Stmt {
        let db: DB
        let stmt: OpaquePointer?
        init(_ db: DB, _ sql: String) throws {
            self.db = db
            var s: OpaquePointer?
            guard sqlite3_prepare_v2(db.handle, sql, -1, &s, nil) == SQLITE_OK else {
                throw MailStoreError.sql(String(cString: sqlite3_errmsg(db.handle)), sql)
            }
            stmt = s
        }
        deinit { sqlite3_finalize(stmt) }

        @discardableResult func bindText(_ v: String?, _ i: Int32) -> Stmt {
            if let v { sqlite3_bind_text(stmt, i, v, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            else { sqlite3_bind_null(stmt, i) }
            return self
        }
        @discardableResult func bindInt(_ v: Int, _ i: Int32) -> Stmt {
            sqlite3_bind_int64(stmt, i, Int64(v)); return self
        }
        @discardableResult func bindInt64(_ v: Int64, _ i: Int32) -> Stmt {
            sqlite3_bind_int64(stmt, i, v); return self
        }
        @discardableResult func bindDouble(_ v: Double, _ i: Int32) -> Stmt {
            sqlite3_bind_double(stmt, i, v); return self
        }

        func step() -> Bool {
            let rc = sqlite3_step(stmt)
            return rc == SQLITE_ROW
        }
        func reset() { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }

        func text(_ col: Int32) -> String? {
            guard let p = sqlite3_column_text(stmt, col) else { return nil }
            return String(cString: p)
        }
        func int64(_ col: Int32) -> Int64 { sqlite3_column_int64(stmt, col) }
        func isNull(_ col: Int32) -> Bool { sqlite3_column_type(stmt, col) == SQLITE_NULL }

        var lastInsertRowID: Int64 { sqlite3_last_insert_rowid(db.handle) }
    }

    func stmt(_ sql: String) throws -> Stmt { try Stmt(self, sql) }

    /// Run one write statement with positional bindings (?1, ?2, ...).
    func run(_ sql: String, _ bind: (Stmt) -> Void) throws {
        let s = try stmt(sql)
        bind(s)
        guard sqlite3_step(s.stmt) == SQLITE_DONE else {
            throw MailStoreError.sql(String(cString: sqlite3_errmsg(handle)), sql)
        }
    }

    func string(_ sql: String, _ bind: (Stmt) -> Void = { _ in }) throws -> String? {
        let s = try stmt(sql); bind(s)
        return s.step() ? s.text(0) : nil
    }

    func int(_ sql: String, _ bind: (Stmt) -> Void = { _ in }) throws -> Int {
        let s = try stmt(sql); bind(s)
        return s.step() ? Int(s.int64(0)) : 0
    }
}

enum MailStoreError: Error, CustomStringConvertible {
    case open(String)
    case sql(String, String)
    var description: String {
        switch self {
        case .open(let p): return "cannot open database at \(p)"
        case .sql(let msg, let sql): return "sql failed: \(msg) — \(sql.prefix(120))"
        }
    }
}

// MARK: - Store

final class MailStore {
    let db: DB
    static let nowISO: String = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]
        return { f.string(from: Date()) }()
    }()

    init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        db = try DB(path: directory.appendingPathComponent("mailstore.sqlite3").path)
        try db.exec(Self.schemaSQL)
        try migrate()
        try repairCachedUTF8()
        try repairCachedHeaders()
        try db.exec("UPDATE tasks SET state='queued' WHERE state='running'")
    }

    /// Adds the v0.15.0 columns (short_id, raw_source) and rebuilds the FTS
    /// index with body_text for databases written by earlier releases.
    private func migrate() throws {
        let cols = try db.string("SELECT GROUP_CONCAT(name) FROM pragma_table_info('messages')") ?? ""
        let names = Set(cols.split(separator: ",").map(String.init))
        if !names.contains("short_id") {
            try db.run("ALTER TABLE messages ADD COLUMN short_id INTEGER DEFAULT 0") { _ in }
        }
        if !names.contains("raw_source") {
            try db.run("ALTER TABLE messages ADD COLUMN raw_source TEXT DEFAULT ''") { _ in }
        }
        // v0.20.0: the reading pane shows the recipients; older databases
        // get the column at open time.
        if !names.contains("to") {
            try db.run("ALTER TABLE messages ADD COLUMN \"to\" TEXT DEFAULT ''") { _ in }
        }
        if !names.contains("date_epoch") {
            try db.run("ALTER TABLE messages ADD COLUMN date_epoch INTEGER NOT NULL DEFAULT 0") { _ in }
        }
        // v0.17.0: RFC2822 text sorts lexicographically (the weekday prefix
        // dominates), so ordering runs on the epoch column. Backfill the rows
        // earlier releases stored.
        if (try db.int("SELECT COUNT(*) FROM messages WHERE date_epoch = 0 AND date <> ''")) > 0 {
            let sel = try db.stmt("SELECT rowid, date FROM messages WHERE date_epoch = 0 AND date <> ''")
            var rows: [(Int64, Int)] = []
            while sel.step() {
                let epoch = Self.epoch(sel.text(1) ?? "")
                if epoch != 0 { rows.append((sel.int64(0), epoch)) }
            }
            for (row, epoch) in rows {
                try db.run("UPDATE messages SET date_epoch = ?1 WHERE rowid = ?2") { $0.bindInt(epoch, 1).bindInt64(row, 2) }
            }
        }
        let ftsCols = try db.string("SELECT GROUP_CONCAT(name) FROM pragma_table_info('messages_fts')") ?? ""
        let haveFtsCols = Set(ftsCols.split(separator: ",").map(String.init))
        if !haveFtsCols.contains("body_text") || !haveFtsCols.contains("sender_name") {
            try db.run("DROP TABLE IF EXISTS messages_fts") { _ in }
            for t in ["messages_ai", "messages_ad", "messages_au"] {
                try db.run("DROP TRIGGER IF EXISTS \(t)") { _ in }
            }
            // Recreate the index and its triggers with the full column set.
            try db.exec(Self.schemaSQL)
            try db.run("""
            INSERT INTO messages_fts(rowid, subject, sender, sender_name, snippet, body_text)
            SELECT rowid, subject, sender, sender_name, snippet, body_text FROM messages
            """) { _ in }
        }
        // v0.18.1: real providers (Dovecot) assign UIDs per mailbox, so
        // (account_id, uid) is not unique — the same UID can be two different
        // messages in INBOX and Sent. Rebuild with the mailbox inside the key.
        let uidPk = try db.int("SELECT pk FROM pragma_table_info('messages') WHERE name = 'uid'")
        if uidPk != 3 {
            try db.run("""
            CREATE TABLE IF NOT EXISTS messages_v181 (
              account_id TEXT NOT NULL,
              uid INTEGER NOT NULL,
              mailbox TEXT NOT NULL,
              subject TEXT DEFAULT '',
              sender TEXT DEFAULT '',
              sender_name TEXT DEFAULT '',
              "to" TEXT DEFAULT '',
              date TEXT DEFAULT '',
              date_epoch INTEGER NOT NULL DEFAULT 0,
              snippet TEXT DEFAULT '',
              body_text TEXT DEFAULT '',
              body_html TEXT DEFAULT '',
              has_attachments INTEGER DEFAULT 0,
              attachments TEXT DEFAULT '[]',
              flags TEXT DEFAULT '',
              size INTEGER DEFAULT 0,
              message_id TEXT DEFAULT '',
              agent_done INTEGER DEFAULT 0,
              agent_done_by TEXT DEFAULT '',
              first_seen TEXT DEFAULT '',
              updated_at TEXT DEFAULT '',
              short_id INTEGER DEFAULT 0,
              raw_source TEXT DEFAULT '',
              PRIMARY KEY (account_id, mailbox, uid)
            )
            """) { _ in }
            try db.run("""
            INSERT OR REPLACE INTO messages_v181 SELECT account_id, uid, mailbox, subject, sender, sender_name,
              "to", date, date_epoch, snippet, body_text, body_html, has_attachments, attachments, flags,
              size, message_id, agent_done, agent_done_by, first_seen, updated_at, short_id, raw_source
              FROM messages
            """) { _ in }
            try db.run("DROP TABLE messages") { _ in }
            try db.run("ALTER TABLE messages_v181 RENAME TO messages") { _ in }
            // The drop took the FTS triggers and indexes with it: recreate.
            try db.exec(Self.schemaSQL)
            try db.run("INSERT INTO messages_fts(messages_fts) VALUES('rebuild')") { _ in }
        }
        // A short ID can be referenced by an old notification. Never give
        // a deleted message's number to a later arrival. Repair legacy duplicate
        // IDs once, keeping the earliest row for each valid number.
        try db.exec("""
        DROP INDEX IF EXISTS idx_messages_short;
        WITH bad AS MATERIALIZED (
          SELECT rowid AS rid, ROW_NUMBER() OVER (ORDER BY rowid) AS n
          FROM messages WHERE short_id IS NULL OR short_id < 16 OR rowid NOT IN
            (SELECT MIN(rowid) FROM messages GROUP BY short_id)
        ), tops AS MATERIALIZED (
          SELECT MAX(15, COALESCE(MAX(short_id),15),
              COALESCE((SELECT CAST(value AS INTEGER) FROM meta WHERE key='shortID.high'),15)) AS base FROM messages
        )
        UPDATE messages SET short_id = (SELECT base FROM tops) + (SELECT n FROM bad WHERE rid=messages.rowid)
        WHERE rowid IN (SELECT rid FROM bad);
        CREATE UNIQUE INDEX IF NOT EXISTS idx_unique_short ON messages(short_id);
        CREATE TRIGGER IF NOT EXISTS keep_short_id AFTER DELETE ON messages BEGIN
          INSERT INTO meta(key,value) VALUES ('shortID.high',OLD.short_id)
          ON CONFLICT(key) DO UPDATE SET value=MAX(CAST(value AS INTEGER),OLD.short_id);
        END;
        CREATE INDEX IF NOT EXISTS idx_messages_day ON messages(account_id, mailbox, date_epoch);
        CREATE INDEX IF NOT EXISTS idx_notes_message ON notes(account_id,mailbox,uid);
        CREATE INDEX IF NOT EXISTS idx_examples_message ON examples(account_id,mailbox,uid);
        CREATE INDEX IF NOT EXISTS idx_feedback_revision ON examples(account_id,id) WHERE source!='agent';
        CREATE TRIGGER IF NOT EXISTS move_history AFTER UPDATE OF mailbox,uid ON messages
        WHEN NEW.mailbox != OLD.mailbox OR NEW.uid != OLD.uid BEGIN
          UPDATE notes SET mailbox=NEW.mailbox,uid=NEW.uid
            WHERE account_id=OLD.account_id AND mailbox=OLD.mailbox AND uid=OLD.uid;
          UPDATE examples SET mailbox=NEW.mailbox,uid=NEW.uid
            WHERE account_id=OLD.account_id AND mailbox=OLD.mailbox AND uid=OLD.uid;
        END;
        CREATE TRIGGER IF NOT EXISTS replace_feedback AFTER INSERT ON examples
        WHEN NEW.source IN ('user-move','user-unmove','user-flag') BEGIN
          DELETE FROM examples WHERE account_id=NEW.account_id AND mailbox=NEW.mailbox AND uid=NEW.uid
            AND id!=NEW.id AND kind IN (NEW.kind, CASE NEW.kind
              WHEN 'spam' THEN 'not_spam' WHEN 'not_spam' THEN 'spam'
              WHEN 'important' THEN 'not_important' WHEN 'not_important' THEN 'important' END);
        END;
        """)
        // v0.19.0: the tasks queue index gained the mailbox column; an
        // IF NOT EXISTS guard would keep the old definition, so drop and
        // rebuild it on every launch (cheap, idempotent).
        try db.run("DROP INDEX IF EXISTS idx_tasks_active") { _ in }
        try db.exec(Self.schemaSQL)
    }

    func repairCachedHeaders() throws {
        guard try meta("migration.envelopeIDs.v2") != "1" else { return }
        let rows = try db.stmt("""
            SELECT short_id,subject,sender,sender_name,"to",message_id,substr(raw_source,1,65536)
            FROM messages WHERE raw_source != ''
            """)
        var fixes: [MailMessage] = []
        while rows.step() {
            var item = MailMessage(accountID: "", uid: 0, subject: rows.text(1) ?? "",
                                   sender: rows.text(2) ?? "", senderName: rows.text(3) ?? "",
                                   to: rows.text(4) ?? "", messageID: rows.text(5) ?? "",
                                   shortID: Int(rows.int64(0)), rawSource: rows.text(6) ?? "")
            if item.repairShiftedHeaders() {
                item.rawSource = ""
                fixes.append(item)
            }
        }
        for item in fixes {
            try db.run("""
                UPDATE messages SET subject=?1,sender=?2,sender_name=?3,"to"=?4,message_id=?5
                WHERE short_id=?6
                """) {
                $0.bindText(item.subject, 1).bindText(item.sender, 2).bindText(item.senderName, 3)
                  .bindText(item.to, 4).bindText(item.messageID, 5).bindInt(item.shortID, 6)
            }
        }
        try setMeta("migration.envelopeIDs.v2", "1")
    }

    /// Repair only reversible double-encoding confirmed by the original MIME
    /// source. Leave headers, attachments, flags and message identity intact.
    func repairCachedUTF8() throws {
        if try meta("migration.utf8Bodies") == "1" { return }
        let rows = try db.stmt("""
        SELECT rowid, body_text, body_html, raw_source FROM messages
        WHERE raw_source != '' AND (body_text GLOB '*[ÐÑÃÂâ]*' OR body_html GLOB '*[ÐÑÃÂâ]*')
        """)
        while rows.step() {
            let raw = rows.text(3) ?? ""
            func repair(_ old: String) -> String {
                guard !old.isEmpty, old.unicodeScalars.allSatisfy({ $0.value <= 255 }),
                      let decoded = String(bytes: IMAPClient.latin1Bytes(old), encoding: .utf8),
                      decoded != old, raw.contains(decoded), !raw.contains(old) else { return old }
                return decoded
            }
            let text = rows.text(1) ?? "", html = rows.text(2) ?? ""
            let fixedText = repair(text), fixedHTML = repair(html)
            guard fixedText != text || fixedHTML != html else { continue }
            let snippet = (fixedText.isEmpty ? fixedHTML : fixedText).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            try db.run("UPDATE messages SET body_text=?1, body_html=?2, snippet=?3 WHERE rowid=?4") {
                $0.bindText(fixedText, 1).bindText(fixedHTML, 2).bindText(String(snippet.prefix(240)), 3).bindInt64(rows.int64(0), 4)
            }
        }
        try setMeta("migration.utf8Bodies", "1")
    }

    /// RFC2822 / ISO parsers shared by the upsert and the migration backfill.
    static let dateParsers: [DateFormatter] = {
        ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z",
         "yyyy-MM-dd HH:mm:ss Z", "yyyy-MM-dd'T'HH:mm:ssZ"].map { f in
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = f
            return df
        }
    }()

    static func epoch(_ s: String) -> Int {
        for df in dateParsers where !s.isEmpty {
            if let d = df.date(from: s) { return Int(d.timeIntervalSince1970) }
        }
        return 0
    }

    /// Sort expression for the message list (v0.17.0 clickable headers).
    static func orderSQL(sortKey: String, sortAsc: Bool) -> String {
        let expr: String
        switch sortKey {
        case "from":
            // Sort by what the column SHOWS (v0.25.4): the display name,
            // or the address when there is none — sorting the raw
            // sender_name clustered every nameless row (email fallback)
            // at the top in date order, which read as "the wrong column
            // sorts".
            expr = "COALESCE(NULLIF(sender_name, ''), sender) COLLATE NOCASE"
        case "subject": expr = "subject COLLATE NOCASE"
        case "id":      expr = "short_id"
        case "agent":   expr = "agent_done"
        case "flag":    expr = "(flags LIKE '%Flagged%')"
        default:        expr = "date_epoch"
        }
        let d = sortAsc ? "ASC" : "DESC"
        // Secondary key: the arrival date. With uid alone, sorting by the
        // star or the done column degenerated into a date sort (uid order
        // follows arrival), which read as "the star header sorts by date".
        return " ORDER BY \(expr) \(d), date_epoch \(d), uid \(d), short_id \(d)"
    }

    static var now: String {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]
        return f.string(from: Date())
    }

    private static let schemaSQL = """
    CREATE TABLE IF NOT EXISTS messages (
      account_id TEXT NOT NULL,
      uid INTEGER NOT NULL,
      mailbox TEXT NOT NULL,
      subject TEXT DEFAULT '',
      sender TEXT DEFAULT '',
      sender_name TEXT DEFAULT '',
      "to" TEXT DEFAULT '',
      date TEXT DEFAULT '',
      date_epoch INTEGER NOT NULL DEFAULT 0,
      snippet TEXT DEFAULT '',
      body_text TEXT DEFAULT '',
      body_html TEXT DEFAULT '',
      has_attachments INTEGER DEFAULT 0,
      attachments TEXT DEFAULT '[]',
      flags TEXT DEFAULT '',
      size INTEGER DEFAULT 0,
      message_id TEXT DEFAULT '',
      agent_done INTEGER DEFAULT 0,
      agent_done_by TEXT DEFAULT '',
      first_seen TEXT DEFAULT '',
      updated_at TEXT DEFAULT '',
      short_id INTEGER DEFAULT 0,
      raw_source TEXT DEFAULT '',
      PRIMARY KEY (account_id, mailbox, uid)
    );
    CREATE INDEX IF NOT EXISTS idx_messages_mailbox ON messages(account_id, mailbox);
    CREATE INDEX IF NOT EXISTS idx_messages_pending ON messages(account_id, agent_done);


    CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5(
      subject, sender, sender_name, snippet, body_text,
      content='messages', content_rowid='rowid');
    CREATE TRIGGER IF NOT EXISTS messages_ai AFTER INSERT ON messages BEGIN
      INSERT INTO messages_fts(rowid, subject, sender, sender_name, snippet, body_text)
      VALUES (new.rowid, new.subject, new.sender, new.sender_name, new.snippet, new.body_text);
    END;
    CREATE TRIGGER IF NOT EXISTS messages_ad AFTER DELETE ON messages BEGIN
      INSERT INTO messages_fts(messages_fts, rowid, subject, sender, sender_name, snippet, body_text)
      VALUES ('delete', old.rowid, old.subject, old.sender, old.sender_name, old.snippet, old.body_text);
    END;
    CREATE TRIGGER IF NOT EXISTS messages_au AFTER UPDATE ON messages BEGIN
      INSERT INTO messages_fts(messages_fts, rowid, subject, sender, sender_name, snippet, body_text)
      VALUES ('delete', old.rowid, old.subject, old.sender, old.sender_name, old.snippet, old.body_text);
      INSERT INTO messages_fts(rowid, subject, sender, sender_name, snippet, body_text)
      VALUES (new.rowid, new.subject, new.sender, new.sender_name, new.snippet, new.body_text);
    END;

    CREATE TABLE IF NOT EXISTS mailboxes (
      account_id TEXT NOT NULL,
      name TEXT NOT NULL,
      attributes TEXT DEFAULT '',
      uidvalidity INTEGER DEFAULT 0,
      last_uid INTEGER DEFAULT 0,
      PRIMARY KEY (account_id, name)
    );

    CREATE TABLE IF NOT EXISTS examples (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      kind TEXT NOT NULL,
      account_id TEXT NOT NULL,
      uid INTEGER NOT NULL,
      mailbox TEXT DEFAULT '',
      sender TEXT DEFAULT '',
      sender_name TEXT DEFAULT '',
      subject TEXT DEFAULT '',
      snippet TEXT DEFAULT '',
      source TEXT DEFAULT '',
      created_at TEXT DEFAULT ''
    );
    CREATE INDEX IF NOT EXISTS idx_examples_kind ON examples(kind, account_id);

    CREATE TABLE IF NOT EXISTS notes (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      account_id TEXT NOT NULL,
      uid INTEGER NOT NULL,
      mailbox TEXT DEFAULT '',
      kind TEXT NOT NULL,
      text TEXT DEFAULT '',
      created_at TEXT DEFAULT ''
    );

    CREATE TABLE IF NOT EXISTS tasks (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      kind TEXT NOT NULL,
      account_id TEXT NOT NULL,
      uid INTEGER DEFAULT 0,
      mailbox TEXT DEFAULT '',
      payload TEXT DEFAULT '{}',
      state TEXT DEFAULT 'queued',
      attempts INTEGER DEFAULT 0,
      last_error TEXT DEFAULT '',
      created_at TEXT DEFAULT '',
      updated_at TEXT DEFAULT ''
    );
    CREATE UNIQUE INDEX IF NOT EXISTS idx_tasks_active
      ON tasks(kind, account_id, mailbox, uid) WHERE state IN ('queued', 'running');
    CREATE INDEX IF NOT EXISTS idx_tasks_state ON tasks(state);

    CREATE TABLE IF NOT EXISTS chat_messages (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      role TEXT NOT NULL,
      content TEXT NOT NULL,
      created_at TEXT DEFAULT ''
    );

    CREATE TABLE IF NOT EXISTS meta (
      key TEXT PRIMARY KEY,
      value TEXT DEFAULT ''
    );
    """

    // MARK: Messages (upsert only — no delete API, never-delete by structure)
    func upsertMessage(_ message: MailMessage) throws {
        var m = message
        m.repairShiftedHeaders()
        let now = Self.now
        // Allocate inside the INSERT so concurrent writers cannot reserve the same ID.
        let sql = """
        INSERT INTO messages (account_id, uid, mailbox, subject, sender, sender_name, date,
          date_epoch, snippet, body_text, body_html, has_attachments, attachments, flags, size,
          message_id, agent_done, agent_done_by, first_seen, updated_at, short_id, raw_source, "to")
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?22, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?17, ?18, ?19,
          COALESCE((SELECT short_id FROM messages WHERE account_id=?1 AND mailbox=?3 AND uid=?2),
            MAX(COALESCE((SELECT MAX(short_id) FROM messages),15),
                COALESCE((SELECT CAST(value AS INTEGER) FROM meta WHERE key='shortID.high'),15))+1), ?21, ?23)
        ON CONFLICT(account_id, mailbox, uid) DO UPDATE SET
          subject = excluded.subject,
          sender = excluded.sender,
          sender_name = excluded.sender_name,
          date = excluded.date,
          date_epoch = excluded.date_epoch,
          snippet = excluded.snippet,
          body_text = excluded.body_text,
          body_html = excluded.body_html,
          has_attachments = excluded.has_attachments,
          attachments = excluded.attachments,
          flags = excluded.flags,
          size = excluded.size,
          message_id = excluded.message_id,
          updated_at = excluded.updated_at,
          short_id = excluded.short_id,
          raw_source = excluded.raw_source,
          "to" = excluded."to"
        """
        try db.run(sql) { s in
            s.bindText(m.accountID, 1).bindInt(m.uid, 2).bindText(m.mailbox, 3)
             .bindText(m.subject, 4).bindText(m.sender, 5).bindText(m.senderName, 6)
             .bindText(m.date, 7).bindInt(Self.epoch(m.date), 22).bindText(m.snippet, 8).bindText(m.bodyText, 9)
             .bindText(m.bodyHTML, 10).bindInt(m.hasAttachments ? 1 : 0, 11)
             .bindText(m.attachmentsJSON, 12).bindText(m.flags.joined(separator: " "), 13)
             .bindInt(m.size, 14).bindText(m.messageID, 15)
             .bindInt(m.agentDone ? 1 : 0, 16)
             .bindText(m.agentDoneBy, 17)
             .bindText(m.firstSeen.isEmpty ? now : m.firstSeen, 18)
             .bindText(now, 19)
             .bindText(m.rawSource, 21).bindText(m.to, 23)
        }
    }

    private func hydrate(_ s: DB.Stmt) -> MailMessage {
        var m = MailMessage(accountID: s.text(0) ?? "", uid: Int(s.int64(1)))
        m.mailbox = s.text(2) ?? ""
        m.subject = s.text(3) ?? ""
        m.sender = s.text(4) ?? ""
        m.senderName = s.text(5) ?? ""
        m.date = s.text(6) ?? ""
        m.snippet = s.text(7) ?? ""
        m.bodyText = s.text(8) ?? ""
        m.bodyHTML = s.text(9) ?? ""
        m.hasAttachments = s.int64(10) != 0
        m.attachmentsJSON = s.text(11) ?? "[]"
        let flags = s.text(12) ?? ""
        m.flags = flags.split(separator: " ").map(String.init)
        m.size = Int(s.int64(13))
        m.messageID = s.text(14) ?? ""
        m.agentDone = s.int64(15) != 0
        m.agentDoneBy = s.text(16) ?? ""
        m.firstSeen = s.text(17) ?? ""
        m.updatedAt = s.text(18) ?? ""
        m.shortID = Int(s.int64(19))
        m.rawSource = s.text(20) ?? ""
        m.to = s.text(21) ?? ""
        return m
    }

    private static let msgCols = """
    SELECT account_id, uid, mailbox, subject, sender, sender_name, date, snippet,
           body_text, body_html, has_attachments, attachments, flags, size,
           message_id, agent_done, agent_done_by, first_seen, updated_at,
           short_id, raw_source, "to" FROM messages
    """

    /// One stored message. `mailbox` nil means "whichever row holds this
    /// uid" — only unambiguous while an account has no UID shared between
    /// folders; the sync and UI paths always know the folder.
    func message(accountID: String, uid: Int, mailbox: String? = nil) throws -> MailMessage? {
        if let mailbox {
            let s = try db.stmt(Self.msgCols + " WHERE account_id = ?1 AND mailbox = ?2 AND uid = ?3")
            s.bindText(accountID, 1).bindText(mailbox, 2).bindInt(uid, 3)
            return s.step() ? hydrate(s) : nil
        }
        let s = try db.stmt(Self.msgCols + " WHERE account_id = ?1 AND uid = ?2 ORDER BY rowid")
        s.bindText(accountID, 1).bindInt(uid, 2)
        return s.step() ? hydrate(s) : nil
    }

    // SQLite LIKE treats backslash literally. Match one IMAP flag, not two slashes.
    private static let visible = #"(' ' || COALESCE(flags, '') || ' ') NOT LIKE '% \Deleted %'"#

    struct DailyCounts {
        var inbox = 0
        var spam = 0
        var summary: String {
            let total = inbox + spam
            return "Today · \(total) email\(total == 1 ? "" : "s") · \(inbox) Inbox · \(spam) Spam"
        }
    }

    /// Same local day and visible folders as /today, without its listing limit.
    func dailyCounts(day: DateInterval, spamFolders: [String: String]) throws -> [String: DailyCounts] {
        var result = [String: DailyCounts]()
        for (account, spam) in spamFolders {
            let rows = try db.stmt("""
                SELECT mailbox, COUNT(*) FROM messages
                WHERE account_id=?1 AND mailbox IN ('INBOX', ?2) AND \(Self.visible)
                  AND date_epoch >= ?3 AND date_epoch < ?4
                GROUP BY mailbox
                """)
            rows.bindText(account, 1).bindText(spam, 2)
                .bindInt(Int(day.start.timeIntervalSince1970), 3)
                .bindInt(Int(day.end.timeIntervalSince1970), 4)
            var counts = DailyCounts()
            while rows.step() {
                if rows.text(0) == "INBOX" { counts.inbox = Int(rows.int64(1)) }
                else { counts.spam = Int(rows.int64(1)) }
            }
            result[account] = counts
        }
        return result
    }

    func mailOnDay(accountID: String, mailbox: String, day: DateInterval, limit: Int) throws -> [MailMessage] {
        let stmt = try db.stmt(Self.msgCols + """
         WHERE account_id=?1 AND mailbox=?2 AND \(Self.visible)
           AND date_epoch >= ?3 AND date_epoch < ?4
         ORDER BY date_epoch DESC, uid DESC LIMIT ?5
        """)
        stmt.bindText(accountID, 1).bindText(mailbox, 2)
            .bindInt(Int(day.start.timeIntervalSince1970), 3)
            .bindInt(Int(day.end.timeIntervalSince1970), 4).bindInt(limit, 5)
        var rows = [MailMessage]()
        while stmt.step() { rows.append(hydrate(stmt)) }
        return rows
    }

    func recentMail(accountID: String, mailbox: String, since: Date, through: Date, limit: Int) throws -> [MailMessage] {
        let stmt = try db.stmt(Self.msgCols + """
         WHERE account_id=?1 AND mailbox=?2 AND \(Self.visible)
           AND (date_epoch BETWEEN ?3 AND ?6 OR (date_epoch = 0 AND agent_done_by != 'system' AND first_seen BETWEEN ?4 AND ?7))
         ORDER BY date_epoch DESC, uid DESC LIMIT ?5
        """)
        stmt.bindText(accountID, 1).bindText(mailbox, 2).bindInt(Int(since.timeIntervalSince1970), 3)
            .bindText(ISO8601DateFormatter().string(from: since), 4).bindInt(limit, 5)
            .bindInt(Int(through.timeIntervalSince1970), 6).bindText(ISO8601DateFormatter().string(from: through), 7)
        var rows = [MailMessage]()
        while stmt.step() { rows.append(hydrate(stmt)) }
        return rows
    }

    func recordArrival(account: String, uid: Int) throws {
        try db.run("""
        INSERT INTO meta(key,value)
        SELECT 'arrival.' || short_id, '1' FROM messages WHERE account_id=?1 AND mailbox='INBOX' AND uid=?2
        UNION ALL SELECT 'counter.new_messages', '1'
        ON CONFLICT(key) DO UPDATE SET value=CAST(value AS INTEGER)+1
        """) { $0.bindText(account, 1).bindInt(uid, 2) }
    }

    func messages(accountID: String, mailbox: String, includeDeleted: Bool = false,
                  limit: Int = 500, offset: Int = 0,
                  sortKey: String = "date", sortAsc: Bool = false) throws -> [MailMessage] {
        let hidden = includeDeleted ? "" : "AND \(Self.visible)"
        let s = try db.stmt(Self.msgCols + " WHERE account_id = ?1 AND mailbox = ?2 \(hidden)\n"
            + Self.orderSQL(sortKey: sortKey, sortAsc: sortAsc) + " LIMIT ?3 OFFSET ?4")
        s.bindText(accountID, 1).bindText(mailbox, 2).bindInt(limit, 3).bindInt(offset, 4)
        var out: [MailMessage] = []
        while s.step() { out.append(hydrate(s)) }
        return out
    }

    func pendingMessages(accountID: String, limit: Int = 100) throws -> [MailMessage] {
        let s = try db.stmt(Self.msgCols +
        " WHERE account_id = ?1 AND agent_done = 0 AND \(Self.visible) ORDER BY date_epoch DESC, uid DESC LIMIT ?2")
        s.bindText(accountID, 1).bindInt(limit, 2)
        var out: [MailMessage] = []
        while s.step() { out.append(hydrate(s)) }
        return out
    }

    /// v0.25.6: rows whose stored raw source is a bare "{n}" IMAP literal
    /// marker (the pre-v0.25.6 parser bug) — candidates for the on-demand
    /// repair sweep. GLOB is a coarse prefilter; the caller re-checks with
    /// IMAPClient.isLiteralMarker (exactly digits between the braces).
    func messagesWithJunkRaw(accountID: String, limit: Int) throws -> [MailMessage] {
        let s = try db.stmt(Self.msgCols +
        " WHERE account_id = ?1 AND raw_source GLOB '{[0-9]*}' ORDER BY updated_at ASC LIMIT ?2")
        s.bindText(accountID, 1).bindInt(limit, 2)
        var out: [MailMessage] = []
        while s.step() {
            let m = hydrate(s)
            if IMAPClient.isLiteralMarker(m.rawSource) { out.append(m) }
        }
        return out
    }

    func messagesInMailboxes(accountID: String, mailboxes: [String], limitPer: Int) throws -> [MailMessage] {
        var out: [MailMessage] = []
        for mb in mailboxes { out.append(contentsOf: try messages(accountID: accountID, mailbox: mb, includeDeleted: false, limit: limitPer)) }
        return out
    }

    func setAgentDone(accountID: String, uid: Int, done: Bool, by: String, mailbox: String? = nil) throws {
        try db.run("UPDATE messages SET agent_done = ?1, agent_done_by = ?2, updated_at = ?3 WHERE account_id = ?4 AND uid = ?5 AND (?6 = '' OR mailbox = ?6)") { s in
            s.bindInt(done ? 1 : 0, 1).bindText(by, 2).bindText(Self.now, 3)
             .bindText(accountID, 4).bindInt(uid, 5).bindText(mailbox ?? "", 6)
        }
    }

    func setFlags(accountID: String, uid: Int, flags: [String], mailbox: String? = nil) throws {
        if let mailbox {
            try db.run("UPDATE messages SET flags = ?1, updated_at = ?2 WHERE account_id = ?3 AND mailbox = ?4 AND uid = ?5") { s in
                s.bindText(flags.joined(separator: " "), 1).bindText(Self.now, 2)
                 .bindText(accountID, 3).bindText(mailbox, 4).bindInt(uid, 5)
            }
            return
        }
        try db.run("UPDATE messages SET flags = ?1, updated_at = ?2 WHERE account_id = ?3 AND uid = ?4") { s in
            s.bindText(flags.joined(separator: " "), 1).bindText(Self.now, 2)
             .bindText(accountID, 3).bindInt(uid, 4)
        }
    }

    /// One SQLite statement moves the message and its history. A conflicting
    /// destination fails the entire operation, leaving both messages intact.
    func setMailbox(accountID: String, uid: Int, from: String, mailbox: String, newUID: Int? = nil) throws {
        try db.run("UPDATE messages SET mailbox = ?1, updated_at = ?2, uid = ?6 WHERE account_id = ?3 AND mailbox = ?4 AND uid = ?5") { s in
            s.bindText(mailbox, 1).bindText(Self.now, 2).bindText(accountID, 3).bindText(from, 4).bindInt(uid, 5).bindInt(newUID ?? uid, 6)
        }
    }

    /// Count all visible physical folders in one pass for the sidebar.
    func visibleCounts() throws -> [String: [String: Int]] {
        let s = try db.stmt("SELECT account_id, mailbox, COUNT(*) FROM messages WHERE " + Self.visible + " GROUP BY account_id, mailbox")
        var counts = [String: [String: Int]]()
        while s.step() {
            if let id = s.text(0), let name = s.text(1) { counts[id, default: [:]][name] = Int(s.int64(2)) }
        }
        return counts
    }

    enum SearchScope: Equatable {
        case folders([String: String])
        case folder(accountID: String, mailbox: String)
        case account(accountID: String)
        case all
    }

    func search(query: String, scope: SearchScope, limit: Int = 200,
                sortKey: String = "date", sortAsc: Bool = false) throws -> [MailMessage] {
        try list(query: query, scope: scope, limit: limit, sortKey: sortKey, sortAsc: sortAsc)
    }

    func list(query: String?, scope: SearchScope, limit: Int = -1,
              sortKey: String = "date", sortAsc: Bool = false) throws -> [MailMessage] {
        let tokens = Self.searchTokens(query ?? "")
        guard query == nil || !tokens.isEmpty else { return [] }
        let fields = ["subject", "sender", "sender_name", "\"to\"", "snippet", "body_text"]
        // A word-prefix index cannot safely prefilter arbitrary substrings.
        var clauses = [Self.visible]
        var values: [String] = []
        func bind(_ text: String) -> String {
            values.append(text)
            return "?\(values.count)"
        }
        switch scope {
        case .folders(let paths):
            guard !paths.isEmpty else { return [] }
            let pairs = paths.map { account, mailbox in
                "(account_id = \(bind(account)) AND mailbox = \(bind(mailbox)))"
            }
            clauses.append("(" + pairs.joined(separator: " OR ") + ")")
        case .folder(let account, let mailbox):
            clauses.append("account_id = \(bind(account)) AND mailbox = \(bind(mailbox))")
        case .account(let account):
            clauses.append("account_id = \(bind(account))")
        case .all: break
        }
        for token in tokens {
            if !token.quoted {
                switch token.literal.lowercased() {
                case "is:pending": clauses.append("agent_done = 0"); continue
                case "is:done": clauses.append("agent_done = 1"); continue
                case "is:starred": clauses.append(#"(' ' || flags || ' ') LIKE '% \Flagged %'"#); continue
                case "has:attachment": clauses.append("has_attachments = 1"); continue
                default: break
                }
                if token.literal.hasPrefix("#"), let id = Int(token.literal.dropFirst(), radix: 16), id >= 16 {
                    clauses.append("short_id = \(id)")
                    continue
                }
            }
            let (clause, value) = Self.tokenClause(token, fields: fields, slot: values.count + 1)
            clauses.append(clause)
            values.append(value)
        }
        let sql = Self.msgCols + " WHERE " + clauses.joined(separator: " AND ")
            + Self.orderSQL(sortKey: sortKey, sortAsc: sortAsc) + " LIMIT ?\(values.count + 1)"
        let statement = try db.stmt(sql)
        for (index, value) in values.enumerated() { statement.bindText(value, Int32(index + 1)) }
        statement.bindInt(limit, Int32(values.count + 1))
        var out: [MailMessage] = []
        while statement.step() { out.append(hydrate(statement)) }
        return out
    }

    /// One token's match clause: quoted → case-sensitive GLOB; bare →
    /// case-insensitive LIKE (SQLite's LIKE is case-insensitive by default).
    private static func tokenClause(_ t: SearchToken, fields: [String], slot: Int)
        -> (clause: String, value: String) {
        if t.quoted {
            var g = t.literal
            g = g.replacingOccurrences(of: "[", with: "[[]")
            g = g.replacingOccurrences(of: "*", with: "[*]")
            g = g.replacingOccurrences(of: "?", with: "[?]")
            let ors = fields.map { "\($0) GLOB ?\(slot)" }.joined(separator: " OR ")
            return ("(\(ors))", "*\(g)*")
        }
        var p = ""
        for ch in t.literal {
            switch ch {
            case "*": p += "%"
            case "?": p += "_"
            default: p += escapeLike(String(ch))
            }
        }
        let ors = fields.map { "mail_lower(\($0)) LIKE ?\(slot) ESCAPE '\\'" }.joined(separator: " OR ")
        return ("(\(ors))", "%\(p.lowercased())%")
    }

    struct SearchToken { var literal: String; var quoted: Bool }

    /// Query translation: `"quoted phrase"` → case-sensitive substring;
    /// bare words are case-insensitive substrings; `*` = any run, `?` = one
    /// char; space-separated tokens AND together.
    static func searchTokens(_ query: String) -> [SearchToken] {
        var out: [SearchToken] = []
        var i = query.startIndex
        let end = query.endIndex
        while i < end {
            let c = query[i]
            if c == " " || c == "\t" || c == "\n" { i = query.index(after: i); continue }
            if c == "\"" {
                var j = query.index(after: i)
                var lit = ""
                while j < end, query[j] != "\"" {
                    lit.append(query[j]); j = query.index(after: j)
                }
                if j < end { i = query.index(after: j) } else { i = end }
                guard !lit.isEmpty else { continue }
                out.append(SearchToken(literal: lit, quoted: true))
                continue
            }
            var j = i
            var lit = ""
            while j < end {
                let d = query[j]
                if d == " " || d == "\t" || d == "\n" || d == "\"" { break }
                lit.append(d); j = query.index(after: j)
            }
            i = j
            guard !lit.isEmpty else { continue }
            out.append(SearchToken(literal: lit, quoted: false))
        }
        return out
    }

    private static func escapeLike(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
         .replacingOccurrences(of: "%", with: "\\%")
         .replacingOccurrences(of: "_", with: "\\_")
    }

    /// Resolve a chat mention like "#1A" (v0.15.0): the hex short id.
    func message(shortHex hex: String) throws -> MailMessage? {
        guard let id = Int(hex, radix: 16) else { return nil }
        let s = try db.stmt(Self.msgCols + " WHERE short_id = ?1 AND \(Self.visible) LIMIT 1")
        s.bindInt(id, 1)
        return s.step() ? hydrate(s) : nil
    }

    func count(accountID: String, mailbox: String? = nil, pendingOnly: Bool = false) throws -> Int {
        var sql = "SELECT COUNT(*) FROM messages WHERE account_id = ?1 AND \(Self.visible)"
        if mailbox != nil { sql += " AND mailbox = ?2" }
        if pendingOnly { sql += " AND agent_done = 0" }
        let s = try db.stmt(sql)
        s.bindText(accountID, 1)
        if let mailbox { s.bindText(mailbox, 2) }
        return s.step() ? Int(s.int64(0)) : 0
    }

    // MARK: Delete sprint (SPEC §5.3)

    /// Removes store rows for messages the server has expunged (their `\Deleted`
    /// flag was finalized server-side). Returns how many rows went.
    @discardableResult
    func expungeDeleted(accountID: String, mailbox: String) throws -> Int {
        let s = try db.stmt("SELECT COUNT(*) FROM messages WHERE account_id = ?1 AND mailbox = ?2 AND flags LIKE '%Deleted%'")
        s.bindText(accountID, 1)
        s.bindText(mailbox, 2)
        let n = s.step() ? Int(s.int64(0)) : 0
        try db.run("DELETE FROM messages WHERE account_id = ?1 AND mailbox = ?2 AND flags LIKE '%Deleted%'",
                { st in st.bindText(accountID, 1); st.bindText(mailbox, 2) })
        return n
    }

    /// Reconcile headers without loading bodies, attachments or raw MIME into memory.
    func cachedFlags(accountID: String, mailbox: String) throws -> [Int: [String]] {
        let q = try db.stmt("SELECT uid, flags FROM messages WHERE account_id = ?1 AND mailbox = ?2")
        q.bindText(accountID, 1).bindText(mailbox, 2)
        var result: [Int: [String]] = [:]
        while q.step() {
            result[Int(q.int64(0))] = (q.text(1) ?? "").split(separator: " ").map(String.init)
        }
        return result
    }

    func deleteMessage(accountID: String, mailbox: String, uid: Int) throws {
        try db.run("DELETE FROM messages WHERE account_id = ?1 AND mailbox = ?2 AND uid = ?3") { s in
            s.bindText(accountID, 1).bindText(mailbox, 2).bindInt(uid, 3)
        }
    }

    // MARK: Mailboxes / meta

    func upsertMailbox(accountID: String, name: String, attributes: String, uidvalidity: Int, lastUID: Int) throws {
        try db.run("""
        INSERT INTO mailboxes (account_id, name, attributes, uidvalidity, last_uid)
        VALUES (?1, ?2, ?3, ?4, ?5)
        ON CONFLICT(account_id, name) DO UPDATE SET
          attributes = excluded.attributes, uidvalidity = excluded.uidvalidity,
          last_uid = MAX(mailboxes.last_uid, excluded.last_uid)
        """) { s in
            s.bindText(accountID, 1).bindText(name, 2).bindText(attributes, 3)
             .bindInt(uidvalidity, 4).bindInt(lastUID, 5)
        }
    }

    func mailboxRow(accountID: String, name: String) throws -> (uidvalidity: Int, lastUID: Int)? {
        let s = try db.stmt("SELECT uidvalidity, last_uid FROM mailboxes WHERE account_id = ?1 AND name = ?2")
        s.bindText(accountID, 1).bindText(name, 2)
        guard s.step() else { return nil }
        return (Int(s.int64(0)), Int(s.int64(1)))
    }

    func mailboxes(accountID: String) throws -> [(name: String, attributes: String)] {
        let s = try db.stmt("SELECT name, attributes FROM mailboxes WHERE account_id = ?1 ORDER BY name")
        s.bindText(accountID, 1)
        var out: [(String, String)] = []
        while s.step() { out.append((s.text(0) ?? "", s.text(1) ?? "")) }
        return out
    }

    func meta(_ key: String) throws -> String? {
        try db.string("SELECT value FROM meta WHERE key = ?1") { $0.bindText(key, 1) }
    }

    func setMeta(_ key: String, _ value: String) throws {
        try db.run("INSERT INTO meta (key, value) VALUES (?1, ?2) ON CONFLICT(key) DO UPDATE SET value = excluded.value") { s in
            s.bindText(key, 1).bindText(value, 2)
        }
    }

    // MARK: Examples / notes

    func addExample(_ e: ExampleRow) throws -> Int64 {
        let s = try db.stmt("""
        INSERT INTO examples (kind, account_id, uid, mailbox, sender, sender_name, subject, snippet, source, created_at)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
        """)
        s.bindText(e.kind, 1).bindText(e.accountID, 2).bindInt(e.uid, 3)
         .bindText(e.mailbox, 4).bindText(e.sender, 5).bindText(e.senderName, 6)
         .bindText(e.subject, 7).bindText(e.snippet, 8).bindText(e.source, 9)
         .bindText(e.createdAt.isEmpty ? Self.now : e.createdAt, 10)
        guard sqlite3_step(s.stmt) == SQLITE_DONE else {
            throw MailStoreError.sql(String(cString: sqlite3_errmsg(db.handle)), "Save example")
        }
        return s.lastInsertRowID
    }

    func hasExample(kind: String, accountID: String, uid: Int, mailbox: String) throws -> Bool {
        try db.int("SELECT COUNT(*) FROM examples WHERE kind = ?1 AND account_id = ?2 AND uid = ?3 AND mailbox = ?4") { s in
            s.bindText(kind, 1).bindText(accountID, 2).bindInt(uid, 3).bindText(mailbox, 4)
        } > 0
    }

    func examples(kind: String, accountID: String? = nil, limit: Int = 50, feedbackOnly: Bool = false) throws -> [ExampleRow] {
        let sql = """
        SELECT id, kind, account_id, uid, mailbox, sender, sender_name, subject, snippet, source, created_at
        FROM examples WHERE kind = ?1 \(feedbackOnly ? "AND source != 'agent'" : "") \(accountID == nil ? "" : "AND account_id = ?2")
        ORDER BY id DESC LIMIT ?\(accountID == nil ? 2 : 3)
        """
        let s = try db.stmt(sql)
        s.bindText(kind, 1)
        if let accountID { s.bindText(accountID, 2) }
        s.bindInt(limit, accountID == nil ? 2 : 3)
        var out: [ExampleRow] = []
        while s.step() {
            var e = ExampleRow()
            e.id = s.int64(0); e.kind = s.text(1) ?? ""; e.accountID = s.text(2) ?? ""
            e.uid = Int(s.int64(3)); e.mailbox = s.text(4) ?? ""; e.sender = s.text(5) ?? ""
            e.senderName = s.text(6) ?? ""; e.subject = s.text(7) ?? ""; e.snippet = s.text(8) ?? ""
            e.source = s.text(9) ?? ""; e.createdAt = s.text(10) ?? ""
            out.append(e)
        }
        return out
    }

    func exampleCount(kind: String, accountID: String? = nil) throws -> Int {
        var sql = "SELECT COUNT(*) FROM examples WHERE kind = ?1"
        if accountID != nil { sql += " AND account_id = ?2" }
        let s = try db.stmt(sql)
        s.bindText(kind, 1)
        if let accountID { s.bindText(accountID, 2) }
        return s.step() ? Int(s.int64(0)) : 0
    }

    func addNote(_ n: NoteRow) throws {
        try db.run("""
        INSERT INTO notes (account_id, uid, mailbox, kind, text, created_at)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6)
        """) { s in
            s.bindText(n.accountID, 1).bindInt(n.uid, 2).bindText(n.mailbox, 3)
             .bindText(n.kind, 4).bindText(n.text, 5)
             .bindText(n.createdAt.isEmpty ? Self.now : n.createdAt, 6)
        }
    }

    func notes(accountID: String, uid: Int, mailbox: String? = nil) throws -> [NoteRow] {
        if let mailbox {
            let s = try db.stmt("SELECT id, account_id, uid, mailbox, kind, text, created_at FROM notes WHERE account_id = ?1 AND mailbox = ?2 AND uid = ?3 ORDER BY id")
            s.bindText(accountID, 1).bindText(mailbox, 2).bindInt(uid, 3)
            var out: [NoteRow] = []
            while s.step() {
                var n = NoteRow()
                n.id = s.int64(0); n.accountID = s.text(1) ?? ""; n.uid = Int(s.int64(2))
                n.mailbox = s.text(3) ?? ""; n.kind = s.text(4) ?? ""; n.text = s.text(5) ?? ""
                n.createdAt = s.text(6) ?? ""
                out.append(n)
            }
            return out
        }
        let s = try db.stmt("SELECT id, account_id, uid, mailbox, kind, text, created_at FROM notes WHERE account_id = ?1 AND uid = ?2 ORDER BY id")
        s.bindText(accountID, 1).bindInt(uid, 2)
        var out: [NoteRow] = []
        while s.step() {
            var n = NoteRow()
            n.id = s.int64(0); n.accountID = s.text(1) ?? ""; n.uid = Int(s.int64(2))
            n.mailbox = s.text(3) ?? ""; n.kind = s.text(4) ?? ""; n.text = s.text(5) ?? ""
            n.createdAt = s.text(6) ?? ""
            out.append(n)
        }
        return out
    }

    /// The inspector and classifier must agree on which corrections are used.
    func feedbackHistory(accountID: String) throws -> [NoteRow] {
        let s = try db.stmt("SELECT id, uid, mailbox, kind, text, created_at FROM notes WHERE account_id=?1 ORDER BY id DESC")
        s.bindText(accountID, 1)
        var rows = [NoteRow]()
        while s.step() {
            rows.append(NoteRow(id: s.int64(0), accountID: accountID, uid: Int(s.int64(1)), mailbox: s.text(2) ?? "",
                                kind: s.text(3) ?? "", text: s.text(4) ?? "", createdAt: s.text(5) ?? ""))
        }
        return rows
    }

    func guidance(accountID: String, limit: Int) throws -> [NoteRow] {
        let s = try db.stmt("""
        SELECT n.id,n.uid,n.mailbox,n.kind,n.text,n.created_at FROM notes n
        WHERE n.account_id=?1 AND n.kind IN ('lesson','attention','spam-exception','importance-exception')
          AND (n.kind NOT IN ('lesson','attention') OR NOT EXISTS (
            SELECT 1 FROM notes newer WHERE newer.account_id=n.account_id AND newer.uid=n.uid AND newer.mailbox=n.mailbox
              AND newer.id>n.id AND newer.kind=n.kind))
        ORDER BY n.id DESC LIMIT ?2
        """)
        s.bindText(accountID, 1).bindInt(limit, 2)
        var rows: [NoteRow] = []
        while s.step() {
            rows.append(NoteRow(id: s.int64(0), accountID: accountID, uid: Int(s.int64(1)), mailbox: s.text(2) ?? "",
                kind: s.text(3) ?? "", text: s.text(4) ?? "", createdAt: s.text(5) ?? ""))
        }
        return rows
    }

    // MARK: Tasks

    @discardableResult
    func enqueueTask(_ t: TaskRow) throws -> Bool {
        let now = Self.now
        let s = try db.stmt("""
        INSERT INTO tasks (kind, account_id, uid, mailbox, payload, state, created_at, updated_at)
        VALUES (?1, ?2, ?3, ?4, ?5, 'queued', ?6, ?7)
        ON CONFLICT(kind, account_id, mailbox, uid) WHERE state IN ('queued', 'running')
        DO NOTHING RETURNING id
        """)
        s.bindText(t.kind, 1).bindText(t.accountID, 2).bindInt(t.uid, 3)
         .bindText(t.mailbox, 4).bindText(t.payload, 5)
         .bindText(now, 6).bindText(now, 7)
        let added = sqlite3_step(s.stmt)
        guard added == SQLITE_ROW ? sqlite3_step(s.stmt) == SQLITE_DONE : added == SQLITE_DONE else {
            throw MailStoreError.sql(String(cString: sqlite3_errmsg(db.handle)), "Enqueue task")
        }
        return added == SQLITE_ROW
    }

    func nextTask(only: Set<String>? = nil, excluding skipped: Set<Int64> = [],
                  offline: Set<String> = [], modelOffline: Bool = false) throws -> TaskRow? {
        // Newest mail first (v0.25.4 request): the queue is FIFO by id, but
        // a pass enqueues its backlog in pendingMessages order, which is now
        // date DESC. Tasks already queued before that change keep id order,
        // so the join puts the newest message of the whole queue on top.
        let s = try db.stmt("""
        SELECT t.id, t.kind, t.account_id, t.uid, t.mailbox, t.payload, t.state, t.attempts, t.last_error, t.created_at, t.updated_at
        FROM tasks t
        LEFT JOIN messages m ON m.account_id = t.account_id AND m.uid = t.uid AND m.mailbox = t.mailbox
        WHERE t.state = 'queued'
        ORDER BY COALESCE(m.date_epoch, 0) DESC, t.id ASC
        """)
        while true {
            guard s.step() else { return nil }
            if skipped.contains(s.int64(0)) { continue }
            let kind = s.text(1)
            if kind == TaskKind.classifyMessage && (modelOffline || offline.contains(s.text(2) ?? "")) { continue }
            if kind == TaskKind.chatReply && modelOffline { continue }
            guard let only else { break }
            if s.text(1) != TaskKind.classifyMessage && only.contains("aux") { break }
            let key = (s.text(2) ?? "") + "|" + String(s.int64(3)) + "|" + (s.text(4) ?? "")
            if s.text(1) == TaskKind.classifyMessage && only.contains(key) { break }
        }
        var t = TaskRow()
        t.id = s.int64(0); t.kind = s.text(1) ?? ""; t.accountID = s.text(2) ?? ""
        t.uid = Int(s.int64(3)); t.mailbox = s.text(4) ?? ""; t.payload = s.text(5) ?? "{}"
        t.state = s.text(6) ?? ""; t.attempts = Int(s.int64(7)); t.lastError = s.text(8) ?? ""
        t.createdAt = s.text(9) ?? ""; t.updatedAt = s.text(10) ?? ""
        return t
    }

    func markTask(_ id: Int64, state: String, error: String = "", bumpAttempts: Bool = false) throws {
        try db.run("""
        UPDATE tasks SET state = ?1, last_error = ?2,
          attempts = attempts + \(bumpAttempts ? 1 : 0), updated_at = ?3
        WHERE id = ?4
        """) { s in
            s.bindText(state, 1).bindText(error, 2).bindText(Self.now, 3).bindInt64(id, 4)
        }
    }

    func queuedTaskCount() throws -> Int {
        try db.int("SELECT COUNT(*) FROM tasks WHERE state='queued'")
    }

    func taskCounts() throws -> [String: Int] {
        let s = try db.stmt("SELECT state, COUNT(*) FROM tasks GROUP BY state")
        var out: [String: Int] = [:]
        while s.step() { out[s.text(0) ?? "?"] = Int(s.int64(1)) }
        return out
    }

    // MARK: Chat

    func addChatMessage(role: String, content: String) throws {
        try db.run("INSERT INTO chat_messages (role, content, created_at) VALUES (?1, ?2, ?3)") { s in
            s.bindText(role, 1).bindText(content, 2).bindText(Self.now, 3)
        }
    }

    func chatHistory(limit: Int = 40) throws -> [ChatRow] {
        let s = try db.stmt("SELECT id, role, content, created_at FROM chat_messages ORDER BY id DESC LIMIT ?1")
        s.bindInt(limit, 1)
        var out: [ChatRow] = []
        while s.step() {
            var c = ChatRow()
            c.id = s.int64(0); c.role = s.text(1) ?? ""; c.content = s.text(2) ?? ""
            c.createdAt = s.text(3) ?? ""
            out.append(c)
        }
        return out.reversed()
    }

    // MARK: Counters (daily report + status bar)

    func bumpCounter(_ key: String, by delta: Int = 1) throws {
        try db.run("INSERT INTO meta(key,value) VALUES(?1,?2) ON CONFLICT(key) DO UPDATE SET value = CAST(value AS INTEGER) + ?2") { s in
            s.bindText("counter.\(key)", 1).bindInt(delta, 2)
        }
    }

    func counter(_ key: String) -> Int {
        (try? meta("counter.\(key)").flatMap(Int.init)) ?? 0
    }
}
