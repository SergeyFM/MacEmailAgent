import AppKit

/// Exercise the actual AppKit controls without touching the live settings file.
@main
struct SettingsFlows {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        if CommandLine.arguments.contains("--sync-animation") {
            try await checkSyncAnimation(in: dir)
            return
        }
        let ctx = try AppContext.make(directory: dir)
        let pane = SettingsPaneController(ctx: ctx)
        let view = pane.view
        view.frame = NSRect(x: 0, y: 0, width: 1024, height: 700)
        func tree(_ node: NSView) -> [NSView] { [node] + node.subviews.flatMap(tree) }
        func controls<T>(_ type: T.Type) -> [T] { tree(view).compactMap { $0 as? T } }
        func button(_ name: String) -> NSButton {
            controls(NSButton.self).first(where: { $0.title == name })!
        }
        func open(_ index: Int) {
            controls(NSTableView.self).first!.selectRowIndexes([index], byExtendingSelection: false)
            view.layoutSubtreeIfNeeded()
        }
        func check(_ condition: Bool, _ title: String) {
            print(condition ? "PASS" : "FAIL", title)
            if !condition { exit(1) }
        }
        check(!button("Save").isEnabled, "clean settings")
        button("Add mailbox").performClick(nil)
        check(button("Save").isEnabled && controls(NSSecureTextField.self).count == 1, "new mailbox uses password and hides OAuth")
        var mock = ctx.settings.settings
        mock.accounts = [AccountSettings(id: "test", host: "127.0.0.1", port: 29930, useTLS: false, username: "test", password: "test")]
        mock.notifications.telegramBaseURL = "http://127.0.0.1:29932"
        try ctx.settings.replace(mock)
        pane.reloadDraft()
        button("Test connection and find folders").performClick(nil)
        for _ in 0..<50 {
            if controls(NSPopUpButton.self).contains(where: { $0.itemTitles.contains("Junk") }) { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        check(controls(NSPopUpButton.self).contains { $0.itemTitles.contains("Junk") }, "IMAP probe populates folders")
        open(5)
        let token = controls(NSSecureTextField.self).first!
        token.stringValue = "mocktoken"
        pane.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: token))
        button("Verify bot and find chats").performClick(nil)
        for _ in 0..<50 {
            if controls(NSPopUpButton.self).contains(where: { $0.itemTitles.contains("Sample group  ·  -12345") }) { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let chat = controls(NSPopUpButton.self).first { $0.itemTitles.contains("Sample group  ·  -12345") }
        check(chat != nil, "Telegram chat picker")
        if let chat {
            chat.selectItem(at: 1)
            chat.sendAction(chat.action, to: chat.target)
            button("Save").performClick(nil)
            check(ctx.settings.settings.notifications.telegramChatID == "-12345", "Telegram selection persists")
        }
        open(1)
        button("Add model").performClick(nil)
        let qwen = ctx.settings.settings.llm.activeModel
        for _ in 0..<100 {
            if controls(NSPopUpButton.self).contains(where: { $0.itemTitles.contains(qwen) }) { break }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        let list = controls(NSPopUpButton.self).first { $0.itemTitles.contains(qwen) }
        check(list != nil, "local model picker contains Qwen4 Splash")
        guard let list else { return }
        list.selectItem(withTitle: qwen)
        list.sendAction(list.action, to: list.target)
        button("Save").performClick(nil)
        let saved = try SettingsStore.load(from: dir.appendingPathComponent("settings.json"))
        check(saved.llm.activeProfile.model == qwen && saved.llm.activeProfile.name == qwen, "model selection persisted")
        open(3)
        let editor = controls(NSTextView.self).first!
        editor.string = "Prefer explicit requests."
        pane.textDidChange(Notification(name: NSText.didChangeNotification, object: editor))
        open(2)
        button("Save").performClick(nil)
        check(ctx.settings.settings.prompts.spamPrompt == editor.string, "prompt survives changing sections")
        for idx in 0..<8 { open(idx) }
        check(!button("Save").isEnabled, "browsing settings creates no unsaved changes")
        // Exercise the real table and menu targets in-process. No global
        // clicks, System Events, or launch of another application instance.
        for folder in ["INBOX", "Junk", "Trash Archive"] {
            try ctx.store.upsertMailbox(accountID: "test", name: folder, attributes: "", uidvalidity: 1, lastUID: 3)
        }
        for uid in 1...3 {
            var mail = MailMessage(accountID: "test", uid: uid, mailbox: "INBOX", subject: "Example \(uid)", bodyText: "Sample")
            mail.agentDone = uid == 3
            if uid == 2 { mail.flags = ["\\Flagged"] }
            try ctx.store.upsertMessage(mail)
        }
        check(ctx.sync.trashMailbox(accountID: "test") == nil, "Trash Archive never matches Trash")
        try ctx.store.upsertMailbox(accountID: "test", name: "Corbeille", attributes: "\\Trash", uidvalidity: 1, lastUID: 1)
        check(ctx.sync.trashMailbox(accountID: "test") == "Corbeille", "server-designated localized trash")
        try ctx.settings.update { $0.accounts.append(AccountSettings(id: "other", host: "127.0.0.1", port: 29930, useTLS: false)) }
        try ctx.store.upsertMailbox(accountID: "other", name: "Junk", attributes: "", uidvalidity: 1, lastUID: 0)
        try ctx.settings.update {
            $0.uiLayout.tables["messages"] = TableLayoutSettings(order: ["id","agent","flag","date","from","subject"])
        }
        let main = MainViewController(ctx: ctx)
        let root = main.view
        root.frame = NSRect(x: 0, y: 0, width: 1200, height: 720)
        main.viewDidAppear()
        check(main.folderContextMenu(row: 0) == nil && main.folderContextMenu(row: -1) == nil, "no account or blank space deletion")
        let clearItem = main.folderContextMenu(row: 1)?.items.first
        check(clearItem?.title == "Delete All Messages…" && clearItem?.isEnabled == true && clearItem?.keyEquivalent == "", "manual folder action without shortcut")
        defer { main.viewDidDisappear() }
        let bar = NSToolbar(identifier: "Test")
        let searchItem = main.toolbar(bar, itemForItemIdentifier: .init("search"), willBeInsertedIntoToolbar: true)!
        let field = searchItem.view as! NSSearchField
        let listView = tree(root).compactMap { $0 as? NSTableView }.first { $0.tableColumns.count >= 5 }!
        let ids = listView.tableColumns.map { $0.identifier.rawValue }
        check(ids.suffix(3) == ["from","to","subject"], "To follows From in existing layouts")
        let sample = MailMessage(accountID: "test", uid: 1, sender: "m@example.org", senderName: "Mina", to: "\"Lee, Pat\" <pat@example.org>, Ира <ira@example.org>, team@example.org")
        let checks = listView.headerView!.subviews.compactMap { $0 as? NSButton }
        let from = checks.first { $0.toolTip?.contains("sender") == true }!
        let to = checks.first { $0.toolTip?.contains("recipient") == true }!
        check(main.messageText(sample, column: "from") == "Mina" && main.messageText(sample, column: "to") == "Lee, Pat, Ира, team@example.org", "sender and recipient names")
        from.performClick(nil)
        check(main.messageText(sample, column: "from") == "m@example.org" && main.messageText(sample, column: "to").hasPrefix("Lee"), "sender address only")
        to.performClick(nil)
        from.performClick(nil)
        check(main.messageText(sample, column: "from") == "Mina" && main.messageText(sample, column: "to") == "pat@example.org, ira@example.org, team@example.org", "independent recipient addresses only")
        let restored = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(ctx.settings.settings))
        check(!restored.fromEmailFirst && restored.toEmailOnly, "address preferences persist independently")
        func choose(_ label: String) {
            let item = field.searchMenuTemplate!.item(withTitle: label)!
            _ = NSApp.sendAction(item.action!, to: item.target, from: item)
        }
        check(listView.numberOfRows == 3 && listView.selectedRow == 0, "initial message list and selection")
        listView.selectRowIndexes([0, 1], byExtendingSelection: false)
        // No app window, so the real mouseDown handler runs its selection
        // logic without a tracking loop or a system-wide input event.
        listView.frame = NSRect(x: 0, y: 0, width: 680, height: 400)
        let pressPoint = listView.convert(NSPoint(x: 250, y: listView.rect(ofRow: 0).midY), to: nil)
        guard let press = NSEvent.mouseEvent(with: .leftMouseDown, location: pressPoint,
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1) else { exit(1) }
        precondition(listView.window == nil)
        check(listView.row(at: listView.convert(press.locationInWindow, from: nil)) == 0 && listView.selectedRowIndexes.count == 2, "simulated press hits first row of the range")
        listView.mouseDown(with: press)
        let payload = main.dragItems(forRow: 0).first!.string(forType: MainViewController.meaMessage)!
        check(MainViewController.dragLines(payload).count == 2, "press on selected row preserves both messages for dragging")
        listView.selectRowIndexes([0], byExtendingSelection: false)
        let drag = main.dragItems(forRow: 0).first!.string(forType: MainViewController.meaMessage)!
        let identity = drag.split(separator: "|", maxSplits: 3)
        check(identity.count == 4 && (Int(identity[2]) ?? 0) >= 16, "drag retains stable message ID")
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.setString(payload, forType: MainViewController.meaMessage)
        check(main.dndValidate(pb, row: 3) == .move && main.dndValidate(pb, row: 4) == .move, "multi-message drop to Junk or ordinary folder")
        check(main.folderContextMenu(row: 6) != nil && main.dndValidate(pb, row: 6).isEmpty && !main.dndAccept(pb, row: 6), "second account folder blocked")
        check(main.dndValidate(pb, row: 2).isEmpty && main.dndValidate(pb, row: 0).isEmpty, "same-folder and account header blocked")
        pb.clearContents()
        pb.setString(drag + "\nother|1|17|INBOX", forType: MainViewController.meaMessage)
        check(main.dndValidate(pb, row: 3).isEmpty && !main.dndAccept(pb, row: 3), "mixed-account drag blocked")
        pb.clearContents()
        pb.setString("test|1|0|INBOX", forType: MainViewController.meaMessage)
        check(!main.dndAccept(pb, row: 3), "stale drag rejected")
        let learning = tree(root).compactMap { $0 as? NSButton }.first { $0.title.hasPrefix("Learning") }!
        try ctx.store.setAgentDone(accountID: "test", uid: 3, done: false, by: "learn", mailbox: "INBOX")
        ctx.loop.onSyncState?(false)
        check(learning.title.contains("1 pending"), "learning in progress visible")
        for uid in 1...6 {
            try ctx.store.addNote(NoteRow(accountID: "test", uid: uid, mailbox: "Junk", kind: "lesson", text: "Sample lesson"))
        }
        try ctx.store.setAgentDone(accountID: "test", uid: 3, done: true, by: "agent", mailbox: "INBOX")
        ctx.loop.onSyncState?(false)
        check(learning.title.contains("6 saved") && learning.isEnabled, "six saved lessons visible")
        choose("Pending")
        check(listView.numberOfRows == 2, "Pending filter")
        choose("Starred")
        check(listView.numberOfRows == 1, "combine filters")
        let actions = main.tableView(listView, menuFor: nil)!
        check(actions.item(withTag: 11)?.isEnabled == true, "single-message decision history")
        actions.performActionForItem(at: actions.indexOfItem(withTag: 9))
        check(listView.numberOfRows == 0 && listView.selectedRow == -1, "marking done refreshes filtered rows and clears selection")
        choose("Done")
        check(listView.numberOfRows == 1 && field.stringValue == "is:starred is:done", "Done replaces Pending")
        try ctx.store.setFlags(accountID: "test", uid: 2, flags: [], mailbox: "INBOX")
        ctx.loop.onSyncState?(false)
        check(listView.numberOfRows == 0, "server flag changes refresh search even when folder count stays constant")
        choose("Clear search")
        check(listView.numberOfRows == 3, "clear filter returns to folder")
    }

    @MainActor private static func checkSyncAnimation(in dir: URL) async throws {
        let ctx = try AppContext.make(directory: dir)
        try ctx.settings.update {
            $0.accounts = [AccountSettings(id: "test", host: "127.0.0.1", port: 29930, useTLS: false, username: "test", password: "test")]
            $0.notifications.telegramBaseURL = "http://127.0.0.1:29932"
            $0.notifications.telegramBotToken = "123:fixture"
            $0.notifications.telegramChatID = "1"
            $0.notifications.telegramCommandsSince = 1
            $0.llm.autoRun = false
        }
        let controller = MainViewController(ctx: ctx)
        controller.view.frame = NSRect(x: 0, y: 0, width: 1200, height: 720)
        controller.viewDidAppear()
        defer { controller.viewDidDisappear() }
        let bar = NSToolbar(identifier: "SyncTest")
        let sync = controller.toolbar(bar, itemForItemIdentifier: .init("receiveNow"), willBeInsertedIntoToolbar: true)!
        let label = controller.toolbar(bar, itemForItemIdentifier: .init("count"), willBeInsertedIntoToolbar: true)!.view as! NSTextField
        for source in ["toolbar", "Agent chat", "Telegram"] {
            let job = Task { @MainActor in
                switch source {
                case "toolbar": controller.harnessReceiveNow()
                case "Agent chat": _ = await ctx.chat.submit("/check", in: ctx)
                default: try await ctx.telegram.poll(ctx.settings.settings.notifications, in: ctx)
                }
            }
            for _ in 0..<100 where label.stringValue != "syncing…" {
                try await Task.sleep(for: .milliseconds(20))
            }
            precondition(label.stringValue == "syncing…", "Missing sync label for " + source)
            let first = sync.image
            try await Task.sleep(for: .milliseconds(250))
            precondition(first !== sync.image && label.stringValue == "syncing…", "No visible rotation for " + source)
            try await job.value
            for _ in 0..<120 where label.stringValue == "syncing…" {
                try await Task.sleep(for: .milliseconds(25))
            }
            precondition(label.stringValue.contains("messages"), "Sync count did not return for " + source)
            let rest = sync.image
            try await Task.sleep(for: .milliseconds(100))
            precondition(rest === sync.image, "Spinner still active for " + source)
            print("PASS", source, "shows rotating Sync frames and restores its message count")
        }
    }
}
