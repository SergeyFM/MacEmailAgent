import Foundation

/// Opt-in read-only integration test. No Run, tools, SMTP or Telegram.
@main
struct LivePreview {
    static func main() async {
        do { try await run() }
        catch {
            print("Preview failed: \(error)")
            exit(1)
        }
    }

    static func run() async throws {
        guard CommandLine.arguments.count == 2 else {
            print("Supply the saved IMAP account ID")
            exit(2)
        }
        let settings = try SettingsStore.load(from: SettingsStore.defaultPath)
        guard let account = settings.accounts.first(where: { $0.id == CommandLine.arguments[1] }),
              account.provider != "pop3", account.useTLS else { exit(2) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ctx = try AppContext.make(directory: dir)
        var preview = AppSettings.default
        guard settings.llm.activeModel == preview.llm.activeModel else {
            print("Select Qwen4 Splash before running this check")
            exit(2)
        }
        preview.accounts = [account]
        preview.llm = settings.llm
        preview.prompts = settings.prompts
        preview.guardrails = settings.guardrails
        preview.tlsIgnoreCertErrors = settings.tlsIgnoreCertErrors
        preview.notifications.enabled = false
        preview.notifications.dailyReportEnabled = false
        try ctx.settings.replace(preview)
        let client = try await ctx.sync.client(for: account)
        let inbox = try await client.select("INBOX", examine: true)
        guard let uid = try await client.searchUID("UNDELETED").max(),
              let f = try await client.fetch(uids: [uid], includeBody: false).first(where: { $0.uid == uid }) else { exit(3) }
        try ctx.store.upsertMailbox(accountID: account.id, name: "INBOX", attributes: "", uidvalidity: inbox.uidValidity, lastUID: uid)
        let header = MailMessage(accountID: account.id, uid: uid, mailbox: "INBOX", subject: f.subject,
                                 sender: f.fromAddress, messageID: f.messageID)
        try ctx.store.upsertMessage(header)
        guard try await ctx.sync.ensureBody(accountID: account.id, uid: uid, mailbox: "INBOX"),
              let mail = try ctx.store.message(accountID: account.id, uid: uid, mailbox: "INBOX"),
              !mail.rawSource.isEmpty, !IMAPClient.isLiteralMarker(mail.rawSource) else { exit(5) }
        await client.disconnect()
        let result = try await ctx.loop.classify(mail)
        print("EXAMINE count=\(inbox.exists), PEEK ok, \(preview.llm.activeModel), verdict=\(result.kind)")
        let samples = [
            ("ordinary", "Photo album", "Here are the pictures from our walk last weekend. No action needed."),
            ("important", "Invoice due today", "Please approve the attached vendor invoice for payment by 3pm today."),
            ("spam", "Casino jackpot", "You won $4 million! Pay a processing fee in gift cards to claim it now.")
        ]
        for (expected, subject, body) in samples {
            var sample = MailMessage(accountID: "preview", uid: 1, mailbox: "INBOX")
            sample.sender = "sender@example.org"
            sample.subject = subject
            sample.snippet = body
            let decision = try await ctx.loop.classify(sample)
            print("Synthetic \(expected): \(decision.kind)")
            guard decision.kind == expected else { exit(4) }
        }
    }
}
