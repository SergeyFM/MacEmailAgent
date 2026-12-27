// AppDelegate.swift — application lifecycle: builds the AppContext, shows the
// three-pane window, owns the auxiliary windows (Settings, Log, Chat) and the
// menu-bar status item with the loop-control menu (SPEC §6.1, §11).
import AppKit
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    private var ctx: AppContext?
    private var window: NSWindow!
    private var statusItem: NSStatusItem!
    private var mainVC: MainViewController?
    private var composeWC: ComposeWindowController?
    private var frameSaveTimer: Timer?
    /// Closures behind status-menu items, indexed by the item's tag.
    private var menuActions: [() -> Void] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            ctx = try AppContext.make()
        } catch {
            let alert = NSAlert()
            alert.messageText = "MacEmailAgent"
            alert.informativeText = "Could not build the app context:\n\(error)"
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        guard let ctx else { return }
        ctx.log.append(category: "app", message: "app launched")
        // v0.25.4: the tumbler used to be forced off on every launch (v0.14.6,
        // so "Run now" stayed the default) — which silently ate the user's
        // "on" at every relaunch. v0.25.4 batch 5: the launch state is now a
        // setting (llm.timerStart): `.off` starts every launch with the
        // switch off, `.last` restores the persisted switch.
        if ctx.settings.settings.llm.timerStart == .off, ctx.settings.settings.llm.autoRun {
            try? ctx.settings.update { $0.llm.autoRun = false }
        }
        let vc = MainViewController(ctx: ctx)
        mainVC = vc

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1250, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = "MacEmailAgent \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")"
        window.isReleasedWhenClosed = false
        UNUserNotificationCenter.current().delegate = self
        window.contentViewController = vc
        window.minSize = NSSize(width: 900, height: 560)
        window.delegate = self
        restoreWindowFrame(ctx: ctx)
        if ProcessInfo.processInfo.environment["MEA_MOUSELOG"] == "1" {
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { ev in
                NSLog("MOUSE %@ count=%d win=%@", ev.type == .leftMouseDown ? "down" : "up",
                      Int(ev.clickCount), NSStringFromPoint(ev.locationInWindow))
                return ev
            }
        }
        window.makeKeyAndOrderFront(nil)

        buildStatusItem(ctx: ctx)
        buildMainMenu()
        ctx.loop.start()
        if !MailStoreSupportDirectory.isTest {
            Task { await ctx.telegram.listen(in: ctx) }
        }
        if ProcessInfo.processInfo.environment["MEA_TEST_ROOT"] != nil,
           ProcessInfo.processInfo.environment["MEA_CLOSE_WINDOW"] == "1" {
            window.close()
            ctx.log.append(category: "app", message: "test window closed: \(!window.isVisible)")
        }
        Task { await ctx.notifier.ensureAuthorization() }
        NSApp.activate(ignoringOtherApps: true)
        guard MailStoreSupportDirectory.isTest else { return }
        // Harness hook: MEA_OPEN_SETTINGS=1 opens the settings pane without a
        // synthetic click (toolbar/menu clicks are dead for shell launches).
        if ProcessInfo.processInfo.environment["MEA_OPEN_SETTINGS"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.showSettings()
            }
        }
        if ProcessInfo.processInfo.environment["MEA_TUMBLER_ON"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.mainVC?.harnessSetTimer(true)
            }
        }
        if ProcessInfo.processInfo.environment["MEA_RUNNOW"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.mainVC?.harnessRunNow()
            }
        }
        if ProcessInfo.processInfo.environment["MEA_SYNCNOW"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.mainVC?.harnessReceiveNow()
            }
        }
        if let v = ProcessInfo.processInfo.environment["MEA_RUNSPIN"] {
            let s = Double(v) ?? 2
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.mainVC?.harnessRunSpinHold(s)
            }
        }
        // Same trick for the chat / log panels and the compose window, so the
        // screenshot harness can capture them without synthetic clicks.
        if ProcessInfo.processInfo.environment["MEA_CHAT"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.mainVC?.toggleChatPanelFromMenu()
            }
        }
        if ProcessInfo.processInfo.environment["MEA_LOG"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.mainVC?.toggleLogPanelFromMenu()
            }
        }
        if ProcessInfo.processInfo.environment["MEA_COMPOSE"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.showCompose()
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let compose = composeWC, let window = compose.window, window.isVisible,
           !compose.windowShouldClose(window) { return .terminateCancel }
        if mainVC?.canQuitWithSettings() == false { return .terminateCancel }
        return .terminateNow
    }

    /// Keep monitoring while the main window is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    private func showInboxWindow() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showInboxWindow()
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        completion([.banner, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completion: @escaping () -> Void) {
        let id = response.notification.request.identifier
        DispatchQueue.main.async {
            self.showInboxWindow()
            if id.hasPrefix("important-") { self.mainVC?.revealMessage(String(id.dropFirst("important-".count))) }
            completion()
        }
    }

    // MARK: Window frame memory (v0.14.2)

    /// Restores the last window size/position, clamped between the content
    /// minimum and the screen's visible frame.
    private func restoreWindowFrame(ctx: AppContext) {
        let u = ctx.settings.settings.uiLayout
        let vf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1600, height: 1000)
        let w = min(max(u.windowWidth, window.minSize.width), vf.width)
        let h = min(max(u.windowHeight, window.minSize.height), vf.height)
        var frame = window.frame
        frame.size = NSSize(width: w, height: h)
        if u.windowX >= 0, u.windowY >= 0 {
            frame.origin = NSPoint(
                x: min(max(u.windowX, vf.minX), vf.maxX - w),
                y: min(max(u.windowY, vf.minY), vf.maxY - h))
        } else {
            frame.origin = NSPoint(x: vf.midX - w / 2, y: vf.midY - h / 2)
        }
        window.setFrame(frame, display: true)
        // Double-click zoom on the title bar is the normal macOS expectation;
        // the launch-time window-server zoom is suppressed by windowShouldZoom
        // until the restore has settled (v0.15.2).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.zoomAllowed = true
            if let w = self?.window, ProcessInfo.processInfo.environment["MEA_ZOOM"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { w.performZoom(nil) }
            }
        }
    }

    func windowDidResize(_ notification: Notification) {
        if let w = notification.object as? NSWindow,
           ProcessInfo.processInfo.environment["MEA_DEBUGFRAME"] == "1" {
            NSLog("RESIZE %@", NSStringFromRect(w.frame))
        }
        // A required-width chain (content minimums on wide virtual screens)
        // can stretch the window past the saved frame; clamp it back on the
        // next runloop turn (a synchronous setFrame inside the display cycle
        // oscillates: constraints re-dirty until AppKit gives up). A budget
        // stops the clamp if some VM quirk keeps re-stretching (v0.14.6).
        // User edge-drag resizes opt out via `userResizing`.
        if let w = notification.object as? NSWindow, !userResizing, let ctx,
           ProcessInfo.processInfo.environment["MEA_NOCLAMP"] != "1", clampBudget > 0 {
            let u = ctx.settings.settings.uiLayout
            let vf = w.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? w.frame
            let maxW = min(max(CGFloat(u.windowWidth), w.minSize.width), vf.width)
            let maxH = min(max(CGFloat(u.windowHeight), w.minSize.height), vf.height)
            // A title-bar zoom is intentional: for a short window after
            // shouldZoom, resizes stand (and are remembered) instead of being
            // clamped back to the pre-zoom frame — the zoom animation emits
            // several resize notifications, so a one-shot match is not
            // enough (v0.15.2).
            if Date() < zoomUntil {
                scheduleFrameSave()
                return
            }
            if w.frame.width > maxW + 1 || w.frame.height > maxH + 1 {
                clampBudget -= 1
                DispatchQueue.main.async { [weak self, weak w] in
                    guard let self, let w, !self.userResizing else { return }
                    var f = w.frame
                    f.size.width = maxW
                    f.size.height = maxH
                    w.setFrame(f, display: true)
                    self.scheduleFrameSave()
                }
                return
            }
        }
        scheduleFrameSave()
    }

    // Set while the user drags a window edge so the clamp above does not
    // fight an intentional resize.
    var userResizing = false
    private var clampBudget = 8

    func resetClampBudget() { clampBudget = 8 }

    // The VM's window server zooms the key window to the visible frame at
    // launch; the restored frame must win instead (v0.14.6) — so zoom is
    // refused until the restore settles, and allowed afterwards, which is
    // what makes the title-bar double click expand the window (v0.15.2).
    private var zoomAllowed = false
    private var zoomUntil = Date.distantPast
    func windowShouldZoom(_ window: NSWindow, toFrame newFrame: NSRect) -> Bool {
        NSLog("SHOZZOOM allowed=%@ frame=%@", zoomAllowed ? "Y" : "N", NSStringFromRect(newFrame))
        if zoomAllowed { zoomUntil = Date().addingTimeInterval(1.5) }
        return zoomAllowed
    }

    func windowDidZoom(_ notification: Notification) {
        NSLog("ZOOM to %@", NSStringFromRect((notification.object as? NSWindow)?.frame ?? .zero))
        scheduleFrameSave()
    }
    func windowDidMove(_ notification: Notification) { scheduleFrameSave() }

    private func scheduleFrameSave() {
        frameSaveTimer?.invalidate()
        frameSaveTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: false) { [weak self] _ in
            guard let self, let w = self.window, let ctx = self.ctx else { return }
            let f = w.frame
            try? ctx.settings.update {
                $0.uiLayout.windowWidth = f.width
                $0.uiLayout.windowHeight = f.height
                $0.uiLayout.windowX = f.origin.x
                $0.uiLayout.windowY = f.origin.y
            }
        }
    }

    // MARK: Auxiliary windows

    private func showSettings() {
        showInboxWindow()
        guard let ctx else { return }
        ctx.log.append(category: "settings", message: "settings requested")
        mainVC?.showSettingsPane()
    }

    private func showLog() {
        showInboxWindow()
        mainVC?.toggleLogPanelFromMenu()
    }

    /// Empty Trash (delete sprint, SPEC §5.3): confirmed EXPUNGE of every
    /// account's trash folder. expungeTrash() logs each account.
    private func emptyTrash() {
        guard let ctx else { return }
        let targets = ctx.settings.settings.accounts.compactMap { acc -> (String, String, String)? in
            guard let trash = ctx.sync.trashMailbox(accountID: acc.id) else { return nil }
            return (acc.id, acc.username.isEmpty ? acc.id : acc.username, trash)
        }
        let alert = NSAlert()
        guard !targets.isEmpty else {
            alert.messageText = "No Trash folder available"
            alert.informativeText = "Sync your IMAP account and choose its Trash folder in Mailboxes."
            alert.runModal()
            return
        }
        alert.messageText = "Empty Trash?"
        let list = targets.map { "\($0.1)  /  \($0.2)" }.joined(separator: "\n")
        alert.informativeText = "Permanently remove every message in the following folders? This cannot be undone.\n\n\(list)"
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Empty Trash")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        Task { @MainActor in
            var failures: [String] = []
            for (id, name, trash) in targets {
                do { _ = try await ctx.sync.expungeTrash(accountID: id, expectedFolder: trash) }
                catch { failures.append("\(name) · \(error)") }
            }
            if !failures.isEmpty {
                let error = NSAlert()
                error.messageText = "Couldn’t empty every Trash folder"
                error.informativeText = failures.joined(separator: "\n")
                error.runModal()
            }
        }
    }

    private func showCompose() {
        guard let ctx else { return }
        if composeWC?.window?.isVisible != true {
            let selected = mainVC?.selectedAccountID ?? ""
            let account = selected.isEmpty ? ctx.settings.settings.accounts.first?.id ?? "" : selected
            composeWC = ComposeWindowController(ctx: ctx, accountID: account)
        }
        ctx.log.append(category: "mail", message: "compose window opened")
        composeWC?.showWindow(nil)
        composeWC?.window?.makeKeyAndOrderFront(nil)
    }

    private func showChat() {
        showInboxWindow()
        mainVC?.toggleChatPanelFromMenu()
    }

    // MARK: Status item

    /// Creates the status item and its loop-control menu (spec §6.1, §11).
    private func buildStatusItem(ctx: AppContext) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // Monochrome template glyph — the system tints it for light/dark menu bars.
        if let img = NSImage(named: "StatusTemplate") ??
            NSImage(systemSymbolName: "envelope", accessibilityDescription: "MacEmailAgent") {
            img.isTemplate = true
            statusItem.button?.setAccessibilityLabel("MacEmailAgent")
            statusItem.button?.image = img
        } else {
            statusItem.button?.title = "✉️"
        }
        let menu = NSMenu()
        menu.addItem(menuItem("Open Mail", key: "") { self.showInboxWindow() })
        menu.addItem(menuItem("Sync", key: "r", mods: [.shift, .command]) { self.mainVC?.harnessReceiveNow() })
        menu.addItem(menuItem("Toggle Timer", key: "") { self.mainVC?.harnessSetTimer(!ctx.settings.settings.llm.autoRun) })
        let progress = NSMenuItem(title: "Timer off", action: nil, keyEquivalent: "")
        menu.insertItem(progress, at: 0)
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            let state = ctx.loop.lastRunError ?? (ctx.loop.isSyncing ? "Syncing" : ctx.loop.running ? "Processing mail" :
                ctx.loop.nextRunDate.map { "Next run in \(max(0, Int($0.timeIntervalSinceNow))) s" } ?? "Timer off")
            progress.title = String(state.prefix(100))
            self.statusItem.button?.toolTip = state
        }
        menu.addItem(menuItem("Run now", key: "r", mods: .command) { ctx.loop.runNow() })
        menu.addItem(menuItem("Stop", key: ".", mods: .command) { [weak self] in self?.mainVC?.stopAction() })
        menu.addItem(menuItem("Finish & stop", key: ".", mods: [.command, .option]) { [weak self] in self?.mainVC?.finishStopAction() })
        menu.addItem(.separator())
        menu.addItem(menuItem("Agent chat…", key: "l", mods: .command) { self.showChat() })
        menu.addItem(menuItem("Log…", key: "") { self.showLog() })
        menu.addItem(menuItem("Learn from current mailbox", key: "") {
            guard let acc = ctx.settings.settings.accounts.first(where: { $0.id == self.mainVC?.selectedAccountID }) ?? ctx.settings.settings.accounts.first else { return }
            if (try? ctx.tasks.enqueueLearnExisting(accountID: acc.id)) != nil {
                ctx.loop.runAuxiliary()
            }
        })
        menu.addItem(menuItem("Daily report now", key: "") {
            _ = try? ctx.tasks.enqueueDailyReport(force: true)
            ctx.loop.runAuxiliary()
        })
        menu.addItem(.separator())
        menu.addItem(menuItem("Settings…", key: ",", mods: .command) { self.showSettings() })
        menu.addItem(menuItem("Quit", key: "q", mods: .command) { NSApp.terminate(nil) })
        statusItem.menu = menu
    }

    private func menuItem(_ title: String, key: String, mods: NSEvent.ModifierFlags = [],
                          action: @escaping () -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(menuAction(_:)), keyEquivalent: key)
        item.target = self
        item.keyEquivalentModifierMask = mods
        item.tag = menuActions.count
        menuActions.append(action)
        return item
    }

    @objc private func menuAction(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < menuActions.count else { return }
        menuActions[sender.tag]()
    }

    // MARK: Main menu (carries the key equivalents: ⌘R, ⌘., ⌥⌘., ⌘L, ⌘,)

    private var mainMenuActions: [() -> Void] = []

    private func buildMainMenu() {
        guard let ctx else { return }
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        appMenu.addItem(withTitle: "Quit MacEmailAgent",
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let agentItem = NSMenuItem()
        agentItem.title = "Agent"
        mainMenu.addItem(agentItem)
        let mailItem = NSMenuItem()
        mailItem.title = "Mail"
        mainMenu.insertItem(mailItem, at: mainMenu.index(of: agentItem))
        let mailMenu = NSMenu(title: "Mail")
        mailItem.submenu = mailMenu
        addMenu(mailMenu, "Sync", "r", [.shift, .command]) { self.mainVC?.harnessReceiveNow() }
        addMenu(mailMenu, "New Message…", "n", .command) { self.showCompose() }
        addMenu(mailMenu, "Empty Trash…", "\u{7F}", .command) { self.emptyTrash() }
        let agentMenu = NSMenu(title: "Agent")
        agentItem.submenu = agentMenu
        addMenu(agentMenu, "Run now", "r", .command) { ctx.loop.runNow() }
        addMenu(agentMenu, "Stop", ".", .command) { [weak self] in self?.mainVC?.stopAction() }
        addMenu(agentMenu, "Finish & stop", ".", [.command, .option]) { [weak self] in self?.mainVC?.finishStopAction() }
        agentMenu.addItem(.separator())
        addMenu(agentMenu, "Agent chat…", "l", .command) { self.showChat() }
        addMenu(agentMenu, "Log…", "l", [.command, .shift]) { self.showLog() }
        addMenu(agentMenu, "Learn from current mailbox", "") {
            guard let acc = ctx.settings.settings.accounts.first(where: { $0.id == self.mainVC?.selectedAccountID }) ?? ctx.settings.settings.accounts.first else { return }
            _ = try? ctx.tasks.enqueueLearnExisting(accountID: acc.id)
            ctx.loop.runAuxiliary()
        }
        addMenu(agentMenu, "Daily report now", "") {
            _ = try? ctx.tasks.enqueueDailyReport(force: true)
            ctx.loop.runAuxiliary()
        }
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(mainMenuAction(_:)), keyEquivalent: ",")
        settingsItem.keyEquivalentModifierMask = .command
        settingsItem.target = self
        settingsItem.tag = mainMenuActions.count
        mainMenuActions.append { self.showSettings() }
        // Key equivalents only fire inside submenus — Settings belongs in the
        // app menu, not at the menu-bar level.
        appMenu.addItem(.separator())
        appMenu.addItem(settingsItem)
        NSApp.mainMenu = mainMenu
    }

    private func addMenu(_ menu: NSMenu, _ title: String, _ key: String,
                         _ mods: NSEvent.ModifierFlags = [], _ action: @escaping () -> Void) {
        let item = NSMenuItem(title: title, action: #selector(mainMenuAction(_:)), keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.target = self
        item.tag = mainMenuActions.count
        mainMenuActions.append(action)
        menu.addItem(item)
    }

    @objc private func mainMenuAction(_ sender: NSMenuItem) {
        guard sender.tag >= 0, sender.tag < mainMenuActions.count else { return }
        mainMenuActions[sender.tag]()
    }
}
