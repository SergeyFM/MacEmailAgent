// Sending.swift — SendingService: the app's only outbound path besides
// Telegram. Submits via SMTP (SMTPClient) and appends the copy to the
// account's Sent mailbox over IMAP, so the mailbox stays the source of
// truth and the sent mail shows up in the browser like any other message.

import Foundation

enum SendOutcome: Equatable {
    case sent
    case sentWithoutCopy
    case notConfigured(String)
    case failed(String)

    var ok: Bool {
        switch self {
        case .sent, .sentWithoutCopy: return true
        default: return false
        }
    }

    var reason: String {
        switch self {
        case .sent: return "sent"
        case .sentWithoutCopy: return "The server accepted the message, but the app couldn’t save a Sent copy. Check Sent before sending again."
        case .notConfigured(let m): return m
        case .failed(let m): return m
        }
    }
}

final class SendingService {
    let settings: SettingsStore
    let log: LogStore
    let sync: SyncEngine
    let oauth: OAuthService

    init(settings: SettingsStore, log: LogStore, sync: SyncEngine, oauth: OAuthService) {
        self.settings = settings
        self.log = log
        self.sync = sync
        self.oauth = oauth
    }

    /// Sends one message. Never throws: failures come back as `.failed`
    /// (logged) so the compose window and smoke checks can branch on them.
    @discardableResult
    func send(_ mail0: OutgoingMail) async -> SendOutcome {
        var mail = mail0
        let snapshot = settings.settings
        let all = snapshot.accounts
        let acc = mail.accountID.isEmpty ? all.first : all.first { $0.id == mail.accountID }
        guard let acc else { return note(.notConfigured("smtp: no account configured")) }
        if mail.accountID.isEmpty { mail.accountID = acc.id }
        // v0.22.0: the sending account's own SMTP block; accounts written
        // before per-account SMTP existed fall back to the global one.
        let per = acc.smtp
        let smtp = (per.host.isEmpty && !per.enabled && per.user.isEmpty)
            ? snapshot.smtp : per
        guard smtp.enabled else { return note(.notConfigured("smtp: disabled in settings")) }
        guard !smtp.host.trimmingCharacters(in: .whitespaces).isEmpty else {
            return note(.notConfigured("smtp: no host configured"))
        }
        if mail.from.trimmingCharacters(in: .whitespaces).isEmpty {
            mail.from = !smtp.fromAddress.trimmingCharacters(in: .whitespaces).isEmpty
                ? smtp.fromAddress
                : (smtp.user.isEmpty ? acc.username : smtp.user)
        }
        guard !mail.to.isEmpty else { return note(.failed("smtp: no recipients")) }

        let raw = MIME.build(mail)
        let client = SMTPClient(log: log, ignoreCert: snapshot.tlsIgnoreCertErrors)
        do {
            // SMTP AUTH XOAUTH2 borrows the sending account's refresh token.
            var oauth2User: String? = nil
            var oauth2Token: String? = nil
            if smtp.auth == "oauth2" {
                let token = try await oauth.token(for: acc)
                oauth2User = acc.username
                oauth2Token = token
            }
            try await client.submit(raw: raw, mail: mail, smtp: smtp,
                                    timeoutSeconds: smtp.timeoutSeconds,
                                    oauth2User: oauth2User, oauth2Token: oauth2Token)
            do {
                guard try await sync.appendSent(accountID: mail.accountID, raw: raw) else { return note(.sentWithoutCopy) }
            } catch {
                log.append(category: "errors", level: .warn,
                           message: "smtp: sent copy append failed: \(error)")
                return note(.sentWithoutCopy)
            }
            return note(.sent)
        } catch {
            return note(.failed("smtp: \(error)"))
        }
    }

    private func note(_ outcome: SendOutcome) -> SendOutcome {
        log.append(category: "smtp", message: "smtp: \(outcome.reason)")
        return outcome
    }
}