// macOS curl negotiates STARTTLS on the same connection and supports
// implicit TLS and XOAUTH2. No shell, credentials in argv, or curlrc.
import Foundation

final class SMTPClient {
    private let log: LogStore?
    private let ignoreCert: Bool

    init(log: LogStore? = nil, ignoreCert: Bool = false) {
        self.log = log
        self.ignoreCert = ignoreCert
    }

    func submit(raw: String, mail: OutgoingMail, smtp: SMTPSettings, timeoutSeconds: Int = 60,
                oauth2User: String? = nil, oauth2Token: String? = nil) async throws {
        let recipients = mail.to + mail.cc
        guard !recipients.isEmpty, recipients.allSatisfy(MIME.validAddress), MIME.validAddress(mail.from) else {
            throw AgentLoop.AgentError.simple("Check the sender and recipient email addresses.")
        }
        let user = oauth2User ?? smtp.user
        let fields = recipients + [mail.from, mail.subject, user, smtp.password, oauth2Token ?? ""]
        guard fields.allSatisfy({ $0.rangeOfCharacter(from: .controlCharacters) == nil }),
              smtp.host.range(of: #"^[a-zA-Z0-9._-]+$"#, options: .regularExpression) != nil,
              (1...65535).contains(smtp.port), ["starttls", "implicit", "none"].contains(smtp.tls)
        else { throw AgentLoop.AgentError.simple("Invalid SMTP address or header") }
        guard smtp.tls != "none" || ["127.0.0.1", "localhost"].contains(smtp.host) else {
            throw AgentLoop.AgentError.simple("Choose STARTTLS or implicit TLS for remote SMTP")
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let message = dir.appendingPathComponent("message.eml")
        try Data(raw.utf8).write(to: message)
        let scheme = smtp.tls == "implicit" ? "smtps" : "smtp"
        var args = ["-q", "--silent", "--noproxy", "*", "--max-time", String(max(1, timeoutSeconds)),
                    "--url", "\(scheme)://\(smtp.host):\(smtp.port)", "--upload-file", message.path,
                    "--mail-from", mail.from, "--sasl-ir", "--config", "-"]
        if smtp.tls == "starttls" { args.append("--ssl-reqd") }
        if ignoreCert { args.append("--insecure") }
        for address in recipients { args += ["--mail-rcpt", address] }
        func escaped(_ value: String) -> String {
            value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        }
        let method = oauth2Token != nil ? "XOAUTH2" : smtp.auth == "login" ? "LOGIN" : "PLAIN"
        args += ["--login-options", "AUTH=\(method)"]
        var config = "user = \"\(escaped(user)):\(oauth2Token == nil ? escaped(smtp.password) : "")\"\n"
        if let token = oauth2Token { config += "oauth2-bearer = \"\(escaped(token))\"\n" }
        let process = Process()
        let input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = args
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // Register before launch so even a very fast submission cannot exit
        // between run() and installing the waiter. No nested run loop.
        let (exits, status) = AsyncStream<Int32>.makeStream()
        process.terminationHandler = { finished in
            status.yield(finished.terminationStatus)
            status.finish()
        }
        try Task.checkCancellation()
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        try input.fileHandleForWriting.write(contentsOf: Data(config.utf8))
        try input.fileHandleForWriting.close()
        let result = await withTaskCancellationHandler {
            var iterator = exits.makeAsyncIterator()
            return await iterator.next()
        } onCancel: { if process.isRunning { process.terminate() } }
        guard let result else { throw AgentLoop.AgentError.simple("Submission interrupted. Check delivery before retrying.") }
        guard result == 0 else {
            throw AgentLoop.AgentError.simple("SMTP submission failed at \(smtp.host) (curl \(result)). Check delivery before retrying.")
        }
        log?.append(category: "smtp", message: "SMTP server accepted the message")
    }
}
