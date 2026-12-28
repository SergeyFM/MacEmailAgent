import AppKit

@main
struct UnifiedMailboxes {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        guard let root = ProcessInfo.processInfo.environment["MEA_TEST_ROOT"] else { exit(2) }
        let dir = URL(fileURLWithPath: root).appendingPathComponent("profile")
        let ctx = try AppContext.make(directory: dir)
        func check(_ condition: Bool, _ label: String) {
            print(condition ? "PASS" : "FAIL", label)
            fflush(stdout)
            if !condition { exit(1) }
        }
        let ids = ["work", "home"]
        try ctx.settings.update { settings in
            settings.llm.autoRun = false
            settings.llm.baseURL = "http://127.0.0.1:1/v1"
            settings.notifications.enabled = false
            settings.accounts = ids.enumerated().map { index, id in
                AccountSettings(id: id, host: "127.0.0.1", port: 31941 + index, useTLS: false,
                                username: id + "@example.org", password: "mock")
            }
        }
        for id in ids {
            let folders = ["INBOX": "", "Receipts": "", "Hidden": "\\Noselect",
                           id == "home" ? "Indesirables" : "Junk": "\\Junk",
                           id == "home" ? "Corbeille" : "Trash": "\\Trash",
                           id + "/Receipts": ""]
            for (name, flags) in folders {
                try ctx.store.upsertMailbox(accountID: id, name: name, attributes: flags, uidvalidity: 1, lastUID: 43)
            }
            for uid in 41...43 {
                try ctx.store.upsertMessage(MailMessage(accountID: id, uid: uid, mailbox: "INBOX",
                     subject: "Example \(uid)", bodyText: id, messageID: "duplicate-\(uid)"))
            }
            let wrong = id == "home" ? "Trash" : "Corbeille"
            try ctx.store.upsertMessage(MailMessage(accountID: id, uid: 42, mailbox: wrong, subject: "Decoy"))
        }
        let folders = try UnifiedFolder.catalog(ctx)
        func row(_ key: String) -> Int { folders.firstIndex { $0.key == key }! + 1 }
        check(!folders.contains { $0.title == "Hidden" }, "nonselectable folders excluded")
        check(try ctx.store.list(query: nil, scope: .folders([:])).isEmpty, "empty scope")
        let main = MainViewController(ctx: ctx)
        let view = main.view
        view.frame = NSRect(x: 0, y: 0, width: 1200, height: 720)
        main.viewDidAppear()
        defer { main.viewDidDisappear() }
        func tree(_ node: NSView) -> [NSView] { [node] + node.subviews.flatMap(tree) }
        let controls = tree(view)
        let mode = controls.first { $0.identifier?.rawValue == "mailboxMode" } as! NSSegmentedControl
        let cleanup = controls.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == "Empty Trash & Junk…" }!
        let tables = controls.compactMap { $0 as? NSTableView }
        let list = tables.first { $0.tableColumns.count >= 5 } as! ContextMenuTableView
        let sidebar = tables.first { $0.tableColumns.first?.title == "Mailboxes" }!
        view.layoutSubtreeIfNeeded()
        check(abs(mode.frame.midY - cleanup.frame.midY) < 3 && cleanup.frame.minX > mode.frame.maxX &&
              cleanup.image != nil && mode.image(forSegment: 1) != nil, "inline graphical controls")
        func switchTo(_ index: Int) {
            mode.selectedSegment = index
            mode.sendAction(mode.action!, to: mode.target)
            view.layoutSubtreeIfNeeded()
        }
        check(mode.selectedSegment == 0 && list.numberOfRows == 3, "Separate default")
        switchTo(1)
        check(list.numberOfRows == 6 && sidebar.numberOfRows == folders.count + 1, "one unified tree and six distinct rows")
        check(main.folderContextMenu(row: 1) == nil, "no destructive folder command")
        main.applySort("mailbox")
        check(list.headerView != nil && list.tableColumns.contains { $0.title == "Mailbox ↑" } &&
              main.dragItem(forRow: 0)!.string(forType: MainViewController.meaMessage)!.hasPrefix("home|"), "sortable account column")
        let bar = NSToolbar(identifier: "test")
        let search = main.toolbar(bar, itemForItemIdentifier: .init("search"), willBeInsertedIntoToolbar: true)!.view as! NSSearchField
        func select(_ uid: Int) {
            search.stringValue = "Example \(uid)"
            search.sendAction(search.action!, to: search.target)
            check(list.numberOfRows == 2, "search matching UID \(uid) across accounts")
            list.selectRowIndexes([0, 1], byExtendingSelection: false)
        }
        func waitForMove() async throws {
            for _ in 0..<150 {
                if list.numberOfRows == 0 { return }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            check(false, "move timeout")
        }
        select(42)
        let delete = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51)!
        list.keyDown(with: delete)
        try await waitForMove()
        select(41)
        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        let payload = main.dragItems(forRow: 0)[0].string(forType: MainViewController.meaMessage)!
        pb.setString(payload, forType: MainViewController.meaMessage)
        check(main.selectedAccountID.isEmpty && main.dndValidate(pb, row: row("path:work/Receipts")).isEmpty,
              "mixed accounts cannot file in a one-account folder")
        check(main.dndValidate(pb, row: row("Spam")) == .move, "mixed drop to localized Spam")
        let menu = main.tableView(list, menuFor: nil)!
        check(menu.item(withTitle: "Move To")!.submenu!.item(withTitle: "home/Receipts")?.isEnabled == false,
              "unsupported menu target disabled")
        menu.performActionForItem(at: menu.indexOfItem(withTag: 2))
        try await waitForMove()
        check(main.dndValidate(pb, row: row("Spam")).isEmpty, "stale drag rejected")
        select(43)
        pb.clearContents()
        let receipts = main.dragItems(forRow: 0)[0].string(forType: MainViewController.meaMessage)!
        check(pb.setString(receipts, forType: MainViewController.meaMessage), "write new drag payload")
        check(main.dndValidate(pb, row: row("path:Receipts")) == .move, "validate mixed drag to Receipts")
        check(main.dndAccept(pb, row: row("path:Receipts")), "mixed drag to Receipts")
        try await waitForMove()
        sidebar.selectRowIndexes([row("Trash")], byExtendingSelection: false)
        check(list.numberOfRows == 2, "Trash ignores decoy folder pairs")
        list.keyDown(with: delete)
        check(list.numberOfRows == 2 && main.tableView(list, menuFor: nil)?.item(withTag: 8)?.isEnabled == false,
              "Delete never empties unified Trash")
        let home = try ctx.store.message(accountID: "home", uid: 42, mailbox: "Corbeille")!
        main.revealMessage(home.shortHex)
        check(main.selectedAccountID == "home", "reveal exact message")
        switchTo(0)
        check(list.numberOfRows == 1 && main.selectedAccountID == "home" &&
              list.tableColumns.allSatisfy { $0.identifier.rawValue != "mailbox" }, "return to physical folder")
        switchTo(1)
        let disk = try SettingsStore.load(from: dir.appendingPathComponent("settings.json"))
        check(disk.uiLayout.unifiedMailboxes && disk.uiLayout.unifiedSorts["INBOX"]?.column == "mailbox", "persist mode and sort")
        await ctx.sync.disconnect()
        try ctx.store.upsertMailbox(accountID: "home", name: "OtherBin", attributes: "\\Trash", uidvalidity: 1, lastUID: 0)
        try ctx.store.upsertMailbox(accountID: "home", name: "Archives", attributes: "\\Archive", uidvalidity: 1, lastUID: 0)
        try ctx.store.upsertMailbox(accountID: "work", name: "Archive", attributes: "", uidvalidity: 1, lastUID: 0)
        let changed = try UnifiedFolder.catalog(ctx)
        check(changed.first { $0.key == "Trash" }?.paths["home"] == nil, "ambiguous Trash is excluded")
        check(changed.first { $0.key == "Archive" }?.paths.count == 2, "advertised and conventional Archive match")
        try ctx.settings.update { $0.accounts[1].trashFolderName = "Corbeille" }
        check(try UnifiedFolder.catalog(ctx).first { $0.key == "Trash" }?.paths["home"] == "Corbeille",
              "explicit configuration resolves ambiguous Trash")
        var pop = AccountSettings(id: "local", host: "127.0.0.1", port: 1)
        pop.provider = "pop3"
        pop.spamFolderName = "Quarantine"
        try ctx.settings.update { $0.accounts.append(pop) }
        try ctx.store.upsertMessage(MailMessage(accountID: "local", uid: 42, mailbox: "INBOX", subject: "Local"))
        let before = try UnifiedFolder.catalog(ctx)
        check(before.first { $0.key == "Trash" }?.paths["local"] == nil, "no invented POP3 Trash")
        let path = before.first { $0.key == "Spam" }!.paths["local"]!
        let moved = try await ctx.sync.moveMessage(accountID: "local", uid: 42, mailbox: "INBOX", to: path, exactFolder: true)
        let after = try UnifiedFolder.catalog(ctx)
        check(moved.ok && after.first { $0.key == "Spam" }?.paths["local"] == "Quarantine",
              "first POP3 spam move creates the designated local folder and keeps it visible")
    }
}
