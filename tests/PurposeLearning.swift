import Foundation

/// Optional local inference check using invented mail and a temporary database.
/// Pass the model ID as the first argument. Uses the default loopback server.
@main
struct PurposeLearning {
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ctx = try AppContext.make(directory: dir)
        try ctx.settings.update {
            $0.accounts = [AccountSettings(id: "test", host: "127.0.0.1", username: "test", password: "test")]
            $0.llm = LLMSettings(model: CommandLine.arguments[1], autoRun: false)
            $0.notifications.enabled = false
        }
        let cases = [
            ("alerts@reddit.example", "Trending posts picked for you", "Lena replied to your post in r/gardens",
             "Kai left a comment on your thread about tomatoes", "Top conversations we recommend in r/gardens"),
            ("updates@shop.example", "Save on new arrivals this week", "Your purchase has shipped",
             "Parcel 123 is out for delivery today", "Shop our weekly selection for less")
        ]
        for (sender, unwanted, wanted, keep, reject) in cases {
            for id in 1...31 {
                let item = MailMessage(accountID: "test", uid: id, mailbox: sender, subject: id == 1 ? wanted : unwanted, sender: sender)
                try ctx.learning.addExample(kind: id == 1 ? "not_spam" : "spam", from: item, source: id == 1 ? "user-unmove" : "user-move")
            }
            _ = try ctx.learning.compact()
            for subject in [keep, reject] {
                let probe = MailMessage(accountID: "test", uid: 99, mailbox: "INBOX", subject: subject, sender: sender)
                let result = try await ctx.loop.classify(probe)
                print(subject, result.kind, result.reason)
                guard result.evidence.contains("Purpose comparison"), (result.kind == "spam") == (subject == reject) else { exit(1) }
            }
        }
    }
}
