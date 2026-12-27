// ReadingPane.swift — sanitized-HTML rendering for the reading pane
// (SPEC §10.6: sanitized HTML; attachments open in registered apps).
// v0.20.0: four view modes (full web / HTML with pictures-fonts-CSS only /
// HTML without network / text), a To: header line, and a wider set of
// stripped elements so the pane cannot run scripts or reach out further.

import AppKit

/// How the reading pane renders one message (v0.20.0, toolbar popup).
enum ReadingViewMode: String, CaseIterable {
    /// As authored: scripts, iframes and remote resources all live.
    case fullWeb
    /// HTML with pictures, fonts and CSS; no scripts, no other embeds.
    case htmlMedia
    /// HTML with inline CSS but no network: remote pictures drop out.
    case htmlLocal
    /// Plain text only.
    case text

    var title: String {
        switch self {
        case .fullWeb:   return "Full web view (not recommended)"
        case .htmlMedia: return "Allow HTML: pictures, fonts, CSS"
        case .htmlLocal: return "Allow HTML, no network"
        case .text:      return "Text mode"
        }
    }

    static func parse(_ raw: String) -> ReadingViewMode {
        ReadingViewMode(rawValue: raw) ?? .htmlLocal
    }
}

enum ReadingPane {

    /// Full HTML document for one message: header block + body in the
    /// selected view mode.
    static func html(for m: MailMessage, mode: ReadingViewMode = .htmlLocal) -> String {
        let policy = mode == .htmlLocal || mode == .text
            ? "default-src 'none'; img-src data: cid:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'"
            : "default-src 'none'; img-src data: cid: https: http:; font-src data: https: http:; style-src 'unsafe-inline' https: http:; base-uri 'none'; form-action 'none'"
        let header = headerHTML(m)
        let body: String
        switch mode {
        case .text:
            body = "<pre>\(escape(m.bodyText.isEmpty ? "(no body)" : m.bodyText))</pre>"
        case .htmlLocal:
            body = bodyHTML(m, network: false)
        default:
            body = bodyHTML(m, network: true)
        }
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="\(policy)"><style>
        body{font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,sans-serif;
             font-size:14px;line-height:1.58;padding:18px 20px;margin:0;
             word-wrap:break-word;overflow-wrap:break-word}
        .hdr{border-bottom:1px solid rgba(128,128,128,.24);padding-bottom:16px;margin-bottom:20px}
        .subj{font-size:19px;line-height:1.25;font-weight:650;letter-spacing:-.3px}
        .meta{font-size:12px;margin-top:12px;line-height:1.6}.meta span{opacity:.65}.meta strong{font-size:13px;font-weight:550}
        img{max-width:100%;height:auto}
        a{color:#3b82f6}
        blockquote{margin:0 0 0 10px;padding-left:10px;
                   border-left:2px solid rgba(128,128,128,.4);opacity:.85}
        pre{white-space:pre-wrap;font-family:ui-monospace,Menlo,monospace;font-size:12px;
            margin:0;font:inherit}
        table{border-collapse:collapse}
        </style></head><body>\(header)\(body)</body></html>
        """
    }

    /// Subject / From / To / Date block above the body.
    private static func headerHTML(_ m: MailMessage) -> String {
        let from = m.senderName.isEmpty ? m.sender : "\(m.senderName) <\(m.sender)>"
        var lines = "<strong>\(escape(from))</strong>"
        if !m.to.isEmpty { lines += "<br><span>To: \(escape(m.to))</span>" }
        lines += "<br><span>\(escape(m.date.isEmpty ? "—" : prettyDate(m.date)))</span>"
        return """
        <div class="hdr">
          <div class="subj">\(escape(m.subject.isEmpty ? "(no subject)" : m.subject))</div>
          <div class="meta">\(lines)</div>
        </div>
        """
    }

    /// Sanitized body for one mode: `network` false drops remote pictures
    /// (and anything else that would need a request).
    private static func bodyHTML(_ m: MailMessage, network: Bool) -> String {
        guard !m.bodyHTML.isEmpty else {
            return "<pre>\(escape(m.bodyText.isEmpty ? "(no body)" : m.bodyText))</pre>"
        }
        return sanitize(m.bodyHTML, mode: network ? .htmlMedia : .htmlLocal)
    }

    /// Dovecot echoes the Date header verbatim and some messages carry
    /// unpadded times ("Sat, 28 Dec 2026 3:56:5 +0500"). Re-render through a
    /// real formatter when the string parses; keep it raw otherwise.
    /// (v0.19.0, "good email client" polish.)
    static func prettyDate(_ raw: String) -> String {
        let inputs = ["EEE, d MMM yyyy H:m:s Z", "EEE, d MMM yyyy HH:mm:ss Z",
                      "EEE, d MMMM yyyy H:m:s Z", "d MMM yyyy H:m:s Z",
                      "EEE, d MMM y H:m:s Z"]
        for f in inputs {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = f
            guard let d = df.date(from: raw) else { continue }
            let out = DateFormatter()
            out.locale = Locale(identifier: "en_US_POSIX")
            out.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
            return out.string(from: d)
        }
        return raw
    }

    /// Strips dangerous/annoying markup; caps the document size. The pane is
    /// a document viewer, not a browser: scripts never run, forms never
    /// submit, and only the tags below survive.
    static func sanitize(_ html: String, mode: ReadingViewMode = .htmlLocal) -> String {
        var s = html
        // Removed in every mode: embeds that execute or reach outside the
        // document, handler attributes, script URLs.
        var patterns: [String] = [
            #"(?is)<!DOCTYPE[^>]*>"#,
            #"(?is)<html[^>]*>"#,
            #"(?is)</html\s*>"#,
            #"(?is)<body[^>]*>"#,
            #"(?is)</body\s*>"#,
            #"(?is)<head[^>]*>.*?</head>"#,
            #"(?is)<noscript[^>]*>.*?</noscript>"#,
            #"(?i)<link[^>]*>"#,
            #"(?i)<meta[^>]*>"#,
            #"(?is)<object[^>]*>.*?</object>"#,
            #"(?is)<embed[^>]*>.*?</embed>"#,
            #"(?is)<applet[^>]*>.*?</applet>"#,
            #"(?i)<base[^>]*>"#,
            #"(?i)<form[^>]*>"#,
            #"(?i)<input[^>]*>"#,
            #"(?i)<button[^>]*>"#,
            #"(?i)<select[^>]*>"#,
            #"(?i)<textarea[^>]*>"#,
            #"(?i)\son\w+\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#,   // on* handlers
            // Script URLs in both quote styles (and bare):
            #"(?i)\shref\s*=\s*"javascript:[^"]*""#,
            #"(?i)\shref\s*=\s*'javascript:[^']*'"#,
            #"(?i)\shref\s*=\s*javascript:[^\s>]*"#,
            #"(?i)\ssrc\s*=\s*"javascript:[^"]*""#,
            #"(?i)\ssrc\s*=\s*'javascript:[^']*'"#,
        ]
        switch mode {
        case .fullWeb:
            patterns += [#"(?is)<script[^>]*>.*?</script>"#]
        case .htmlMedia:
            // Pictures, fonts and CSS survive; scripts and frames do not.
            patterns += [
                #"(?is)<script[^>]*>.*?</script>"#,
                #"(?is)<iframe[^>]*>.*?</iframe>"#,
            ]
        case .htmlLocal:
            // No network: remote pictures and backgrounds drop out, local
            // CSS stays.
            patterns += [
                #"(?is)<script[^>]*>.*?</script>"#,
                #"(?is)<iframe[^>]*>.*?</iframe>"#,
                #"(?i)<img[^>]*>"#,
                #"(?i)\sbackground\s*=\s*"[^"]*""#,
                #"(?i)\sbackground\s*=\s*'[^']*'"#,
                #"(?i)url\(\s*'?https?://[^)]*\)"#,
            ]
        case .text:
            break
        }
        for pattern in patterns {
            s = removing(s, pattern)
        }
        if s.utf16.count > 400_000 { s = String(s.prefix(200_000)) + "\n<p><em>…truncated</em></p>" }
        return s
    }

    static func removing(_ s: String, _ pattern: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        return re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s),
                                           withTemplate: "")
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
    }
}