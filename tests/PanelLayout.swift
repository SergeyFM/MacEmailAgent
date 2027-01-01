import AppKit

@main struct PanelLayout {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let ctx = try AppContext.make()
        try ctx.settings.update {
            $0.accounts = [AccountSettings(id: "test", host: "localhost", username: "test")]
            $0.llm.autoRun = false
        }
        try ctx.store.upsertMailbox(accountID: "test", name: "INBOX", attributes: "", uidvalidity: 1, lastUID: 1)
        try ctx.store.upsertMessage(MailMessage(accountID: "test", uid: 1, mailbox: "INBOX", subject: "Private hover test", sender: "demo@example.org"))
        let main = MainViewController(ctx: ctx)
        let root = main.view
        let window = NSWindow(contentRect: root.frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = main
        let split = main.mailContent.subviews.compactMap { $0 as? NSSplitView }.first!
        let middle = split.arrangedSubviews[1] as! NSStackView
        func tree(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(tree) }
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        root.layoutSubtreeIfNeeded()
        let table = tree(root).compactMap { $0 as? NSTableView }.first { $0.tableColumns.count >= 5 }!
        let col = table.column(withIdentifier: .init("subject"))
        let mailCell = table.view(atColumn: col, row: 0, makeIfNecessary: true)!
        precondition(mailCell.window === window && mailCell.toolTip == "Private hover test")
        for width in [1100, 1250] {
            main.showSettingsPane()
            window.setContentSize(NSSize(width: width, height: 700))
            root.layoutSubtreeIfNeeded()
            let sections = tree(root).compactMap { $0 as? NSTableView }.first!
            for section in [3, 0, 1, 7, 3] {
                sections.selectRowIndexes([section], byExtendingSelection: false)
                root.layoutSubtreeIfNeeded()
                if section == 7 {
                    let links = tree(root).compactMap { $0 as? FinderButton }
                    for file in [ctx.log.logFileURL, ctx.settings.path] {
                        precondition(links.contains { $0.toolTip == "Show in Finder\n" + file.path })
                    }
                    precondition(tree(root).compactMap { $0 as? NSTextField }.contains { $0.stringValue == ctx.log.displaySize })
                }
                precondition(table.window == nil && mailCell.window == nil && split.window == nil)
                precondition(!tree(root).contains { $0.toolTip == "Private hover test" })
                precondition(tree(root).contains { $0.toolTip == "Save changes" })
            }
            let close = tree(root).compactMap { $0 as? NSButton }.first { $0.title == "Close" }!
            close.performClick(nil)
            root.layoutSubtreeIfNeeded()
            precondition(close.window == nil && table.window === window && main.mailContent.bounds.size == root.bounds.size)
            precondition(table.view(atColumn: col, row: 0, makeIfNecessary: true)?.toolTip == "Private hover test")
        }
        print("PASS mail and Settings tooltip owners isolated on section changes, resize and reopen")
        for i in 1...80 { try ctx.store.addChatMessage(role: "assistant", content: "Demo message \(i)") }
        for _ in 0..<2 {
            main.toggleChatPanelFromMenu()
            root.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            let chat = tree(root).compactMap { $0 as? ChatPanelView }.first!
            let text = tree(chat).compactMap { $0 as? NSTextView }.first { $0.string.contains("Demo message 80") }!
            precondition(text.visibleRect.minY > 0 && text.visibleRect.maxY >= text.bounds.maxY - 25)
            text.scrollToBeginningOfDocument(nil)
            text.enclosingScrollView?.layoutSubtreeIfNeeded()
            chat.refresh()
            precondition(text.visibleRect.minY < 10)
            main.toggleChatPanelFromMenu()
        }
        print("PASS chat follows newest on open and preserves manual scroll")
        for size in [NSSize(width: 1250, height: 780), NSSize(width: 1080, height: 540)] {
            window.setContentSize(size)
            root.layoutSubtreeIfNeeded()
            let heights = split.arrangedSubviews.map { $0.frame.height }
            for (chat, log) in [(true,false),(true,true),(false,true),(false,false)] {
                if chat != log { main.toggleChatPanelFromMenu() }
                else { main.toggleLogPanelFromMenu() }
                root.layoutSubtreeIfNeeded()
                let handles = main.mailContent.subviews.compactMap { $0 as? SeamView }
                for (i, handle) in handles.enumerated() {
                    let before = handle.frame.midX
                    let delta: CGFloat = chat ? -14 : 14
                    let point = NSPoint(x: before + 4, y: handle.frame.midY)
                    precondition(root.hitTest(point) === handle)
                    let event = NSEvent.mouseEvent(with: .leftMouseDragged, location: root.convert(NSPoint(x: before + delta, y: point.y), to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                    handle.mouseDragged(with: event)
                    handle.mouseUp(with: event)
                    root.layoutSubtreeIfNeeded()
                    fputs("divider \(i) moved \(before) -> \(handle.frame.midX)\n",stderr)
                    precondition(abs(handle.frame.midX - before - delta) <= 2)
                }
                let views = middle.arrangedSubviews
                let panels = views.filter { $0 is LogPanelView || $0 is ChatPanelView }
                precondition(panels.contains { $0 is ChatPanelView } == chat)
                precondition(panels.contains { $0 is LogPanelView } == log)
                precondition(!log || views.last is LogPanelView)
                precondition(heights == split.arrangedSubviews.map { $0.frame.height })
                precondition(views.first!.frame.height >= 119)
                precondition(panels.allSatisfy { abs($0.frame.width - middle.bounds.width) < 1 && $0.frame.height >= 120 })
                print("PASS", size, chat, log, middle.bounds.size)
            }
        }
    }
}
