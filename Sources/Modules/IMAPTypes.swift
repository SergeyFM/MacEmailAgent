// IMAPTypes.swift — value types shared by the IMAP client and the sync engine.

import Foundation

struct AttachmentPart: Equatable {
    var name: String
    var mime: String = ""
    var size: Int = 0
    var data: Data?
}

/// One message as returned by FETCH (headers always, body when requested).
struct FetchedMessage: Equatable {
    var uid: Int
    var flags: [String] = []
    var date: String = ""
    var fromName: String = ""
    var fromAddress: String = ""
    var toAddress: String = ""
    var subject: String = ""
    var bodyText: String = ""
    var bodyHTML: String = ""
    var messageID: String = ""
    var attachments: [AttachmentPart] = []
    var size: Int = 0
    var contentType: String = ""
    /// The RFC 5322 blob as the server sent it (BODY.PEEK[] / RETR) — the
    /// source view shows this verbatim (v0.15.0).
    var raw: String = ""
}

/// Result of SELECT/EXAMINE.
struct SelectResult: Equatable {
    var exists: Int = 0
    var recent: Int = 0
    var uidNext: Int = 0
    var uidValidity: Int = 0
    var flags: [String] = []
    var permanentFlags: [String] = []
    var readOnly: Bool = false
}

struct IMAPMailbox: Equatable {
    var name: String
    var attributes: [String] = []
    var isSpam: Bool { attributes.contains("\\Junk") || name.lowercased().contains("spam") || name.lowercased().contains("junk") }
    var isTrash: Bool { attributes.contains("\\Trash") }
}

enum IMAPError: Error, CustomStringConvertible {
    case connect(String)
    case tls(String)
    case closed(String)
    case timeout(String)
    case server(String)          // tagged NO/BAD
    case malformed(String)
    case notConnected

    var description: String {
        switch self {
        case .connect(let m): return "connect: \(m)"
        case .tls(let m): return "tls: \(m)"
        case .closed(let m): return "connection closed: \(m)"
        case .timeout(let m): return "timeout: \(m)"
        case .server(let m): return "server: \(m)"
        case .malformed(let m): return "malformed response: \(m)"
        case .notConnected: return "not connected"
        }
    }
}

/// Parses an IMAP date-time ("Tue, 08 Dec 2026 08:05:00 +0300") into a Date.
/// Nil when unparseable — callers decide the fallback (the delete sprint
/// keeps messages whose date it cannot read).
func parseIMAPDate(_ s: String) -> Date? {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
    return f.date(from: s)
}
