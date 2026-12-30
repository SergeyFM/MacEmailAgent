// LogPanelView.swift — the log as a bottom panel of the message column
// (SPEC §9, UI rework 2026-12-14): rolling log with category + level
// filters, auto-scroll and live refresh. Lifted from the old log window;
// MainViewController stacks it last in the middle column, so with the chat
// panel open the column shows three panels and the log is always the
// bottom one. Polls LogStore.entries while the panel is open.

import AppKit

final class LogPanelView: NSView {
    let ctx: AppContext
    /// Invoked by the header X — MainViewController detaches the panel.
    var onClose: (() -> Void)?

    private var table: NSTableView!
    /// Column titles, for the MEA_TEXTDUMP test hook.
    var columnTitles: [String] { table.tableColumns.map { $0.title } }
    private var logScroll: NSScrollView!
    private var categoryPopup: NSPopUpButton!
    private var levelPopup: NSPopUpButton!
    private var autoScrollCheck: NSButton!
    private var infoLabel: NSTextField!
    private var entries: [LogStore.Entry] = []
    private var refreshTimer: Timer?
    private var layoutSaveTimer: Timer?
    private var layoutSaveSuppressedUntil = Date()

    init(ctx: AppContext) {
        self.ctx = ctx
        super.init(frame: .zero)
        buildUI()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    private let search = NSSearchField()

    private func buildUI() {
        translatesAutoresizingMaskIntoConstraints = false

        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)

        let title = FinderButton(file: ctx.log.logFileURL, label: "Log")
        title.font = .boldSystemFont(ofSize: 12)
        title.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(title)

        let closeX = NSButton()
        closeX.bezelStyle = .rounded
        closeX.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close log")
        closeX.isBordered = false
        closeX.target = self
        closeX.action = #selector(closePressed)
        closeX.toolTip = "Close the log panel"
        closeX.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(closeX)

        // Filter bar.
        categoryPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        categoryPopup.target = self
        categoryPopup.action = #selector(filterChanged)
        categoryPopup.toolTip = "Filter by category"
        levelPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        levelPopup.target = self
        levelPopup.action = #selector(filterChanged)
        levelPopup.toolTip = "Filter by level"
        autoScrollCheck = NSButton(checkboxWithTitle: "Auto-scroll", target: self, action: #selector(autoScrolled))
        autoScrollCheck.state = .on
        autoScrollCheck.toolTip = "Keep the view pinned to the newest entry"
        let reloadButton = NSButton(title: "Reload", target: self, action: #selector(reload))
        reloadButton.bezelStyle = .rounded
        reloadButton.toolTip = "Reload the log now"
        infoLabel = NSTextField(labelWithString: "")
        infoLabel.font = .systemFont(ofSize: 11)
        infoLabel.textColor = .secondaryLabelColor

        search.placeholderString = "Search log"
        search.target = self
        search.action = #selector(filterChanged)
        search.sendsSearchStringImmediately = true
        search.widthAnchor.constraint(greaterThanOrEqualToConstant: 90).isActive = true
        header.addSubview(autoScrollCheck)
        header.addSubview(infoLabel)
        for control in [autoScrollCheck!, infoLabel!] as [NSView] {
            control.translatesAutoresizingMaskIntoConstraints = false
        }
        infoLabel.lineBreakMode = .byTruncatingTail
        infoLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        reloadButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Reload")
        reloadButton.imagePosition = .imageOnly
        for popup in [categoryPopup!, levelPopup!] {
            popup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let bar = NSStackView(views: [categoryPopup, levelPopup, search, reloadButton])
        bar.orientation = .horizontal
        bar.spacing = 8
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)

        table = NSTableView()
        table.dataSource = self
        table.delegate = self
        table.rowHeight = 20
        table.usesAlternatingRowBackgroundColors = true
        // Message column stretches to the panel width (same recipe as the
        // message list table) instead of leaving a dead strip on the right.
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        // The table is a scroll-view documentView: without .width it keeps
        // its initial frame and the columns never stretch when the panel
        // widens (the "narrow log" bug, v0.13.3).
        table.autoresizingMask = [.width]
        for (id, title, width) in [("time", "Time", 150), ("category", "Cat", 80),
                                   ("level", "Level", 60), ("message", "Message", 560)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = title
            c.width = CGFloat(width)
            if id == "message" { c.minWidth = 120 }
            table.addTableColumn(c)
        }
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        logScroll = scroll
        // Pin the documentView width to the clip view so the Message column
        // stretches with the panel instead of freezing at its initial width.
        table.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
        applySavedTableLayout()
        addSubview(scroll)

        NSLayoutConstraint.activate([
            autoScrollCheck.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            autoScrollCheck.trailingAnchor.constraint(equalTo: closeX.leadingAnchor, constant: -8),
            infoLabel.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 8),
            infoLabel.trailingAnchor.constraint(lessThanOrEqualTo: autoScrollCheck.leadingAnchor, constant: -6),
            infoLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 12),
            title.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            closeX.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -6),
            closeX.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            header.heightAnchor.constraint(equalToConstant: 28),

            bar.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),

            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        refresh()
    }

    @objc private func closePressed() { onClose?() }

    /// Start/stop the 2 s store poller (MainViewController calls this when
    /// the panel is attached to / detached from the middle column).
    func setPolling(_ on: Bool) {
        refreshTimer?.invalidate()
        refreshTimer = nil
        guard on else { return }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(refreshTimer!, forMode: .common)
        if autoScrollCheck.state == .on, !entries.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.scrollToBottom()
            }
        }
    }

    @objc private func filterChanged() { refresh() }
    @objc private func autoScrolled() { refresh() }
    @objc private func reload() { refresh() }

    /// Scroll the table to its last row via the clip view directly —
    /// rect(ofRow:) conversions are unreliable before first layout.
    private func scrollToBottom() {
        guard let scroll = logScroll, let doc = scroll.documentView else { return }
        let clipH = scroll.contentView.bounds.height
        let totalH = doc.bounds.height
        guard totalH > clipH else { return }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: totalH - clipH))
    }

    func refresh() {
        var all = ctx.log.entries(limit: 5000)
        let cat = categoryPopup.titleOfSelectedItem ?? "All"
        let lvl = levelPopup.titleOfSelectedItem ?? "All"
        if cat != "All" { all = all.filter { $0.category == cat } }
        if lvl != "All" {
            let want = lvl.lowercased()
            all = all.filter { $0.level == want }
        }
        if !search.stringValue.isEmpty { all = all.filter { $0.message.localizedCaseInsensitiveContains(search.stringValue) } }
        entries = all
        // Rebuild filter popups only when the option set changed.
        let cats = Set(ctx.log.entries(limit: 5000).map { $0.category }).sorted()
        if categoryPopup.numberOfItems != cats.count + 1 {
            let selected = categoryPopup.titleOfSelectedItem
            categoryPopup.menu?.removeAllItems()
            categoryPopup.addItem(withTitle: "All")
            categoryPopup.addItems(withTitles: cats)
            if let selected, cats.contains(selected) {
                categoryPopup.selectItem(withTitle: selected)
            }
        }
        if levelPopup.numberOfItems != 5 {
            levelPopup.menu?.removeAllItems()
            levelPopup.addItem(withTitle: "All")
            levelPopup.addItems(withTitles: ["debug", "info", "warn", "error"])
        }
        table.reloadData()
        infoLabel.stringValue = "\(entries.count) shown · \(ctx.log.displaySize)"
        if autoScrollCheck.state == .on, !entries.isEmpty {
            scrollToBottom()
        }
    }
}

extension LogPanelView: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    // Column order & widths persist like every other table (v0.15.0).
    private func applySavedTableLayout() {
        table.applyTableLayout(key: "log", ctx.settings.settings.uiLayout.tables["log"])
        // Mute the save around a restore: the width assignments fire
        // columnDidResize and would otherwise save transient values.
        layoutSaveSuppressedUntil = Date().addingTimeInterval(1.5)
    }

    func tableViewColumnDidMove(_ notification: Notification) { scheduleLayoutSave() }
    func tableViewColumnDidResize(_ notification: Notification) { scheduleLayoutSave() }

    private func scheduleLayoutSave() {
        guard Date() >= layoutSaveSuppressedUntil else { return }
        layoutSaveTimer?.invalidate()
        layoutSaveTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.table.tableLayoutSave(key: "log", into: self.ctx.settings)
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < entries.count else { return nil }
        let e = entries[row]
        let key = tableColumn?.identifier.rawValue ?? ""
        let value: String
        switch key {
        case "time": value = String(e.timestamp.suffix(17))   // HH:mm:ss.SSS+ZZZZ
        case "category": value = e.category
        case "level": value = "\(e.level)"
        default: value = e.message
        }
        let id = NSUserInterfaceItemIdentifier("logCell-\(key)")
        let cell = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? {
            let c = NSTableCellView()
            c.identifier = id
            let tf = NSTextField(labelWithString: "")
            tf.font = .systemFont(ofSize: 11)
            tf.lineBreakMode = .byTruncatingTail
            tf.translatesAutoresizingMaskIntoConstraints = false
            c.addSubview(tf)
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 4),
                tf.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -4),
                tf.centerYAnchor.constraint(equalTo: c.centerYAnchor),
            ])
            c.textField = tf
            return c
        }()
        cell.textField?.stringValue = value
        return cell
    }
}
extension LogStore {
    var displaySize: String {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: logFileURL.path)
            guard let size = attributes[.size] as? NSNumber else { return "Size unavailable" }
            return ByteCountFormatter.string(fromByteCount: size.int64Value, countStyle: .binary)
        } catch CocoaError.fileReadNoSuchFile {
            return "0 bytes"
        } catch {
            return "Size unavailable"
        }
    }
}

final class FinderButton: NSButton {
    private let file: URL

    init(file: URL, label: String? = nil) {
        self.file = file
        super.init(frame: .zero)
        title = label ?? (file.path as NSString).abbreviatingWithTildeInPath
        image = NSImage(systemSymbolName: "folder", accessibilityDescription: "Show in Finder")
        imagePosition = .imageLeading
        isBordered = false
        alignment = .left
        lineBreakMode = .byTruncatingMiddle
        contentTintColor = .linkColor
        toolTip = "Show in Finder\n" + file.path
        setAccessibilityLabel("Show " + file.lastPathComponent + " in Finder")
        target = self
        action = #selector(reveal)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func reveal() {
        let workspace = NSWorkspace.shared
        if FileManager.default.fileExists(atPath: file.path) {
            workspace.activateFileViewerSelecting([file])
        } else {
            workspace.open(file.deletingLastPathComponent())
        }
    }
}
