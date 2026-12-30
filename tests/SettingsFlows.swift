import AppKit

/// Exercise the actual AppKit controls without touching the live settings file.
@main
struct SettingsFlows {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        if CommandLine.arguments.contains("--stop-control") {
            NSApp.setActivationPolicy(.regular)
            DispatchQueue.main.async {
                Task { @MainActor in
                    do { try await checkStopControl(in: dir); exit(0) }
                    catch { print(error); exit(1) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now()+10) { exit(2) }
            NSApp.run()
            exit(3)
        }
        if CommandLine.arguments.contains("--sync-animation") {
            try await checkSyncAnimation(in: dir)
            return
        }
        let ctx = try AppContext.make(directory: dir)
        try ctx.settings.update { settings in
            for i in settings.llm.profiles.indices {
                settings.llm.profiles[i].baseURL = "http://127.0.0.1:29931/v1"
            }
        }
        let pane = SettingsPaneController(ctx: ctx)
        let view = pane.view
        view.frame = NSRect(x: 0, y: 0, width: 1024, height: 700)
        func tree(_ node: NSView) -> [NSView] { [node] + node.subviews.flatMap(tree) }
        func controls<T>(_ type: T.Type) -> [T] { tree(view).compactMap { $0 as? T } }
        func button(_ name: String) -> NSButton {
            controls(NSButton.self).first(where: { $0.title == name })!
        }
        func metric(_ id: String) -> String? {
            controls(NSTextField.self).first { $0.identifier?.rawValue == id }?.stringValue
        }
        func open(_ index: Int) {
            controls(NSTableView.self).first!.selectRowIndexes([index], byExtendingSelection: false)
            view.layoutSubtreeIfNeeded()
        }
        func check(_ condition: Bool, _ title: String) {
            print(condition ? "PASS" : "FAIL", title)
            if !condition { exit(1) }
        }
        let referenceDay = Date()
        for (days, label) in [(0, "Today · " + referenceDay.formatted(date: .complete, time: .omitted)), (1, "Yesterday"), (7, "A week ago"), (21, "3 weeks ago")] {
            let day = Calendar.current.date(byAdding: .day, value: -days, to: referenceDay)!
            check(ChatPanelView.group(day, now: referenceDay) == label, "Chat divider " + label)
        }
        do {
            let fixture = try AppContext.make(directory: dir.appendingPathComponent("chat"))
            try fixture.store.addChatMessage(role: "assistant", content: "こんにちは\n\n\nПривет")
            let panel = ChatPanelView(ctx: fixture)
            panel.frame = NSRect(x: 0, y: 0, width: 420, height: 260)
            panel.layoutSubtreeIfNeeded()
            panel.refresh()
            let chat = tree(panel).compactMap { $0 as? NSTextView }.first!
            check(chat.string.contains("こんにちは\nПривет"), "compact multilingual transcript")
            check(chat.string.hasPrefix("  Today · ") && chat.textStorage?.attribute(NSAttributedString.Key("ChatDateBand"), at: 0, effectiveRange: nil) != nil, "full date band")
            if let bitmap = panel.bitmapImageRepForCachingDisplay(in: panel.bounds) {
                panel.cacheDisplay(in: panel.bounds, to: bitmap)
            }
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
        let qwen = ctx.settings.settings.llm.activeModel
        check(button("Local oMLX").state == .on, "active provider is selected")
        let splash = controls(NSPopUpButton.self).first { $0.identifier?.rawValue == LLMProfile.splash38 }!
        check(splash.itemTitles.contains("Medium") && !splash.itemTitles.contains("High"), "Qwen3.8 reasoning levels")
        splash.selectItem(withTitle: "Medium")
        splash.sendAction(splash.action, to: splash.target)
        let q4 = controls(NSPopUpButton.self).first { $0.identifier?.rawValue == qwen }!
        check(q4.itemTitles.contains("Low") && !q4.itemTitles.contains("Medium"), "Qwen4 reasoning levels")
        button("Add provider").performClick(nil)
        check(button("New provider").state == .on, "new provider becomes active")
        button("Find models").performClick(nil)
        for _ in 0..<100 {
            if controls(NSButton.self).contains(where: { $0.title == qwen }) { break }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        check(controls(NSButton.self).contains { $0.title == qwen }, "model list contains Qwen4 Splash")
        button("warm").performClick(nil)
        button("other").performClick(nil)
        let primary = controls(NSButton.self).first { $0.identifier?.rawValue == qwen && $0.title.isEmpty }!
        primary.performClick(nil)
        button(qwen).performClick(nil)
        check(button(qwen).state == .on, "default model stays checked")
        button("Prefer an already loaded model").performClick(nil)
        button("Save").performClick(nil)
        let saved = try SettingsStore.load(from: dir.appendingPathComponent("settings.json"))
        check(saved.llm.activeProfile.preferLoadedModel && Set(saved.llm.activeProfile.allowedModelIDs) == ["other", "warm"], "model checklist and reuse persisted")
        check(saved.llm.activeProfile.model == qwen && saved.llm.activeProfile.name == "New provider", "provider default persisted")
        check(saved.llm.profiles.first?.reasoningByModel[LLMProfile.splash38] == "medium", "reasoning persists per provider and model")
        open(3)
        check(controls(NSTextView.self).count == 3, "three agent editors")
        var inspected = [LearningInspector.Agent]()
        pane.onInspect = { inspected.append($0) }
        for title in ["Inspect Spam agent…", "Inspect Stars agent…", "Inspect Assistant agent…"] {
            button(title).performClick(nil)
        }
        check(inspected == [.spam, .stars, .assistant], "each agent has a dedicated inspector button")
        let hour = controls(NSPopUpButton.self).first { $0.numberOfItems == 24 }!
        check(hour.titleOfSelectedItem == "03:00" && button("Compact learning daily").state == .on, "daily compaction defaults to 03:00")
        hour.selectItem(at: 4)
        hour.sendAction(hour.action, to: hour.target)
        button("Compact learning daily").performClick(nil)
        button("Move detected spam automatically").performClick(nil)
        button("Use learned attention preferences").performClick(nil)
        let assistant = controls(NSTextView.self).last!
        assistant.string = "Summarize in French."
        pane.textDidChange(Notification(name: NSText.didChangeNotification, object: assistant))
        let editor = controls(NSTextView.self).first!
        editor.string = "Prefer explicit requests."
        pane.textDidChange(Notification(name: NSText.didChangeNotification, object: editor))
        check(metric("Spam.Prompt chars") == editor.string.count.formatted(), "prompt size tracks unsaved edits")
        open(2)
        button("Save").performClick(nil)
        check(ctx.settings.settings.prompts.spamPrompt == editor.string, "prompt survives changing sections")
        let agents = ctx.settings.settings.prompts
        check(!agents.compactDaily && agents.compactHour == 4, "manual schedule settings persist")
        check(!agents.moveSpam && agents.applyStars && agents.learnSpam && !agents.learnStars &&
              agents.assistantPrompt == "Summarize in French.", "agent controls persist independently")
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
            mail.senderName = [1: "Zulu", 2: "alice", 3: "Mina"][uid]!
            mail.to = [1: "z@example.org", 2: "a@example.org", 3: "m@example.org"][uid]!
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
        check(tree(root).compactMap { $0 as? NSButton }.contains { $0.accessibilityLabel() == "Empty Trash & Junk…" && $0.image != nil && $0.action != nil }, "manual cleanup button in mailbox sidebar")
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
        let forced = main.toolbar(bar, itemForItemIdentifier: .init("stop"), willBeInsertedIntoToolbar: true)!
        let allowed = main.toolbarAllowedItemIdentifiers(bar)
        check(forced.view is GuardedStopButton && allowed.contains(.init("stop")) &&
              !allowed.contains(.init("finishStop")) && main.responds(to: #selector(main.finishStopAction)),
              "only emergency stop appears in the toolbar, graceful stop remains a menu action")
        let viewport = NSRect(x: 100, y: 300, width: 500, height: 330)
        func offset(_ y: CGFloat) -> CGFloat? {
            MainViewController.followOffset(row: NSRect(x: 0, y: y, width: 900, height: 30), visible: viewport)
        }
        check(offset(300) == nil && offset(600) == nil, "fully visible working rows stay still")
        check(offset(630) == 264 && offset(270) == -264, "follow leaves space in both directions")
        check(offset(601) != nil && offset(299) != nil, "partially clipped working rows return to view")
        let activity = main.tableView(listView, rowViewForRow: 1) as! MessageRowView
        activity.frame = NSRect(x: 0, y: 0, width: 680, height: 27)
        activity.isWorking = true
        activity.layoutSubtreeIfNeeded()
        let wash = activity.layer!.sublayers!.compactMap { $0 as? CAGradientLayer }.first!
        let rim = activity.layer!.sublayers!.compactMap { $0 as? CAGradientLayer }.first { $0.mask != nil }!
        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        check(wash.frame.width == 678 && rim.frame == wash.frame && (rim.animation(forKey: "flow") != nil) == animated,
              "working row spans columns and respects Reduce Motion")
        activity.isSelected = true
        check(!rim.isHidden && rim.zPosition > 0 && rim.colors?.count == 5 &&
              (rim.mask as? CAShapeLayer)?.path != nil && (rim.animation(forKey: "flow") != nil) == animated &&
              listView.selectedRow == 0, "active outline remains visible during selection")
        activity.prepareForReuse()
        check(!activity.isWorking && wash.superlayer == nil && rim.superlayer == nil &&
              rim.animation(forKey: "flow") == nil, "reused rows clear activity")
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
        check(learning.title.contains("6 spam filter lessons") && learning.title.contains("0 star lessons") &&
              learning.toolTip?.contains("6 saved lessons") == true && learning.isEnabled, "learning split by agent")
        try ctx.store.addNote(NoteRow(accountID: "test", uid: 3, mailbox: "INBOX", kind: "attention", text: "Stars only"))
        ctx.loop.onSyncState?(false)
        check(learning.title.contains("1 star lesson") && learning.toolTip?.contains("7 saved lessons") == true,
              "star preferences count separately")
        ctx.loop.onLessonSaved?("test", "C9A", false)
        check(learning.title.contains("#C9A as legitimate"), "completed Inbox correction stays visible")
        choose("Pending")
        check(listView.numberOfRows == 2, "Pending filter")
        choose("Starred")
        check(listView.numberOfRows == 1, "combine filters")
        let actions = main.tableView(listView, menuFor: nil)!
        let stars = ["Set star", "Set star (learn)", "Remove star", "Remove star (learn)"].compactMap { actions.item(withTitle: $0) }
        check(Set(stars.map { $0.tag }).count == 4 && !stars[0].isEnabled && stars[1].isEnabled &&
              stars[2].isEnabled && stars[3].isEnabled, "separate plain and learning Attention star actions")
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
        let folders = tree(root).compactMap { $0 as? NSTableView }.first {
            $0.tableColumns.contains { $0.identifier.rawValue == "name" }
        }!
        func sorted(_ title: String) -> Bool { listView.tableColumns.contains { $0.title == title } }
        func firstUID(_ uid: Int) -> Bool {
            main.dragItem(forRow: 0)?.string(forType: MainViewController.meaMessage)?.contains("|\(uid)|") == true
        }
        main.applySort("from")
        check(sorted("From ↑") && firstUID(2), "Date to From starts at alice")
        main.applySort("from")
        check(sorted("From ↓") && firstUID(1), "second From click starts at Zulu")
        main.applySort("date")
        check(sorted("Date ↓"), "return to Date starts newest first")
        main.applySort("from")
        check(sorted("From ↑") && firstUID(2), "returning from Date resets From to A–Z")
        main.applySort("to")
        check(sorted("To ↑") && firstUID(2), "To starts with first recipient")
        let layout = ctx.settings.settings.uiLayout.tables
        main.applySort("subject")
        main.applySort("subject")
        let first = try ctx.store.message(accountID: "test", uid: 3, mailbox: "INBOX")!
        check(sorted("Subject ↓") && main.dragItem(forRow: 0)?.string(forType: MainViewController.meaMessage)?.contains("|3|") == true, "Inbox sorts by descending subject")
        folders.selectRowIndexes([3], byExtendingSelection: false)
        check(sorted("Date ↓"), "new folder defaults to newest first")
        main.applySort("from")
        folders.selectRowIndexes([6], byExtendingSelection: false)
        check(sorted("Date ↓"), "same folder name in second account has independent sort")
        main.applySort("date")
        folders.selectRowIndexes([3], byExtendingSelection: false)
        check(sorted("From ↑"), "returning to Junk restores ascending sender")
        main.revealMessage(first.shortHex)
        check(sorted("Subject ↓"), "opening a message restores Inbox order")
        listView.selectRowIndexes([2], byExtendingSelection: false)
        folders.selectRowIndexes([3], byExtendingSelection: false)
        folders.selectRowIndexes([2], byExtendingSelection: false)
        check(listView.selectedRow == 2, "folder selection restored by message identity")
        let past = MainViewController.FolderPosition(changed: Date(timeIntervalSince1970: 0), selected: 16, anchor: 16, offset: 0)
        check(past.valid(at: Date(timeIntervalSince1970: 3599)) && !past.valid(at: Date(timeIntervalSince1970: 3600)), "folder position expires at one hour")
        try ctx.store.setMeta("position.4.test.INBOX", String(decoding: JSONEncoder().encode(past), as: UTF8.self))
        folders.selectRowIndexes([3], byExtendingSelection: false)
        folders.selectRowIndexes([2], byExtendingSelection: false)
        check(listView.selectedRow == 0 && sorted("Subject ↓"), "expiry resets position and retains sorting")
        let disk = try SettingsStore.load(from: dir.appendingPathComponent("settings.json"))
        check(disk.uiLayout.folderSorts["other"]?["Junk"] == FolderSort(column: "date", ascending: true) &&
              disk.uiLayout.folderSorts["test"]?["Junk"] == FolderSort(column: "from", ascending: true) &&
              disk.uiLayout.tables == layout && disk.toEmailOnly, "folder sorts persist with shared layout and address preferences")

        for uid in 1...4 {
            let item = MailMessage(accountID: "test", uid: uid, mailbox: "INBOX", subject: "Example \(uid)", sender: "alice@example.org")
            try ctx.learning.addExample(kind: uid == 4 ? "not_spam" : "spam", from: item, source: "user-move")
        }
        try ctx.store.addNote(NoteRow(accountID: "test", uid: 3, mailbox: "INBOX", kind: "verdict", text: "#12 spam: Sale\nMatching patterns supplied to the model\nStars only"))
        for agent in inspected {
            let screen = LearningInspector(ctx: ctx, accountID: "test", message: first, agent: agent)
            let views = tree(screen.view)
            let segments = views.compactMap { $0 as? NSSegmentedControl }
            let text = views.compactMap { $0 as? NSTextView }.first { !$0.isEditable }!
            check(screen.title == agent.name + " agent inspector", "dedicated title for \(agent)")
            if agent == .assistant {
                check(segments.isEmpty && text.string.contains("Summarize in French.") && text.string.contains("BRIEFING"), "Assistant has only its templates")
                continue
            }
            check(segments.count == 1 && segments[0].segmentCount == 5, "no other agent tabs for \(agent)")
            let nav = segments[0]
            nav.selectedSegment = 3
            nav.sendAction(nav.action, to: nav.target)
            let history = views.compactMap { $0 as? NSTableView }.first!
            if agent == .stars {
                check(history.numberOfRows == 1 && text.string.contains("Stars only"), "Stars history excludes spam feedback")
            } else {
                check(history.numberOfRows == 7 && text.string.contains("Sale") && !text.string.contains("Stars only"), "Spam history excludes joint evidence")
            }
            nav.selectedSegment = 4
            nav.sendAction(nav.action, to: nav.target)
            check(text.string.contains("Prefer explicit requests.") == (agent == .spam) &&
                  !text.string.contains("Summarize in French."), "isolated criteria for \(agent)")
        }
        let preview = LearningInspector(ctx: ctx, accountID: "test", message: first, preview: true)
        let previewText = tree(preview.view).compactMap { $0 as? NSTextView }.first { !$0.isEditable }!
        let prompt = try ctx.loop.classificationPrompt(first)
        check(prompt.messages.allSatisfy { previewText.string.contains($0.content!) }, "message preview preserves complete classification input")
        let inspector = LearningInspector(ctx: ctx, accountID: "test", message: first)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 630), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = inspector
        let iv = inspector.view
        iv.layoutSubtreeIfNeeded()
        let controls = tree(iv)
        let tabs = controls.compactMap { $0 as? NSSegmentedControl }.first { $0.segmentCount == 5 }!
        let detail = controls.compactMap { $0 as? NSTextView }.first { !$0.isEditable }!
        let patterns = controls.compactMap { $0 as? NSTableView }.first!
        func tab(_ index: Int) {
            tabs.selectedSegment = index
            tabs.sendAction(tabs.action, to: tabs.target)
            iv.layoutSubtreeIfNeeded()
        }
        func inspectButton(_ title: String) {
            tree(iv).compactMap { $0 as? NSButton }.first { $0.title == title }!.performClick(nil)
        }
        check(patterns.numberOfRows > 0 && detail.string.contains("weighted agreement"), "inspector shows weighted patterns")
        if let path = ProcessInfo.processInfo.environment["MEA_INSPECTOR_IMAGE"],
           let rep = iv.bitmapImageRepForCachingDisplay(in: iv.bounds) {
            iv.cacheDisplay(in: iv.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        tab(1)
        check(patterns.numberOfRows > 0 && detail.string.contains("SUPPORTING EXAMPLES"), "mixed feedback shows source samples")
        inspectButton("Disable")
        check(detail.string.contains("Disabled"), "disable a pattern")
        inspectButton("Enable")
        inspectButton("Mark Legitimate")
        check(detail.string.contains("Corrected"), "correct a pattern")
        inspectButton("Use learned result")
        check(!detail.string.contains("Corrected"), "restore weighted learning")
        tab(2)
        check(patterns.numberOfRows == 4, "inspector includes every saved example")
        tab(3)
        check(detail.string.contains("Sale"), "inspect correction history")
        tab(4)
        check(detail.visibleRect.width > 700 && detail.string.contains("Prefer explicit requests."), "prompt details expand across inspector")
        tab(0)
        check(!patterns.isHiddenOrHasHiddenAncestor && patterns.visibleRect.width > 100, "return from prompt preview to patterns")
        let key = "sender alice@example.org"
        let through = try ctx.learning.model(for: "test").inspect(.spam).first { $0.key == key }!.samples.max()!
        try ctx.learning.setRule(.init(forgottenThrough: through), account: "test", axis: .spam, key: key)
        let reopened = LearningStore(store: ctx.store, settings: ctx.settings, log: ctx.log)
        let remaining = try reopened.model(for: "test").inspect(.spam)
        check(!remaining.isEmpty && !remaining.contains { $0.key == key }, "forgetting persists without removing unrelated patterns")
        let later = MailMessage(accountID: "test", uid: 15, mailbox: "INBOX", subject: "New mail", sender: "alice@example.org")
        try reopened.addExample(kind: "not_spam", from: later, source: "user-unmove")
        let relearned = try reopened.model(for: "test").inspect(.spam).first { $0.key == key }
        check(relearned?.samples.count == 1 && relearned?.positive == false, "forgotten pattern relearns only from later feedback")
        try ctx.store.addChatMessage(role: "user", content: "Test")
        try ctx.store.addChatMessage(role: "assistant", content: "OK")
        let current = try ctx.learning.statistics()
        open(3)
        for _ in 0..<100 where metric("Spam.Feedback") == "…" { try await Task.sleep(for: .milliseconds(30)) }
        check(metric("Spam.Feedback") == "5" && metric("Stars.Feedback") == "0", "separate feedback totals for each agent")
        check(metric("Spam.Mixed") == current.learning[.spam]?.mixed.formatted() && metric("Spam.Overrides") == "0", "mixed evidence and overrides displayed")
        check(metric("Assistant.Your messages") == current.userMessages.formatted() && current.userMessages > 0 &&
              metric("Assistant.Assistant posts") == current.assistantMessages.formatted() && current.chatBytes >= 6, "Assistant shows saved chat activity")
        check(metric("learning.compactionStatus") == "Last successful compaction · Never", "no previous compaction shown explicitly")
        let run = button("Analyze and compact all learning")
        run.performClick(nil)
        for _ in 0..<100 where !run.isEnabled { try await Task.sleep(for: .milliseconds(30)) }
        let report = try ctx.learning.lastCompaction()
        let stamp = report!.date.formatted(date: .abbreviated, time: .shortened)
        check(metric("learning.compactionStatus") == "Last successful compaction · " + stamp + "\n" + report!.details, "last successful compaction above counts")
        check(report?.comparison?.tested == 5 && (report!.comparison?.after.knowledgeBytes ?? 0) > 0 && tree(view).contains { $0 is NSGridView }, "persisted before and after results")
        let legacy = LearningStore.Compaction(date: Date())
        check(legacy.details.contains("No prior rule snapshot"), "older reports do not invent a baseline")
        check(run.isEnabled && report?.accounts["test"]?.examples == 5 && report?.accounts["other"]?.examples == 0, "manual analysis processes each saved account independently")
        let restoredModel = try LearningStore(store: ctx.store, settings: ctx.settings, log: ctx.log).model(for: "test")
        let usable = restoredModel.inspect(.spam).filter(\.eligible).count.formatted()
        for _ in 0..<100 where metric("Spam.Active rules") != usable { try await Task.sleep(for: .milliseconds(30)) }
        check(metric("Spam.Active rules") == usable, "usable rules reflect compacted model")
        check(restoredModel.inspect(.spam).first { $0.key == key }?.samples.count == 1, "full rebuild preserves the forget cutoff")
        let old = Date().addingTimeInterval(-3 * 86400)
        ctx.loop.setAutoRun(false)
        try ctx.settings.update { $0.prompts.compactDaily = true }
        let repeatRun = try ctx.learning.compact(now: old)
        check(repeatRun.changes?.added == 0 && repeatRun.changes?.removed == 0 && repeatRun.changes?.modified == 0 && repeatRun.changes?.newExamples == 0, "repeat run reports zero real changes")
        open(2)
        open(3)
        let oldStamp = old.formatted(date: .abbreviated, time: .shortened)
        check(metric("learning.compactionStatus")?.contains(oldStamp) == true, "Agents shows previous saved compaction on reopen")
        ctx.loop.scheduleTimer()
        try await Task.sleep(for: .milliseconds(150))
        let paused = try ctx.learning.lastCompaction()
        check(paused?.date == old, "overdue compaction stays paused with timer off and manual run remains available")
        do {
            _ = try ctx.learning.compact(automatic: true)
            check(false, "automatic compaction blocked when timer off")
        } catch is CancellationError { check(true, "automatic compaction blocked when timer off") }
        ctx.loop.setAutoRun(true)
        for _ in 0..<150 {
            if try ctx.learning.lastCompaction()?.lastSkipped != nil { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        let skipped = try ctx.learning.lastCompaction()
        check(skipped?.date == old && skipped?.lastSkipped != nil, "timer skips unchanged feedback and keeps last rebuild date")
        for _ in 0..<50 where metric("learning.compactionStatus")?.contains("rebuild skipped") != true {
            try await Task.sleep(for: .milliseconds(30))
        }
        check(metric("learning.compactionStatus")?.contains("rebuild skipped") == true, "automatic skip refreshes open pane")
        try ctx.learning.addExample(kind: "spam", from: MailMessage(accountID: "test", uid: 800, subject: "Novel promotion", sender: "shop@example.net"), source: "user-move")
        let updated = try ctx.learning.compact(automatic: true)
        check(updated.lastSkipped == nil && updated.changes?.newExamples == 1 && (updated.changes?.added ?? 0) > 0, "new feedback triggers rebuild and identity changes")
        for _ in 0..<50 where metric("learning.compactionStatus")?.contains("1 new example") != true {
            try await Task.sleep(for: .milliseconds(30))
        }
        check(metric("learning.compactionStatus")?.contains("1 new example") == true, "automatic compaction refreshes the open Agents pane")
        try ctx.settings.update { $0.prompts.compactDaily = false }
        ctx.loop.scheduleTimer()
        do {
            _ = try ctx.learning.compact(automatic: true)
            check(false, "daily setting disables compaction independently")
        } catch is CancellationError { check(true, "daily setting disables compaction independently") }
        ctx.loop.setAutoRun(false)



    }

    @MainActor private static func checkStopControl(in dir: URL) async throws {
        let ctx = try AppContext.make(directory: dir)
        let controller = MainViewController(ctx: ctx)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1250, height: 700),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.contentViewController = controller
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(350))
        let button = window.toolbar!.items.compactMap { $0.view as? GuardedStopButton }.first!
        precondition(button.window === window && button.isEnabled)
        let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        func click(_ point: NSPoint) {
            func event(_ type: NSEvent.EventType) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            NSApp.sendEvent(event(.leftMouseDown))
            NSApp.sendEvent(event(.leftMouseUp))
        }
        ctx.loop.setAutoRun(true)
        click(center)
        try await Task.sleep(for: .milliseconds(220))
        precondition(button.armed && ctx.settings.settings.llm.autoRun, "first click must only arm")
        click(NSPoint(x: 150, y: 10))
        try await Task.sleep(for: .milliseconds(50))
        precondition(!button.armed && ctx.settings.settings.llm.autoRun, "outside click must disarm")
        click(center)
        NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!)
        precondition(!button.armed && ctx.settings.settings.llm.autoRun, "Escape must disarm")
        let marker = ProcessInfo.processInfo.environment["SMOKE_IMAP_STOP_PROBE"]!
        try ctx.settings.update {
            $0.accounts = [AccountSettings(id: "slow", host: "127.0.0.1", port: 29930, useTLS: false,
                                           username: "slow-stop-test", password: "fixture")]
        }
        ctx.loop.runNow()
        for _ in 0..<150 where !FileManager.default.fileExists(atPath: marker) {
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(FileManager.default.fileExists(atPath: marker) && ctx.loop.running)
        click(center)
        try await Task.sleep(for: .milliseconds(220))
        let began = ProcessInfo.processInfo.systemUptime
        click(center)
        for _ in 0..<100 where ctx.loop.running { try await Task.sleep(for: .milliseconds(10)) }
        let elapsed = ProcessInfo.processInfo.systemUptime - began
        precondition(!ctx.loop.running && !ctx.loop.isSyncing && elapsed < 1, "stop must interrupt blocked IMAP")
        precondition(ctx.loop.lastActivity?.stopped == true && ctx.loop.lastSummary?.hasPrefix("Stopped at ") == true)
        print("PASS cancelled blocked IMAP in", elapsed, "seconds")
        precondition(!button.armed && !ctx.settings.settings.llm.autoRun && ctx.loop.forcedStop, "second click must stop")
        print("PASS real toolbar click, outside cancellation, rearm and immediate stop")
        try await Task.sleep(for: .milliseconds(1100))
        let status = controller.mailContent.subviews.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "runActivity" }!
        precondition(!status.isHidden && status.title.contains("Today · 0 emails") && status.frame.width > 100)
        let folder = controller.mailContent.subviews.first { $0.identifier?.rawValue == "folderStatus" }!
        let lessons = controller.mailContent.subviews.compactMap { $0 as? NSButton }.first { $0.title.hasPrefix("Learning") }!
        let grey = folder as! NSTextField
        let original = (grey.stringValue, status.title, lessons.title)
        func layoutBar(_ width: CGFloat) -> CGFloat {
            window.setContentSize(NSSize(width: width, height: 700))
            controller.view.needsLayout = true
            controller.view.layoutSubtreeIfNeeded()
            controller.view.layoutSubtreeIfNeeded()
            let left = grey.alignmentRect(forFrame: grey.frame)
            let middle = status.alignmentRect(forFrame: status.frame)
            let right = lessons.alignmentRect(forFrame: lessons.frame)
            precondition(abs(left.minX - 14) < 1)
            if !status.isHidden {
                precondition(middle.minX - left.maxX >= 13 && middle.maxX <= controller.view.bounds.width - 13)
            }
            if !lessons.isHidden {
                precondition(right.minX - (status.isHidden ? left.maxX : middle.maxX) >= 13)
                precondition(abs(controller.view.bounds.width - right.maxX - 14) < 1)
            }
            return middle.minX
        }
        grey.stringValue = "Timer off"
        let anchor = layoutBar(1250)
        grey.stringValue = "Next execution in 1m 23s · 2 pending in Inbox"
        precondition(layoutBar(1250) == anchor && anchor == 440 && !lessons.isHidden)
        grey.stringValue = String(repeating: "W", count: 40)
        precondition(layoutBar(1250) > anchor && !status.isHidden)
        grey.stringValue = "Timer off"
        status.title = String(repeating: "W", count: 55)
        lessons.title = "Learning · 134 spam filter lessons · 28 star lessons"
        precondition(layoutBar(900) < anchor && lessons.isHidden && !status.isHidden)
        grey.stringValue = String(repeating: "W", count: 40)
        _ = layoutBar(900)
        precondition(status.isHidden && lessons.isHidden && !grey.isHidden)
        (grey.stringValue, status.title, lessons.title) = original
        _ = layoutBar(1250)
        precondition(!status.isHidden && !lessons.isHidden)
        print("PASS stable activity anchor, collision, hide order and restoration")
        status.performClick(nil)
        try await Task.sleep(for: .milliseconds(350))
        func showsDetails(_ view: NSView) -> Bool {
            if let text = view as? NSTextView, text.string.contains("Latest activity") && text.string.contains("Stopped at") { return true }
            return view.subviews.contains(where: showsDetails)
        }
        precondition(NSApp.windows.filter { $0.isVisible }.compactMap { $0.contentView }.contains(where: showsDetails))
        print("PASS stopped status opens activity popover")
        try Data("pass".utf8).write(to: URL(fileURLWithPath: marker + ".success"))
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
        try ctx.settings.update {
            $0.llm.baseURL = "http://127.0.0.1:29931/v1"
            $0.llm.profiles = []
            $0.llm.activeProfileID = nil
            $0.notifications.enabled = false
        }
        func tree(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(tree) }
        let views = tree(controller.view)
        let table = views.compactMap { $0 as? NSTableView }.first { $0.tableColumns.count >= 5 }!
        let learning = views.compactMap { $0 as? NSButton }.first { $0.title.hasPrefix("Learning") }!
        let run = controller.toolbar(bar, itemForItemIdentifier: .init("runNow"), willBeInsertedIntoToolbar: true)!
        let sample = Array(try ctx.store.messages(accountID: "test", mailbox: "INBOX").prefix(2))
        precondition(sample.count == 2)
        func selectPairAndAct(_ title: String) throws {
            controller.revealMessage(sample[0].shortHex)
            let first = table.selectedRow
            controller.revealMessage(sample[1].shortHex)
            let second = table.selectedRow
            precondition(first >= 0 && second >= 0 && first != second)
            table.selectRowIndexes([first, second], byExtendingSelection: false)
            let menu = controller.tableView(table, menuFor: nil)!
            let item = menu.item(withTitle: title)!
            precondition(item.isEnabled)
            menu.performActionForItem(at: menu.index(of: item))
        }
        for flag in [true, false] {
            // Make one message match already. Both must still receive feedback.
            if let m = try ctx.store.message(shortHex: sample[0].shortHex), m.isFlagged != flag {
                try await ctx.starByUser(m, flagged: flag)
            }
            try selectPairAndAct(flag ? "Set star (learn)" : "Remove star (learn)")
            let initial = run.image
            try await Task.sleep(for: .milliseconds(250))
            precondition(initial !== run.image, "Missing star learning spinner")
            for row in table.selectedRowIndexes {
                let view = controller.tableView(table, rowViewForRow: row) as! MessageRowView
                precondition(view.isWorking, "Missing star activity on a selected row")
            }
            try await Task.sleep(for: .milliseconds(1500))
            precondition(learning.title.contains("2 of 2") && table.selectedRowIndexes.count == 2, "Missing bulk confirmation")
            for m in sample {
                let current = try ctx.store.message(shortHex: m.shortHex)!
                let notes = try ctx.store.notes(accountID: "test", uid: current.uid, mailbox: current.mailbox)
                precondition(current.isFlagged == flag && notes.last?.kind == "attention" &&
                    notes.last!.text.hasPrefix(flag ? "Needs attention" : "No attention needed"))
            }
            print("PASS mixed selection star learning, animation and count", flag)
        }
        for (title, destination, prefix) in [("Move to spam (learn)", "Junk", "spam:"), ("Move out of spam (learn)", "INBOX", "legitimate:")] {
            try selectPairAndAct(title)
            var learned = 0
            for _ in 0..<200 {
                learned = 0
                for m in sample {
                    guard let moved = try ctx.store.message(shortHex: m.shortHex), moved.mailbox == destination, moved.agentDone else { continue }
                    let notes = try ctx.store.notes(accountID: "test", uid: moved.uid, mailbox: destination)
                    if notes.contains(where: { $0.kind == "lesson" && $0.text.hasPrefix(prefix) }) { learned += 1 }
                }
                if learned == 2 && !ctx.loop.isRunning { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            if learned != 2 {
                let diagnostics = try String(contentsOf: ctx.log.logFileURL, encoding: .utf8)
                fputs(String(diagnostics.suffix(4500)), stderr)
                exit(1)
            }
            print("PASS both selected messages learned for", title)
        }
        let target = sample[0].shortHex
        controller.revealMessage(target)
        let before = try ctx.store.db.int("SELECT count(*) FROM examples")
        let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!
        table.keyDown(with: key)
        for _ in 0..<100 {
            if try ctx.store.message(shortHex: target)?.mailbox == "Trash" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let trashed = try ctx.store.message(shortHex: target)
        let after = try ctx.store.db.int("SELECT count(*) FROM examples")
        precondition(trashed?.mailbox == "Trash" && before == after)
        controller.revealMessage(target)
        table.keyDown(with: key)
        let stillThere = try ctx.store.message(shortHex: target)
        precondition(stillThere?.mailbox == "Trash")
        print("PASS Delete files in Trash without learning and is inert inside Trash")
        try ctx.settings.update { $0.prompts.moveSpam = false; $0.prompts.applyStars = false }
        for uid in [1, 2] {
            try ctx.store.setAgentDone(accountID: "test", uid: uid, done: false, by: "recheck", mailbox: "INBOX")
            try ctx.tasks.enqueueClassify(accountID: "test", uid: uid, mailbox: "INBOX")
        }
        await ctx.loop.runPass(only: ["test|1|INBOX", "test|2|INBOX"])
        for uid in [1, 2] {
            let item = try ctx.store.message(accountID: "test", uid: uid, mailbox: "INBOX")!
            let notes = try ctx.store.notes(accountID: "test", uid: uid, mailbox: "INBOX")
            precondition(item.agentDone && !item.isFlagged && notes.contains { $0.text.contains("recommendation only") })
        }
        print("PASS recommendation mode records both decisions without changing mail")
        let activity = ctx.loop.lastActivity!
        precondition(activity.recommendations == 2 && activity.moved == 0 && activity.starred == 0)
        let review = activity.reviews[0]
        var opened = ""
        let details = RunActivityController(activity: activity, previous: nil, labels: ["test": "Test"]) { id in
            opened = id
            controller.revealMessage(id)
            return true
        }
        let text = (details.view as! NSScrollView).documentView as! NSTextView
        let range = (text.string as NSString).range(of: "#" + review.id)
        precondition(range.location != NSNotFound && text.string.contains(review.subject) && text.string.contains(review.reason))
        let link = text.textStorage!.attribute(.link, at: range.location, effectiveRange: nil)!
        precondition(details.textView(text, clickedOnLink: link, at: range.location) && opened == review.id)
        let selected = controller.tableView(table, viewFor: table.tableColumns.first { $0.identifier.rawValue == "id" }, row: table.selectedRow) as? NSTableCellView
        precondition(selected?.textField?.stringValue.contains(review.id) == true)
        print("PASS activity recommendations, subject, reason and ID navigation")
        let folderList = views.compactMap { $0 as? NSTableView }.first {
            $0.tableColumns.contains { $0.identifier.rawValue == "name" }
        }!
        controller.revealMessage(sample[1].shortHex)
        let inboxRow = folderList.selectedRow
        controller.view.layoutSubtreeIfNeeded()
        let clip = table.enclosingScrollView!.contentView
        clip.scroll(to: NSPoint(x: 0, y: 1207))
        NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: table.enclosingScrollView!)
        let savedY = clip.bounds.minY
        controller.revealMessage(target)
        folderList.selectRowIndexes([inboxRow], byExtendingSelection: false)
        precondition(savedY > 0 && abs(clip.bounds.minY - savedY) < 2, "Inbox scroll offset was lost")
        print("PASS Inbox scroll position restored after visiting Trash")
        controller.applySort("from")
        precondition(table.rows(in: table.visibleRect).location == 0, "New sort must show the first row")
        print("PASS sorting a scrolled folder shows the first row")
    }
}
