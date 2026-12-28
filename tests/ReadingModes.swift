import WebKit

// Standalone fixture for compiling just the renderer.
struct MailMessage {
    var subject = "", sender = "", senderName = "", to = "", date = ""
    var bodyText = "", bodyHTML = ""
}

@main
struct ReadingModes {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400),
                             configuration: ReadingNetworkPolicy.configuration())
        let policy = ReadingNetworkPolicy()
        precondition(!view.configuration.defaultWebpagePreferences.allowsContentJavaScript)
        precondition(ReadingViewMode.parse("invalid") == .htmlLocal)
        for mode in [ReadingViewMode.htmlLocal, .htmlMedia, .htmlLocal, .fullWeb, .text] {
            let base = CommandLine.arguments[1] + "/" + mode.rawValue
            var mail = MailMessage()
            mail.bodyHTML = """
            <html><head><link href="\(base)/style" rel="stylesheet">
            <style>@font-face { font-family: Probe; src: url(\(base)/font) } p { font-family: Probe } body { background-image:url("\(base)/background") }</style></head>
            <body><p>Hello &amp; привет</p><img src="\(base)/image" srcset="\(base)/set 1x">
            <img id="inline" src="data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==">
            <video controls preload="none" src="\(base)/video"></video>
            <iframe src="\(base)/frame"></iframe><script>document.title='ran'</script></body></html>
            """
            try await policy.apply(mode, to: view)
            // Exercise the blocker separately, without sanitization or CSP.
            if !mode.allowsRemote {
                view.loadHTMLString("<img src='\(base)/unfiltered'>", baseURL: nil)
                try await Task.sleep(nanoseconds: 300_000_000)
            }
            let doc = ReadingPane.html(for: mail, mode: mode)
            precondition(doc.contains("<video") == (mode == .fullWeb))
            view.loadHTMLString(doc, baseURL: nil)
            try await Task.sleep(nanoseconds: 600_000_000)
            let result = try await view.evaluateJavaScript("""
                document.body.innerText.includes('Hello & привет') && document.title !== 'ran' &&
                (document.getElementById('inline')?.naturalWidth === 1) === \(mode != .text)
                """)
            precondition(result as? Bool == true, mode.rawValue)
            print("Passed rendering", mode.rawValue)
        }
    }
}
