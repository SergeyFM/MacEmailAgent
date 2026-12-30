import AppKit

/// Capture only the test window. Never load a live account.
@main struct GuideScreens {
    @MainActor static func main() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .aqua)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ctx = try AppContext.make(directory: dir)
        try ctx.settings.update {
            $0.accounts = [AccountSettings(id: "Studio", mailboxColor: "#6689AA", host: "imap.example.org", username: "team@example.org")]
            $0.accounts.append(AccountSettings(id: "Home", mailboxColor: "#739780", host: "imap.example.org", username: "home@example.org"))
            $0.uiLayout.unifiedMailboxes = false
            $0.uiLayout.columnWidth1 = 212
            $0.uiLayout.columnWidth2 = 725
            $0.readingViewMode = "htmlLocal"
            $0.llm.autoRun = false
            $0.llm.profiles[0].preferLoadedModel = false
            $0.llm.profiles[0].reasoningByModel = [LLMProfile.splash4: "low", LLMProfile.splash38: "medium"]
        }
        let rows = [("Mina Park","Launch checklist"),("Design team","Updated colour palette"),("Jules West","Studio keys"),("City Library","Book pickup reminder"),("Mika Chen","Revised print estimate"),("Alex Morgan","Thursday workshop"),("Studio Notes","September digest"),("Casey Lee","Proofs ready for review"),("North Books","Order confirmed"),("Facilities","New bike storage"),("Drew Gray","Agenda for Monday"),("Team Atlas","Research notes")]
        for folder in ["INBOX","Archive","Drafts","Junk","Sent","Trash"] {
            try ctx.store.upsertMailbox(accountID: "Studio", name: folder, attributes: "", uidvalidity: 1, lastUID: rows.count)
        }
        let today = Calendar.current.startOfDay(for: Date())
        func date(_ minutes: Int) -> String {
            ISO8601DateFormatter().string(from: today.addingTimeInterval(Double(minutes * 60)))
        }
        for (i,pair) in rows.enumerated() {
            var m = MailMessage(accountID: "Studio", uid: rows.count-i, mailbox: "INBOX", subject: pair.1, sender: "team\(i)@example.org", senderName: pair.0, to: "Studio <studio@example.org>", date: date(610 - i * 19), bodyText: "Hello Studio,\n\nThe new catalogue is ready for print. Can you review the final proofs by Thursday at noon?\n\nPlease check\n\n• Cover and spine colours\n• Page numbers in the index\n• Delivery address for the first batch\n\nI’ll send the approved files to the printer on Friday.\n\nThank you,\nMina")
            m.flags = [0,4,7].contains(i) ? ["\\Flagged"] : []
            m.agentDone = i != 1 && i != 2
            try ctx.store.upsertMessage(m)
        }
        try ctx.store.upsertMailbox(accountID: "Home", name: "INBOX", attributes: "", uidvalidity: 1, lastUID: 1)
        try ctx.store.upsertMessage(MailMessage(accountID: "Home", uid: 1, mailbox: "INBOX", subject: "Piano lesson", sender: "music@example.org", senderName: "Rose Hill", to: "home@example.org", date: date(580), bodyText: "Our lesson starts at 5 on Friday."))
        try ctx.store.upsertMessage(MailMessage(accountID: "Studio", uid: 13, mailbox: "Junk", subject: "Weekend sale", sender: "shop@example.org", date: date(300), agentDone: true))
        for (index, kind) in ["lesson", "lesson", "attention"].enumerated() {
            try ctx.store.addNote(NoteRow(accountID: "Studio", uid: index + 1, mailbox: "INBOX", kind: kind, text: ["spam: Discount campaign", "legitimate: Order receipt", "Needs attention: Deadline"][index]))
        }
        try ctx.store.addChatMessage(role: "user", content: "What are my new emails about?")
        try ctx.store.addChatMessage(role: "assistant", content: "#10 Mina needs your approval on the catalogue proofs by Thursday at noon.\n#11 The design team shared a revised palette.\n#12 Jules has an update on the studio keys.")
        let window = NSWindow(contentRect: NSRect(x:0,y:0,width:1340,height:760), styleMask: [.titled,.resizable,.closable,.miniaturizable], backing:.buffered,defer:false)
        let main = MainViewController(ctx: ctx)
        window.title = "MacEmailAgent"
        window.contentViewController = main
        window.setContentSize(NSSize(width:1340,height:760))
        window.center()
        app.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        func shot(_ name: String) async throws {
            try await Task.sleep(nanoseconds: 950_000_000)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath:"/usr/sbin/screencapture")
            proc.arguments = ["-x","-o","-l\(window.windowNumber)","img/guide/\(name).png"]
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
        try await Task.sleep(nanoseconds: 600_000_000)
        main.toggleChatPanelFromMenu()
        try await shot("mail")
        let mode = tree(main.view).compactMap { $0 as? NSSegmentedControl }.first!
        mode.selectedSegment = 1
        mode.sendAction(mode.action, to: mode.target)
        main.revealMessage("10")
        try await shot("unified")
        let settings = SettingsPaneController(ctx:ctx)
        window.toolbar = nil
        window.title = "Settings"
        window.contentViewController = settings
        window.setContentSize(NSSize(width:990,height:940))
        func tree(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(tree) }
        tree(settings.view).compactMap { $0 as? NSTableView }.first?.selectRowIndexes([1],byExtendingSelection:false)
        try await shot("models")
        for i in 1...8 {
            if i == 7 { _ = try ctx.learning.compact() }
            let item = MailMessage(accountID: "Studio", uid: 100+i, mailbox: "INBOX", subject: "Studio issue \(i) newsletter", sender: "news@example.org")
            try ctx.learning.addExample(kind: "spam", from: item, source: "user-move")
        }
        _ = try ctx.learning.compact()
        tree(settings.view).compactMap { $0 as? NSTableView }.first?.selectRowIndexes([3],byExtendingSelection:false)
        try await shot("agents")
        window.setContentSize(NSSize(width:990,height:680))
        tree(settings.view).compactMap { $0 as? NSTableView }.first?.selectRowIndexes([4],byExtendingSelection:false)
        try await shot("reports")
        tree(settings.view).compactMap { $0 as? NSTableView }.first?.selectRowIndexes([7],byExtendingSelection:false)
        // Show the standard paths without touching the live profile.
        for button in tree(settings.view).compactMap({ $0 as? FinderButton }) {
            button.title = button.title.replacingOccurrences(of: dir.path, with: "~/Library/Application Support/MacEmailAgent")
        }
        try await shot("activity")
        window.orderOut(nil)
    }
}
