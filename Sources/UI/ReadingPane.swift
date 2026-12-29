// ReadingPane.swift — sanitized-HTML rendering for the reading pane
// (SPEC §10.6: sanitized HTML; attachments open in registered apps).
// v0.20.0: four view modes (full web / HTML with pictures-fonts-CSS only /
// HTML without network / text), a To: header line, and a wider set of
// stripped elements so the pane cannot run scripts or reach out further.

import WebKit

/// How the reading pane renders one message (v0.20.0, toolbar popup).
enum ReadingViewMode: String, CaseIterable {
    /// Also allow audio and video. Scripts and frames remain disabled.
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

    var allowsRemote: Bool { self == .htmlMedia || self == .fullWeb }

    var explanation: String {
        switch self {
        case .fullWeb: return "Loads remote images, styles, fonts, audio and video. Senders may detect opens. Scripts and frames stay off."
        case .htmlMedia: return "Loads remote images, fonts and styles. Senders may detect opens."
        case .htmlLocal: return "Displays HTML and embedded data images. Blocks remote content. Clicked links open externally."
        case .text: return "Plain text only. Extracts text from HTML when needed."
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
        let remote = mode.allowsRemote ? " https: http:" : ""
        var policy = "default-src 'none'; base-uri 'none'; form-action 'none'; style-src 'unsafe-inline'\(remote)"
        if mode != .text { policy += "; img-src data: cid:\(remote); font-src data:\(remote)" }
        if mode == .fullWeb { policy += "; media-src data: https: http:" }

        let header = headerHTML(m)
        let body: String
        if mode == .text || m.bodyHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var text = m.bodyText
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                text = plainText(m.bodyHTML)
            }
            body = "<pre>\(escape(text.isEmpty ? "(no body)" : text))</pre>"
        } else {
            body = sanitize(m.bodyHTML, mode: mode)
        }
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="\(policy)"><meta http-equiv="x-dns-prefetch-control" content="off"><style>
        body{font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',Helvetica,sans-serif;
             font-size:14px;line-height:1.58;
             word-wrap:break-word;overflow-wrap:break-word}
        .hdr{border-bottom:1px solid rgba(128,128,128,.24)}
        .subj{font-size:19px;line-height:1.25;font-weight:650;letter-spacing:-.3px}
        .meta{font-size:12px;margin-top:12px;line-height:1.6}.meta span{opacity:.65}.meta strong{font-size:13px;font-weight:550}
        img{max-width:100%;height:auto}
        a{color:#3b82f6}
        blockquote{margin:0 0 0 10px;padding-left:10px;
                   border-left:2px solid rgba(128,128,128,.4);opacity:.85}
        pre{white-space:pre-wrap;font-family:ui-monospace,Menlo,monospace;font-size:12px;
            margin:0;font:inherit}
        table{border-collapse:collapse}
        </style></head><body style="margin:0!important;padding:18px 22px!important;box-sizing:border-box!important">\(header)\(body)</body></html>
        """
    }

    /// Subject / From / To / Date block above the body.
    private static func headerHTML(_ m: MailMessage) -> String {
        let from = m.senderName.isEmpty ? m.sender : "\(m.senderName) <\(m.sender)>"
        var lines = "<strong>\(escape(from))</strong>"
        if !m.to.isEmpty { lines += "<br><span>To: \(escape(m.to))</span>" }
        lines += "<br><span>\(escape(m.date.isEmpty ? "—" : prettyDate(m.date)))</span>"
        return """
        <div class="hdr" style="margin:0 0 20px!important;padding:0 0 16px!important">
          <div class="subj">\(escape(m.subject.isEmpty ? "(no subject)" : m.subject))</div>
          <div class="meta">\(lines)</div>
        </div>
        """
    }

    // Parse locally without a web view or external entity resolution.
    private static func plainText(_ html: String) -> String {
        guard !html.isEmpty else { return "" }
        let source = removing(sanitize(html, mode: .htmlLocal), #"(?is)<style\b[^>]*>.*?</style\s*>"#)
        let document = try? XMLDocument(xmlString: "<html><body>\(source)</body></html>",
                                        options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        return (document?.rootElement()?.stringValue ?? removing(source, "<[^>]*>"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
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

    /// Best-effort cleanup for display. WebKit settings, CSP and the request
    /// blocker enforce restrictions independently of markup cleanup.
    static func sanitize(_ html: String, mode: ReadingViewMode = .htmlLocal) -> String {
        let truncated = html.utf16.count > 400_000
        var s = truncated ? String(html.prefix(200_000)) : html
        // Removed in every mode: embeds that execute or reach outside the
        // document, handler attributes, script URLs.
        var patterns: [String] = [
            #"(?is)<!DOCTYPE[^>]*>"#,
            #"(?is)<html[^>]*>"#,
            #"(?is)</html\s*>"#,
            #"(?is)<body[^>]*>"#,
            #"(?is)</body\s*>"#,
            #"(?is)</?head\b[^>]*>"#,
            #"(?is)<title\b[^>]*>.*?</title\s*>"#,
            #"(?is)<script\b[^>]*>.*?</script\s*>"#,
            #"(?is)<iframe\b[^>]*>.*?</iframe\s*>"#,
            #"(?is)</?(?:iframe|script|frame|frameset|embed)\b[^>]*>"#,
            #"(?i)\s(?:ping|attributionsrc)\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#,
            #"(?is)<noscript[^>]*>.*?</noscript>"#,
            #"(?i)<link\b(?![^>]*\srel\s*=\s*(?:"stylesheet"|'stylesheet'|stylesheet\b))[^>]*>"#,
            #"(?i)<meta[^>]*>"#,
            #"(?is)<object[^>]*>.*?</object>"#,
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
        if mode != .fullWeb {
            patterns += [#"(?is)<(audio|video)\b[^>]*>.*?</\1\s*>"#,
                         #"(?i)</?(?:audio|video|track)\b[^>]*>"#]
        }
        if !mode.allowsRemote {
            // Keep data images. CSP and the WebKit rule enforce the network
            // boundary even for malformed markup, CSS and encoded URLs.
            patterns += [
                #"(?i)<(?:link|source)\b[^>]*>"#,
                #"(?i)\s(?:srcset|background)\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#,
                #"(?i)<img\b(?![^>]*\ssrc\s*=\s*["']?data:image/)[^>]*>"#,
            ]
        }
        for pattern in patterns {
            s = removing(s, pattern)
        }
        if truncated { s += "\n<p><em>…truncated</em></p>" }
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
@MainActor
final class ReadingNetworkPolicy {
    private var blocker: WKContentRuleList?

    static func configuration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = .all
        return config
    }

    func apply(_ mode: ReadingViewMode, to view: WKWebView) async throws {
        if !mode.allowsRemote && blocker == nil {
            let rules = #"[{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}}]"#
            blocker = try await WKContentRuleListStore.default().compileContentRuleList(
                forIdentifier: "ReadingPaneOffline", encodedContentRuleList: rules)
        }
        try Task.checkCancellation()
        let controller = view.configuration.userContentController
        if let blocker {
            controller.remove(blocker)
            if !mode.allowsRemote { controller.add(blocker) }
        } else if !mode.allowsRemote {
            throw URLError(.cannotLoadFromNetwork)
        }
    }
}
