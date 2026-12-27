// MIME.swift — outgoing message model + RFC 5322/2047/2045 builder.
// No dependencies: quoted-printable and base64 are hand-rolled (SPEC §4.1:
// "MIME multipart built in-app"). Used by SendingService / SMTPClient.

import Foundation

struct OutgoingAttachment {
    var filename: String
    var mime: String
    var data: Data

    static func inferMime(_ filename: String) -> String {
        switch (filename as NSString).pathExtension.lowercased() {
        case "pdf": return "application/pdf"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "txt", "text": return "text/plain; charset=UTF-8"
        case "html", "htm": return "text/html; charset=UTF-8"
        case "csv": return "text/csv; charset=UTF-8"
        case "json": return "application/json"
        case "zip": return "application/zip"
        case "ics": return "text/calendar"
        default: return "application/octet-stream"
        }
    }
}

struct OutgoingMail {
    var accountID: String = ""
    var from: String = ""
    var to: [String] = []
    var cc: [String] = []
    var subject: String = ""
    var text: String = ""
    var html: String? = nil
    var attachments: [OutgoingAttachment] = []
    var inReplyTo: String? = nil
    var references: [String] = []
}

enum MIME {

    // MARK: Public

    /// Compose accepts individual addresses and display names in the form
    /// Name <address>. Never pass pieces of a display name to MAIL RCPT.
    static func recipients(_ input: String) throws -> [String] {
        let invalid = AgentLoop.AgentError.simple("Check the recipient list. Use name@example.com or Name <name@example.com>.")
        guard input.rangeOfCharacter(from: .controlCharacters) == nil else { throw invalid }
        var groups = [String]()
        var group = ""
        var quoted = false
        for c in input {
            if c == "\"" { quoted.toggle() }
            if !quoted && (c == "," || c == ";") {
                groups.append(group)
                group = ""
            } else { group.append(c) }
        }
        guard !quoted else { throw invalid }
        groups.append(group)
        var addresses = [String]()
        for raw in groups {
            let item = raw.trimmingCharacters(in: .whitespaces)
            if let start = item.firstIndex(of: "<") {
                guard item.last == ">", !item[..<start].contains("@"), !item[..<start].contains(">") else { throw invalid }
                addresses.append(String(item[item.index(after: start)...].dropLast()).trimmingCharacters(in: .whitespaces))
            } else {
                addresses.append(contentsOf: item.split(whereSeparator: \.isWhitespace).map(String.init))
            }
        }
        guard addresses.allSatisfy(validAddress) else { throw invalid }
        return addresses
    }

    static func validAddress(_ address: String) -> Bool {
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
              !parts.contains(where: { $0.hasPrefix(".") || $0.hasSuffix(".") || $0.contains("..") }),
              address.rangeOfCharacter(from: .controlCharacters.union(.whitespacesAndNewlines)) == nil,
              address.rangeOfCharacter(from: CharacterSet(charactersIn: "<>,;:\"()[]\\")) == nil else { return false }
        return parts[1].split(separator: ".").allSatisfy { label in
            !label.hasPrefix("-") && !label.hasSuffix("-") && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }
    }

    /// Builds the full RFC 5322 message (headers + body, CRLF line endings).
    static func build(_ mail: OutgoingMail) -> String {
        var out: [String] = []
        out.append("From: \(mail.from)")
        if !mail.to.isEmpty { out.append("To: \(joinAddresses(mail.to))") }
        if !mail.cc.isEmpty { out.append("Cc: \(joinAddresses(mail.cc))") }
        out.append("Subject: \(encodeHeader(mail.subject))")
        out.append("Date: \(imapDateString(Date()))")
        out.append("Message-ID: <\(UUID().uuidString.lowercased())@macemailagent>")
        out.append("MIME-Version: 1.0")
        if let reply = mail.inReplyTo { out.append("In-Reply-To: \(reply)") }
        if !mail.references.isEmpty { out.append("References: \(mail.references.joined(separator: " "))") }

        let parts = bodyParts(mail)
        if parts.count == 1 {
            out.append("Content-Type: \(parts[0].contentType)")
            out.append("Content-Transfer-Encoding: \(parts[0].encoding)")
            out.append("")
            out.append(parts[0].body)
        } else {
            let boundary = "--_mea_\(UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: ""))"
            out.append("Content-Type: multipart/mixed; boundary=\"\(boundary)\"")
            out.append("")
            for part in parts {
                out.append("--\(boundary)")
                out.append("Content-Type: \(part.contentType)")
                out.append("Content-Transfer-Encoding: \(part.encoding)")
                if part.filename != nil {
                    out.append("Content-Disposition: attachment; filename=\"\(part.filename!)\"")
                }
                out.append("")
                out.append(part.body)
            }
            out.append("--\(boundary)--")
        }
        return out.joined(separator: "\r\n")
    }

    // MARK: Parts

    private struct Part {
        var contentType: String
        var encoding: String
        var body: String
        var filename: String? = nil
    }

    private static func bodyParts(_ mail: OutgoingMail) -> [Part] {
        var parts: [Part] = [Part(contentType: "text/plain; charset=UTF-8",
                                  encoding: "quoted-printable",
                                  body: quotedPrintable(mail.text))]
        if let html = mail.html, !html.isEmpty {
            parts.append(Part(contentType: "text/html; charset=UTF-8",
                              encoding: "quoted-printable",
                              body: quotedPrintable(html)))
        }
        for att in mail.attachments {
            parts.append(Part(contentType: att.mime,
                              encoding: "base64",
                              body: base64Wrapped(att.data),
                              filename: att.filename))
        }
        return parts
    }

    // MARK: Encodings

    /// Quoted-printable (RFC 2045): escape '=', non-ASCII and trailing spaces,
    /// soft-wrap at 76 chars. Line breaks survive as \r\n in `body`.
    static func quotedPrintable(_ s: String) -> String {
        let text = s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var out = ""
        for line in text.components(separatedBy: "\n") {
            var width = 0
            let bytes = line.utf8
            for index in bytes.indices {
                let byte = bytes[index]
                let whitespace = byte == 32 || byte == 9
                let printable = (33...126).contains(byte) && byte != 61
                let literal = printable || (whitespace && bytes.index(after: index) != bytes.endIndex)
                let length = literal ? 1 : 3
                if width + length > 75 {
                    out += "=\r\n"
                    width = 0
                }
                if literal { out.unicodeScalars.append(UnicodeScalar(byte)) }
                else { out += String(format: "=%02X", byte) }
                width += length
            }
            out += "\r\n"
        }
        return out
    }

    /// Base64 with CRLF line breaks every 76 chars (RFC 2045 §6.8).
    static func base64Wrapped(_ data: Data) -> String {
        let b64 = data.base64EncodedString()
        var out = ""
        var idx = b64.startIndex
        while idx < b64.endIndex {
            let end = b64.index(idx, offsetBy: min(76, b64.distance(from: idx, to: b64.endIndex)))
            out += b64[idx..<end] + "\r\n"
            idx = end
        }
        return out
    }

    /// RFC 2047 encoded-word when the header carries non-ASCII.
    static func encodeHeader(_ s: String) -> String {
        if s.unicodeScalars.allSatisfy({ $0.value < 127 }) { return s }
        return "=?UTF-8?B?\(Data(s.utf8).base64EncodedString())?="
    }

    private static func joinAddresses(_ list: [String]) -> String { list.joined(separator: ", ") }

    /// "Tue, 13 Dec 2026 23:30:00 +0300" — the format IMAP servers hand back.
    static func imapDateString(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return f.string(from: date)
    }
}
