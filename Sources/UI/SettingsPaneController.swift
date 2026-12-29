// SettingsPaneController.swift — the Settings pane (SPEC §10, ForgetfulChat
// blueprint): replaces the whole app window (UI rework 2026-12-14). Header with
// X (save/discard prompt when dirty) + Import/Export/Save; sidebar sections;
// draft → validate → save with validation issues shown live; accounts, LLM &
// agent (timer on/off), prompts, notifications & Telegram, logging,
// classification. MainViewController hosts `view`.

import AppKit

final class SettingsPaneController: NSViewController {
    let ctx: AppContext
    /// Invoked by the header X (after the save/discard prompt when dirty).
    var onClose: (() -> Void)?
    var onInspect: ((LearningInspector.Agent) -> Void)?
    private weak var compactButton: NSButton?
    private weak var compactionLabel: NSTextField?
    private var compacting = false

    enum Section: Int, CaseIterable {
        case accounts, llm, classification, prompts, notifications, telegram, guardrails, logging
        var title: String {
            ["Mailboxes", "Local models", "Sorting & learning", "Agents", "Alerts & reports", "Telegram", "Privacy filters", "Activity log"][rawValue]
        }
        var symbol: String {
            ["envelope", "cpu", "tray.full", "person.3", "bell", "paperplane", "hand.raised", "list.bullet.rectangle"][rawValue]
        }
        var summary: String {
            ["Connect an account and choose its folders. MacEmailAgent does not send email.",
             "Choose one model for sorting, learning and chat. Mail stays on this Mac.",
             "Choose when the assistant runs and how it uses past decisions.",
             "Statistics cover all saved accounts. Hover over a number for details.",
             "Choose desktop alerts and schedule a summary of new mail, spam and mail needing attention.",
             "Connect a bot to receive alerts and scheduled reports in a chat.",
             "Filter sensitive details and suspicious instructions before local analysis. Original mail is unchanged.",
             "Choose which events appear in the log and how much history to keep."][rawValue]
        }
    }

    private var models: [String] = []
    private var chats: [(String,String)] = []
    private var generation = UUID()
    private var activeIndex: Int { draft.llm.profiles.firstIndex { $0.id == draft.llm.activeProfileID } ?? 0 }
    private var draft = AppSettings.default
    private var baseline = AppSettings.default
    private var testedFolders: [String: [String]] = [:]
    private var section: Section = .accounts
    private var sectionTable: NSTableView!
    private var contentStack: NSStackView!
    private var contentScrollRef: NSScrollView?
    private var issueLabel: NSTextField!
    private var saveButtonRef: NSButton!
    private var selectedAccountIndex = 0
    /// Retains the target/action bridges used by fields and steppers.
    private var bindings: [NSObject] = []

    init(ctx: AppContext) {
        self.ctx = ctx
        self.draft = ctx.settings.settings
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - UI construction

    /// The settings pane replaces the whole app window (UI rework
    /// 2026-12-14): header with X + Save, sidebar + content split, status
    /// line. MainViewController hosts `view` and hides it again on close.
    override func loadView() {
        let root = NSView()
        // Opaque — the pane replaces the mail panes visually; without a
        // background the message-column chrome shows through from behind.
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        self.view = root

        // Header: title + Import/Export/Close/Save. Close asks about unsaved
        // changes (the old X logic, UI rework 2026-12-14; renamed 2026-12-15).
        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(header)
        let title = NSTextField(labelWithString: "Settings")
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(title)
        let importButton = bottomButton("Import…", #selector(importSettings))
        importButton.toolTip = "Import settings from a JSON file"
        let exportButton = bottomButton("Export…", #selector(exportSettings))
        exportButton.toolTip = "Export settings to a JSON file"
        let cancelButton = bottomButton("Close", #selector(cancelPressed))
        cancelButton.toolTip = "Close settings (asks about unsaved changes)"
        let saveButton = bottomButton("Save", #selector(save))
        saveButton.keyEquivalent = "\r"
        saveButton.toolTip = "Save changes"
        saveButtonRef = saveButton
        let headerStack = NSStackView(views: [importButton, exportButton, cancelButton, saveButton])
        headerStack.orientation = .horizontal
        headerStack.spacing = 8
        headerStack.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(headerStack)

        // Sidebar.
        let left = NSView()
        sectionTable = NSTableView()
        sectionTable.dataSource = self
        sectionTable.delegate = self
        sectionTable.rowHeight = 34
        sectionTable.style = .sourceList
        sectionTable.headerView = nil
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("section"))
        col.title = "Settings"
        sectionTable.addTableColumn(col)
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = sectionTable
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        left.addSubview(scroll)

        // Content + status line.
        let right = NSView()
        contentStack = FlippedStack()
        contentStack.orientation = .vertical
        contentStack.alignment = .leading
        contentStack.spacing = 10
        contentStack.edgeInsets = NSEdgeInsets(top: 21, left: 24, bottom: 22, right: 24)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        let contentScroll = NSScrollView()
        contentScroll.translatesAutoresizingMaskIntoConstraints = false
        contentScroll.documentView = contentStack
        contentScroll.drawsBackground = false
        contentScroll.hasVerticalScroller = true
        contentScroll.autohidesScrollers = true
        contentScrollRef = contentScroll
        right.addSubview(contentScroll)

        issueLabel = NSTextField(labelWithString: "")
        issueLabel.translatesAutoresizingMaskIntoConstraints = false
        issueLabel.textColor = .systemRed
        issueLabel.font = .systemFont(ofSize: 12)
        issueLabel.lineBreakMode = .byTruncatingTail
        root.addSubview(issueLabel)

        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(split)
        let leftMin = left.widthAnchor.constraint(equalToConstant: 195)
        leftMin.priority = .defaultHigh
        split.addArrangedSubview(left)
        split.addArrangedSubview(right)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 52),
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 20),
            title.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            headerStack.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -12),
            headerStack.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            split.topAnchor.constraint(equalTo: header.bottomAnchor),
            split.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            split.bottomAnchor.constraint(equalTo: root.bottomAnchor),

            // Minimums only — equality widths fought the divider drag.
            scroll.topAnchor.constraint(equalTo: left.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: left.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: left.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: left.bottomAnchor),
            leftMin,

            contentScroll.topAnchor.constraint(equalTo: right.topAnchor),
            contentScroll.leadingAnchor.constraint(equalTo: right.leadingAnchor),
            contentScroll.trailingAnchor.constraint(equalTo: right.trailingAnchor),
            contentScroll.bottomAnchor.constraint(equalTo: issueLabel.topAnchor, constant: -8),
            contentStack.widthAnchor.constraint(equalTo: contentScroll.widthAnchor),

            issueLabel.leadingAnchor.constraint(equalTo: right.leadingAnchor, constant: 24),
            issueLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            issueLabel.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
        ])
        reloadDraft()
        refreshSaveState()
        // Harness hook: MEA_SETTINGS_SECTION=1 opens a section without a click.
        if let name = ProcessInfo.processInfo.environment["MEA_SETTINGS_SECTION"],
           let s = Section(rawValue: Int(name) ?? -1), s != section {
            section = s
            sectionTable.selectRowIndexes(IndexSet(integer: s.rawValue), byExtendingSelection: false)
            rebuildSection()
        }
    }

    /// Flipped document stack so "scroll to top" is scroll(to: .zero) —
    /// without it the outer scroll keeps a stale offset between sections
    /// (the blank band above the LLM & Agent heading).
    private final class FlippedStack: NSStackView {
        override var isFlipped: Bool { true }
    }

    private func bottomButton(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        return b
    }

    private func normalizeProfiles() {
        if draft.llm.profiles.isEmpty {
            draft.llm.profiles = [draft.llm.activeProfile]
            draft.llm.activeProfileID = draft.llm.profiles[0].id
        }
    }

    func reloadDraft() {
        draft = ctx.settings.settings
        normalizeProfiles()
        baseline = draft
        selectedAccountIndex = 0
        models = []
        chats = []
        testedFolders.removeAll()
        sectionTable.reloadData()
        sectionTable.selectRowIndexes([section.rawValue], byExtendingSelection: false)
        rebuildSection()
    }

    private func rebuildSection() {
        contentStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        bindings.removeAll()
        generation = UUID()
        popupRows.removeAll()
        promptCommits.removeAll()
        metrics.removeAll()
        let title = NSTextField(labelWithString: section.title)
        title.font = .systemFont(ofSize: 23, weight: .bold)
        contentStack.addArrangedSubview(title)
        hint(section.summary)
        switch section {
        case .accounts: buildAccountsSection()
        case .llm: buildLLMSection()
        case .prompts: buildPromptsSection()
        case .notifications: buildNotificationsSection()
        case .telegram: buildTelegram()
        case .logging: buildLoggingSection()
        case .classification: buildClassificationSection()
        case .guardrails: buildGuardrailsSection()
        }
        groupRows()
        updateIssues()
        // Never inherit the previous section's scroll offset.
        contentScrollRef?.contentView.scroll(to: .zero)
    }

    private func updateIssues() {
        refreshSaveState()
    }

    // MARK: - Form helpers

    private func hint(_ text: String) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.preferredMaxLayoutWidth = 500
        contentStack.addArrangedSubview(label)
    }

    private func groupRows() {
        let rows = contentStack.arrangedSubviews.dropFirst(2)
        rows.forEach { $0.removeFromSuperview() }
        var card: NSStackView?
        for row in rows {
            if row.identifier?.rawValue == "heading" || card == nil {
                let box = NSStackView()
                box.orientation = .vertical
                box.alignment = .leading
                box.spacing = 10
                box.edgeInsets = NSEdgeInsets(top: 15, left: 18, bottom: 15, right: 18)
                box.wantsLayer = true
                box.layer?.cornerRadius = 12
                box.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
                box.layer?.borderWidth = 0.6
                box.layer?.borderColor = NSColor.separatorColor.cgColor
                contentStack.addArrangedSubview(box)
                box.widthAnchor.constraint(equalTo: contentStack.widthAnchor, constant: -48).isActive = true
                card = box
            }
            guard let box = card else { continue }
            box.addArrangedSubview(row)
            if row.identifier?.rawValue == "statistics" || row is NSScrollView || row is NSTextField && row.identifier == nil {
                row.widthAnchor.constraint(equalTo: box.widthAnchor, constant: -36).isActive = true
            }
        }
    }

    private func sectionLabel(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: 14, weight: .semibold)
        l.identifier = NSUserInterfaceItemIdentifier("heading")
        return l
    }

    private final class Bridge: NSObject {
        weak var owner: SettingsPaneController?
        init(_ owner: SettingsPaneController) { self.owner = owner; super.init() }
        var stringAction: ((String) -> Void)?
        var boolAction: ((Bool) -> Void)?
        var doubleAction: ((Double) -> Void)?
        weak var syncField: NSTextField?
        weak var stepper: NSStepper?
        @objc func runString(_ sender: NSTextField) { stringAction?(sender.stringValue); owner?.refreshSaveState() }
        @objc func runBool(_ sender: NSButton) { boolAction?(sender.state == .on); owner?.refreshSaveState() }
        @objc func runDouble(_ sender: NSTextField) {
            guard let stepper else { return }
            if let value = Int(sender.stringValue) {
                stepper.doubleValue = min(stepper.maxValue, max(stepper.minValue, Double(value)))
            }
            runStepper(stepper)
        }
        @objc func runStepper(_ sender: NSStepper) {
            syncField?.stringValue = String(Int(sender.doubleValue))
            doubleAction?(sender.doubleValue); owner?.refreshSaveState()
        }
    }

    /// Save is live only while the draft differs from the persisted settings
    /// (2026-12-15): a clean pane has nothing to save, and Cancel stops asking.
    private func refreshSaveState() {
        guard let b = saveButtonRef else { return }
        b.isEnabled = draft != baseline
        let issues = draft.validationIssues()
        status(issues.first ?? (b.isEnabled ? "Unsaved changes" : "Settings saved"), error: !issues.isEmpty)
    }

    private func labeledField(_ title: String, _ value: String, width: CGFloat = 320,
                              _ onChange: @escaping (String) -> Void) -> NSView {
        let bridge = Bridge(self); bridge.stringAction = onChange; bindings.append(bridge)
        let sensitive = !title.lowercased().contains("url") && ["password", "token", "secret", "api key"].contains { title.lowercased().contains($0) }
        let field: NSTextField = sensitive ? NSSecureTextField() : NSTextField()
        field.stringValue = value
        field.placeholderString = title
        field.setAccessibilityLabel(title)
        field.bezelStyle = .roundedBezel
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: width).isActive = true
        field.delegate = self
        field.target = bridge
        field.action = #selector(Bridge.runString(_:))
        return labeledRow(title, field)
    }

    private func labeledCheck(_ title: String, _ value: Bool, _ onChange: @escaping (Bool) -> Void) -> NSView {
        let bridge = Bridge(self); bridge.boolAction = onChange; bindings.append(bridge)
        let box = NSButton(checkboxWithTitle: title, target: bridge, action: #selector(Bridge.runBool(_:)))
        if title == "Allow Agent chat in this private chat" { commandToggle = box }
        if title == "Mirror Mac questions and replies to Telegram" { mirrorToggle = box }
        box.state = value ? .on : .off
        box.translatesAutoresizingMaskIntoConstraints = false
        // Empty label column keeps the checkbox aligned with other rows' controls.
        return labeledRow("", box)
    }

    private func labeledPopup(_ title: String, _ options: [String], _ selected: String,
                              _ onChange: @escaping (String) -> Void) -> NSView {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.addItems(withTitles: options)
        popup.setAccessibilityLabel(title)
        if options.contains(selected) { popup.selectItem(withTitle: selected) }
        let action: (NSPopUpButton) -> Void = { p in onChange(p.titleOfSelectedItem ?? selected) }
        popup.target = self
        popup.action = #selector(popupRowChanged(_:))
        popupRows[ObjectIdentifier(popup)] = action
        popup.translatesAutoresizingMaskIntoConstraints = false
        return labeledRow(title, popup)
    }

    private var popupRows: [ObjectIdentifier: (NSPopUpButton) -> Void] = [:]

    @objc private func popupRowChanged(_ sender: NSPopUpButton) {
        popupRows[ObjectIdentifier(sender)]?(sender)
        refreshSaveState()
    }

    private func labeledStepper(_ title: String, _ current: Int, min: Int, max: Int,
                                _ onChange: @escaping (Double) -> Void) -> NSView {
        let bridge = Bridge(self); bridge.doubleAction = onChange; bindings.append(bridge)
        let stepper = NSStepper()
        stepper.minValue = Double(min)
        stepper.maxValue = Double(max)
        stepper.doubleValue = Double(current)
        stepper.increment = 1
        bridge.stepper = stepper
        stepper.target = bridge
        stepper.action = #selector(Bridge.runStepper(_:))
        stepper.translatesAutoresizingMaskIntoConstraints = false
        let field = NSTextField(string: String(current))
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 64).isActive = true
        field.setAccessibilityLabel(title)
        field.delegate = self
        field.target = bridge
        field.action = #selector(Bridge.runDouble(_:))
        bridge.syncField = field   // keep the text field in sync when steppers move
        let row = NSStackView(views: [field, stepper])
        row.orientation = .horizontal
        row.spacing = 4
        return labeledRow(title, row)
    }

    private func labeledRow(_ title: String, _ control: NSView) -> NSView {
        let l = NSTextField(labelWithString: title)
        l.alignment = .left
        l.font = .systemFont(ofSize: 12)
        let row = NSStackView(views: [l, control])
        row.orientation = .horizontal
        row.spacing = 8
        l.widthAnchor.constraint(equalToConstant: 158).isActive = true
        l.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return row
    }

    // MARK: - Sections

    @objc private func mailboxColorChanged(_ sender: NSColorWell) {
        guard sender.window != nil, sender.tag == selectedAccountIndex,
              draft.accounts.indices.contains(sender.tag),
              let color = sender.color.usingColorSpace(.sRGB) else { return }
        draft.accounts[sender.tag].mailboxColor = String(format: "#%02X%02X%02X",
            Int((color.redComponent * 255).rounded()), Int((color.greenComponent * 255).rounded()),
            Int((color.blueComponent * 255).rounded()))
        refreshSaveState()
    }

    private func buildAccountsSection() {
        contentStack.addArrangedSubview(sectionLabel("Connected accounts"))
        let add = bottomButton("Add mailbox", #selector(addAccount))
        let remove = bottomButton("Remove…", #selector(removeAccount))
        remove.isEnabled = !draft.accounts.isEmpty
        if !draft.accounts.isEmpty {
            let names = draft.accounts.enumerated().map { "\($0.offset + 1)   \(accountLabel($0.element))" }
            contentStack.addArrangedSubview(labeledPopup("Mailbox", names, names[selectedAccountIndex]) { [weak self] value in
                guard let self, let idx = names.firstIndex(of: value) else { return }
                self.selectedAccountIndex = idx
                self.rebuildSection()
            })
        } else { hint("Add your first mailbox to start receiving mail.") }
        contentStack.addArrangedSubview(NSStackView(views: [add, remove]))
        guard draft.accounts.indices.contains(selectedAccountIndex) else { return }
        let idx = selectedAccountIndex
        let a = draft.accounts[idx]
        let well = NSColorWell(frame: NSRect(x: 0, y: 0, width: 60, height: 24))
        well.color = a.displayColor
        well.tag = idx
        well.target = self
        well.action = #selector(mailboxColorChanged(_:))
        well.setAccessibilityLabel("Mailbox color")
        well.widthAnchor.constraint(equalToConstant: 60).isActive = true
        well.heightAnchor.constraint(equalToConstant: 24).isActive = true
        contentStack.addArrangedSubview(labeledRow("Mailbox color", well))
        contentStack.addArrangedSubview(sectionLabel("Incoming mail"))
        contentStack.addArrangedSubview(labeledField("Email or username", a.username) { [weak self] v in self?.draft.accounts[idx].username = v })
        contentStack.addArrangedSubview(labeledField("Mail server", a.host) { [weak self] v in self?.draft.accounts[idx].host = v })
        contentStack.addArrangedSubview(labeledPopup("Protocol", ["IMAP", "POP3"], a.provider.uppercased()) { [weak self] v in
            guard let self else { return }
            self.draft.accounts[idx].provider = v.lowercased()
            self.draft.accounts[idx].port = v == "POP3" ? (a.useTLS ? 995 : 110) : (a.useTLS ? 993 : 143)
            self.testedFolders[a.id] = nil
            self.rebuildSection()
        })
        if a.provider == "pop3" { hint("POP3 downloads Inbox only. Folder moves and stars stay on this Mac.") }
        contentStack.addArrangedSubview(labeledStepper("Port", a.port, min: 1, max: 65535) { [weak self] in self?.draft.accounts[idx].port = Int($0) })
        contentStack.addArrangedSubview(labeledCheck("Use TLS for incoming mail", a.useTLS) { [weak self] in self?.draft.accounts[idx].useTLS = $0 })
        contentStack.addArrangedSubview(labeledPopup("Sign in with", ["Password", "OAuth2"], a.authMethod == "password" ? "Password" : "OAuth2") { [weak self] v in
            self?.draft.accounts[idx].authMethod = v.lowercased()
            self?.rebuildSection()
        })
        if a.authMethod == "password" {
            contentStack.addArrangedSubview(labeledField("Password", a.password) { [weak self] in self?.draft.accounts[idx].password = $0 })
            hint("Use your provider’s incoming server and app password if required.")
        } else {
            for (name, path) in [("Token URL", \AccountSettings.oauth2TokenURL), ("Client ID", \.oauth2ClientID), ("Client secret", \.oauth2ClientSecret), ("Refresh token", \.oauth2RefreshToken), ("Scope (optional)", \.oauth2Scope)] {
                contentStack.addArrangedSubview(labeledField(name, a[keyPath: path]) { [weak self] in self?.draft.accounts[idx][keyPath: path] = $0 })
            }
        }
        contentStack.addArrangedSubview(bottomButton("Test connection and find folders", #selector(testAccount)))
        contentStack.addArrangedSubview(sectionLabel("Folders and history"))
        contentStack.addArrangedSubview(labeledStepper("Initial Inbox messages", a.initialSyncLimit, min: 1, max: 100000) { [weak self] v in self?.draft.accounts[idx].initialSyncLimit = Int(v) })
        if a.provider == "imap" {
        let names = testedFolders[a.id] ?? ctx.sync.mailboxNames(accountID: a.id)
        if names.isEmpty {
            contentStack.addArrangedSubview(labeledField("Trash folder", a.trashFolderName) { [weak self] in self?.draft.accounts[idx].trashFolderName = $0 })
            contentStack.addArrangedSubview(labeledField("Spam folder (auto)", a.spamFolderName) { [weak self] in self?.draft.accounts[idx].spamFolderName = $0 })
        } else {
            let folders = names.filter { $0.uppercased() != "INBOX" }
            let trash = Array(Set(folders + [a.trashFolderName])).sorted()
            let junk = ["Auto"] + Array(Set(folders + [a.spamFolderName]).subtracting([""])).sorted()
            contentStack.addArrangedSubview(labeledPopup("Trash folder", trash, a.trashFolderName) { [weak self] in self?.draft.accounts[idx].trashFolderName = $0 })
            contentStack.addArrangedSubview(labeledPopup("Spam folder", junk, a.spamFolderName.isEmpty ? "Auto" : a.spamFolderName) { [weak self] in self?.draft.accounts[idx].spamFolderName = $0 == "Auto" ? "" : $0 })
        }
        let sent = Array(Set(names.filter { $0.uppercased() != "INBOX" } + [a.sentFolderName])).sorted()
        if names.isEmpty {
            contentStack.addArrangedSubview(labeledField("Sent folder", a.sentFolderName) { [weak self] in self?.draft.accounts[idx].sentFolderName = $0 })
        } else {
            contentStack.addArrangedSubview(labeledPopup("Sent folder", sent, a.sentFolderName) { [weak self] in self?.draft.accounts[idx].sentFolderName = $0 })
        }
        }
        contentStack.addArrangedSubview(sectionLabel("Certificate verification"))
        hint("This exception applies to every account. Leave it off unless you understand the risk of interception.")
        contentStack.addArrangedSubview(labeledCheck("Allow invalid certificates for all accounts", draft.tlsIgnoreCertErrors) { [weak self] in self?.draft.tlsIgnoreCertErrors = $0 })
    }

    @objc private func testAccount() {
        view.window?.makeFirstResponder(nil)
        guard draft.accounts.indices.contains(selectedAccountIndex) else { return }
        let account = draft.accounts[selectedAccountIndex]
        let ticket = generation
        guard !account.host.isEmpty, !account.username.isEmpty else { issueLabel.stringValue = "Enter host and username first."; return }
        let scratch = SettingsStore(probe: draft)
        let sync = SyncEngine(store: ctx.store, settings: scratch, log: ctx.log, oauth: OAuthService(log: ctx.log))
        status("Connecting to \(account.host)…")
        ctx.jobs.run { [self] in
            do {
                try Task.checkCancellation()
                let folders = try await withTaskCancellationHandler {
                    let client = try await sync.client(for: account)
                    return try await client.listMailboxes()
                } onCancel: { Task { await sync.disconnect() } }
                await sync.disconnect()
                guard ticket == generation, draft.accounts[selectedAccountIndex] == account else { return }
                testedFolders[account.id] = folders.filter { !$0.attributes.contains("\\Noselect") }.map { $0.name }
                rebuildSection()
                issueLabel.textColor = .systemGreen
                issueLabel.stringValue = "\(account.username) connected · \(folders.count) folders"
            } catch {
                await sync.disconnect()
                guard ticket == generation else { return }
                issueLabel.textColor = .systemRed
                issueLabel.stringValue = "\(account.host) connection failed · \(error)"
            }
        }
    }

    @objc private func testModel() {
        view.window?.makeFirstResponder(nil)
        let profile = draft.llm.activeProfile
        let ticket = generation
        guard !profile.model.isEmpty else { status("Choose a model to test.", error: true); return }
        issueLabel.stringValue = "Testing \(profile.model)…"
        ctx.jobs.run { [self] in
            do {
                try Task.checkCancellation()
                let response = try await ctx.llm.complete(messages: [LLMMessage(role: "user", content: "Reply with OK.")], profile: profile)
                guard ticket == generation, draft.llm.activeProfile == profile else { return }
                guard !response.text.isEmpty else { throw AgentLoop.AgentError.simple("Empty model response") }
                issueLabel.textColor = .systemGreen
                issueLabel.stringValue = "\(profile.model) responded"
            } catch {
                guard ticket == generation else { return }
                issueLabel.textColor = .systemRed
                issueLabel.stringValue = "Model test failed · \(error)"
            }
        }
    }

    private func buildLLMSection() {
        contentStack.addArrangedSubview(sectionLabel("Saved models"))
        let i = activeIndex
        let prof = draft.llm.profiles[i]
        let names = draft.llm.profiles.enumerated().map { "\($0.offset + 1)   \($0.element.name)" }
        contentStack.addArrangedSubview(labeledPopup("Active profile", names, names[i]) { [weak self] value in
            guard let self, let idx = names.firstIndex(of: value) else { return }
            self.draft.llm.activeProfileID = self.draft.llm.profiles[idx].id
            self.models = []
            self.rebuildSection()
        })
        let remove = bottomButton("Remove profile", #selector(removeLLMProfile))
        remove.isEnabled = names.count > 1
        contentStack.addArrangedSubview(NSStackView(views: [bottomButton("Add model", #selector(addLLMProfile)), remove]))
        contentStack.addArrangedSubview(sectionLabel("Model connection"))
        contentStack.addArrangedSubview(labeledField("Profile name", prof.name) { [weak self] in self?.draft.llm.profiles[i].name = $0 })
        contentStack.addArrangedSubview(labeledField("Server URL", prof.baseURL) { [weak self] in self?.draft.llm.profiles[i].baseURL = $0 })
        contentStack.addArrangedSubview(labeledField("API key (optional)", prof.apiKey) { [weak self] in self?.draft.llm.profiles[i].apiKey = $0 })
        let load = bottomButton(models.isEmpty ? "Find models" : "Refresh list", #selector(findModels))
        contentStack.addArrangedSubview(load)
        if !models.isEmpty {
            let placeholder = "Choose a model…"
            contentStack.addArrangedSubview(labeledPopup("Available models", [placeholder] + models, models.contains(prof.model) ? prof.model : placeholder) { [weak self] value in
                guard let self, self.models.contains(value), value != placeholder else { self?.status("Refresh the model list for this server."); return }
                if ["New model", "", self.draft.llm.profiles[i].model].contains(self.draft.llm.profiles[i].name) {
                    self.draft.llm.profiles[i].name = value
                }
                self.draft.llm.profiles[i].model = value
                self.rebuildSection()
            })
        }
        contentStack.addArrangedSubview(labeledField("Model ID", prof.model, width: 360) { [weak self] in self?.draft.llm.profiles[i].model = $0 })
        hint("Find models on your local server or enter an ID manually. Test sends a short sample without mail. Save makes this profile active.")
        let test = bottomButton("Test model", #selector(testModel))
        contentStack.addArrangedSubview(test)
        contentStack.addArrangedSubview(sectionLabel("Advanced"))
        contentStack.addArrangedSubview(labeledStepper("Chat tool limit", draft.llm.maxToolSteps, min: 1, max: 50) { [weak self] in self?.draft.llm.maxToolSteps = Int($0) })
        contentStack.addArrangedSubview(labeledStepper("Timeout in seconds", draft.llm.requestTimeoutSeconds, min: 5, max: 3600) { [weak self] in self?.draft.llm.requestTimeoutSeconds = Int($0) })
    }

    private func status(_ text: String, error: Bool = false) {
        issueLabel.stringValue = text
        issueLabel.toolTip = text
        issueLabel.textColor = error ? .systemRed : .secondaryLabelColor
    }

    @objc private func findModels() {
        view.window?.makeFirstResponder(nil)
        let profile = draft.llm.activeProfile
        let ticket = generation
        status("Looking for local models…")
        ctx.jobs.run { [self] in
            do {
                try Task.checkCancellation()
                let found = try await SetupDiscovery.models(profile)
                guard generation == ticket, draft.llm.activeProfile == profile else { return }
                models = found
                rebuildSection()
                status("\(found.count) models found. Choose one under Available models.")
            } catch { if ticket == generation { status(error.localizedDescription, error: true) } }
        }
    }

    private func buildSchedule() {
        contentStack.addArrangedSubview(sectionLabel("Automatic sorting"))
        contentStack.addArrangedSubview(labeledCheck("Check and sort mail on a timer", draft.llm.autoRun) { [weak self] v in self?.draft.llm.autoRun = v })
        contentStack.addArrangedSubview(labeledStepper("Interval in seconds", draft.llm.agentTickSeconds, min: 10, max: 600) { [weak self] v in self?.draft.llm.agentTickSeconds = Int(v) })
        // v0.25.4: the timer's launch state is a setting, not a habit.
        contentStack.addArrangedSubview(labeledPopup(
            "When the app opens", ["Off", "Last state"],
            draft.llm.timerStart == .last ? "Last state" : "Off") { [weak self] v in
            self?.draft.llm.timerStart = (v == "Last state") ? .last : .off
        })
    }

    @objc private func inspectAgent(_ button: NSButton) {
        if let agent = LearningInspector.Agent(rawValue: button.tag) { onInspect?(agent) }
    }

    private func compactionStatus() -> String {
        if compacting { return "Analyzing all saved learning examples…" }
        do { return try ctx.learning.lastCompaction()?.summary ?? "No analysis yet." }
        catch { return "Could not read the previous analysis." }
    }

    @objc private func compactLearning(_ button: NSButton) {
        guard !compacting else { return }
        compacting = true
        button.isEnabled = false
        compactionLabel?.stringValue = compactionStatus()
        let learning = ctx.learning
        Task { [weak self] in
            guard let jobs = self?.ctx.jobs else { return }
            let work = Task.detached(priority: .utility) { Result { try learning.compact() } }
            let id = jobs.register(work)
            let result = await work.value
            jobs.finish(id)
            guard let self else { return }
            self.compacting = false
            self.compactButton?.isEnabled = true
            switch result {
            case .success(let report):
                self.compactionLabel?.stringValue = report.summary
                self.refreshAgentStatistics()
            case .failure(let error): self.compactionLabel?.stringValue = "Analysis failed. \(error)"
            }
        }
    }

    private var metrics: [LearningInspector.Agent: [NSTextField]] = [:]
    private var statisticsRequest = UUID()

    private func statisticsRow(_ agent: LearningInspector.Agent, characters: Int) -> NSStackView {
        var items = agent == .assistant ? [
            ("Your messages", "Saved chat messages from you."),
            ("Assistant posts", "Saved replies and updates from the assistant."),
            ("Chat size", "Text of all saved chat messages, excluding database overhead.")
        ] : [
            ("Feedback", "All saved examples for this agent, excluding its own predictions."),
            ("Usable rules", "Current patterns eligible to match mail when personalization is on."),
            ("Mixed", "Current patterns with feedback on both sides, including withheld patterns."),
            ("Overrides", "Usable rules with a manual correction.")
        ]
        items.append(("Prompt chars", "Characters in the editable instructions below, including unsaved edits."))
        let row = NSStackView()
        row.identifier = NSUserInterfaceItemIdentifier("statistics")
        row.orientation = .horizontal
        row.distribution = .fillEqually
        row.spacing = 4
        metrics[agent] = items.enumerated().map { index, item in
            let value = NSTextField(labelWithString: index == items.count - 1 ? characters.formatted() : "…")
            value.identifier = NSUserInterfaceItemIdentifier(agent.name + "." + item.0)
            value.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
            value.toolTip = item.1
            value.setAccessibilityLabel(item.0)
            let label = NSTextField(labelWithString: item.0)
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            label.toolTip = item.1
            let tile = NSStackView(views: [value, label])
            tile.orientation = .vertical
            tile.alignment = .centerX
            tile.spacing = 2
            row.addArrangedSubview(tile)
            return value
        }
        return row
    }

    func refreshAgentStatistics() {
        guard !metrics.isEmpty else { return }
        let learning = ctx.learning
        let request = UUID()
        statisticsRequest = request
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { try learning.statistics() }.result
            guard let self, self.statisticsRequest == request else { return }
            for (agent, fields) in self.metrics {
                switch result {
                case .success(let stats):
                    let values: [String]
                    if agent == .assistant {
                        values = [stats.userMessages.formatted(), stats.assistantMessages.formatted(),
                                  ByteCountFormatter.string(fromByteCount: Int64(stats.chatBytes), countStyle: .file)]
                    } else {
                        let counts = stats.learning[agent == .spam ? .spam : .stars] ?? .init()
                        values = [counts.feedback, counts.eligible, counts.mixed, counts.corrected].map { $0.formatted() }
                        fields[2].textColor = counts.mixed > 0 ? .systemOrange : .labelColor
                    }
                    for (field, value) in zip(fields, values) { field.stringValue = value }
                case .failure(let error):
                    for field in fields.dropLast() {
                        field.stringValue = "—"
                        field.toolTip = error.localizedDescription
                    }
                }
            }
        }
    }

    private func buildPromptsSection() {
        contentStack.addArrangedSubview(sectionLabel("Learning compaction"))
        let run = NSButton(title: "Analyze and compact all learning", target: self, action: #selector(compactLearning(_:)))
        compactButton = run
        run.isEnabled = !compacting
        contentStack.addArrangedSubview(run)
        let status = NSTextField(wrappingLabelWithString: compactionStatus())
        status.font = .systemFont(ofSize: 12, weight: .medium)
        status.preferredMaxLayoutWidth = 500
        status.textColor = .secondaryLabelColor
        compactionLabel = status
        contentStack.addArrangedSubview(status)
        contentStack.addArrangedSubview(labeledCheck("Compact learning daily", draft.prompts.compactDaily) { [weak self] in self?.draft.prompts.compactDaily = $0 })
        let hours = (0..<24).map { String(format: "%02d:00", $0) }
        contentStack.addArrangedSubview(labeledPopup("Local time", hours, hours[draft.prompts.compactHour]) { [weak self] in
            self?.draft.prompts.compactHour = hours.firstIndex(of: $0) ?? 3
        })
        hint("Compares all saved feedback separately for each account and agent. Merges overlapping patterns and preserves manual rules, instructions and history. Automatic compaction and catch-up require the agent timer to be on. Manual analysis works anytime.")

        for (title, keyPath) in [
            ("Spam agent", \PromptSettings.spamPrompt),
            ("Stars agent", \PromptSettings.importancePrompt),
            ("Assistant agent", \PromptSettings.assistantPrompt),
        ] {
            contentStack.addArrangedSubview(sectionLabel(title))
            let agent: LearningInspector.Agent = keyPath == \PromptSettings.spamPrompt ? .spam :
                (keyPath == \PromptSettings.importancePrompt ? .stars : .assistant)
            let value = draft.prompts[keyPath: keyPath].replacingOccurrences(of: #"Reply with JSON:\s*\{"verdict":[^}]+\}\."#, with: "", options: .regularExpression)
            contentStack.addArrangedSubview(statisticsRow(agent, characters: value.count))
            switch keyPath {
            case \PromptSettings.spamPrompt:
                contentStack.addArrangedSubview(labeledCheck("Move detected spam automatically", draft.prompts.moveSpam) { [weak self] in self?.draft.prompts.moveSpam = $0 })
                contentStack.addArrangedSubview(labeledCheck("Use learned spam and legitimate mail patterns", draft.prompts.learnSpam) { [weak self] in self?.draft.prompts.learnSpam = $0 })
                contentStack.addArrangedSubview(labeledField("Usual mail languages", draft.prompts.usualLanguages) { [weak self] in self?.draft.prompts.usualLanguages = $0 })
                hint("Mail mainly in other languages is more likely to be spam. Check its purpose and your corrections before deciding. Language alone never decides.")
                hint("Turn off automatic moves to record recommendations in decision history. Spam takes priority over stars.")
            case \PromptSettings.importancePrompt:
                contentStack.addArrangedSubview(labeledCheck("Set Attention stars and send alerts automatically", draft.prompts.applyStars) { [weak self] in self?.draft.prompts.applyStars = $0 })
                contentStack.addArrangedSubview(labeledCheck("Use learned attention preferences", draft.prompts.learnStars) { [weak self] in self?.draft.prompts.learnStars = $0 })
                hint("Turn off automatic stars for recommendations only. Manual stars stay under your control.")
            default:
                contentStack.addArrangedSubview(labeledCheck("Use recent conversation for follow-up questions", draft.prompts.chatHistory) { [weak self] in self?.draft.prompts.chatHistory = $0 })
                contentStack.addArrangedSubview(labeledStepper("Briefing messages per folder", draft.prompts.briefingSize, min: 1, max: 12) { [weak self] in self?.draft.prompts.briefingSize = Int($0) })
                contentStack.addArrangedSubview(labeledPopup("Reply language", ["Match question", "English", "German", "Russian"], draft.prompts.replyLanguage) { [weak self] in self?.draft.prompts.replyLanguage = $0 })
                contentStack.addArrangedSubview(labeledCheck("Translate subjects outside usual languages in summaries", draft.prompts.translateSubjects) { [weak self] in self?.draft.prompts.translateSubjects = $0 })
                hint("Set the style and priorities for chat and summaries. Mail tools are read-only. Explicit commands remain available.")
            }
            let inspect = NSButton(title: "Inspect " + title + "…", target: self, action: #selector(inspectAgent(_:)))
            inspect.tag = agent.rawValue
            contentStack.addArrangedSubview(inspect)
            let tv = NSTextView()
            tv.string = value
            tv.isRichText = false
            tv.font = .systemFont(ofSize: 13)
            tv.textContainerInset = NSSize(width: 8, height: 8)
            tv.autoresizingMask = [.width]
            let scroll = NSScrollView()
            scroll.documentView = tv
            scroll.hasVerticalScroller = true
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.heightAnchor.constraint(equalToConstant: 102).isActive = true
            // v0.25.4: a bezel around each prompt field so it reads as one
            // editable box — bare textviews against the pane's background
            // left users guessing where the field started and ended.
            scroll.borderType = .bezelBorder
            scroll.drawsBackground = true
            scroll.backgroundColor = .textBackgroundColor
            let bridge = Bridge(self); bridge.stringAction = { [weak self] v in self?.draft.prompts[keyPath: keyPath] = v }
            bindings.append(bridge)
            tv.delegate = self
            promptCommits[agent] = (tv, keyPath, bridge)
            contentStack.addArrangedSubview(scroll)
        }
        refreshAgentStatistics()
    }

    private var promptCommits: [LearningInspector.Agent: (NSTextView, WritableKeyPath<PromptSettings, String>, Bridge)] = [:]

    private weak var commandToggle: NSButton?
    private weak var mirrorToggle: NSButton?

    private func disableMirroring() {
        draft.notifications.telegramMirrorChat = nil
        mirrorToggle?.state = .off
        mirrorToggle?.isEnabled = false
    }

    private func buildTelegram() {
        let n = draft.notifications
        contentStack.addArrangedSubview(sectionLabel("1   Create a bot"))
        hint("Open @BotFather in Telegram, send /newbot and follow the prompts. Paste the token here. Keep it private.")
        contentStack.addArrangedSubview(bottomButton("Open BotFather ↗", #selector(openBotFather)))
        contentStack.addArrangedSubview(labeledField("Bot token", n.telegramBotToken) { [weak self] in self?.draft.notifications.telegramBotToken = $0 })
        contentStack.addArrangedSubview(sectionLabel("2   Choose a conversation"))
        hint("Open your new bot in Telegram and tap Start. Then find recent chats or enter a chat ID manually. Finding chats sends no messages.")
        contentStack.addArrangedSubview(bottomButton("Verify bot and find chats", #selector(findChats)))
        if !chats.isEmpty {
            let options = chats.map { "\($0.1)  ·  \($0.0)" }
            contentStack.addArrangedSubview(labeledPopup("Recent chats", ["Choose a chat…"] + options, options.first(where: { $0.hasSuffix("·  " + n.telegramChatID) }) ?? "Choose a chat…") { [weak self] choice in
                guard let self, let i = options.firstIndex(of: choice), self.chats.indices.contains(i) else { self?.status("Verify the bot again to refresh chats."); return }
                self.disableMirroring()
                self.draft.notifications.telegramCommandsSince = nil
                self.draft.notifications.telegramChatID = self.chats[i].0
                self.rebuildSection()
            })
        }
        contentStack.addArrangedSubview(labeledField("Chat ID", n.telegramChatID) { [weak self] in self?.draft.notifications.telegramChatID = $0 })
        contentStack.addArrangedSubview(labeledCheck("Allow Agent chat in this private chat", n.telegramCommandsSince != nil) { [weak self] enabled in
            self?.draft.notifications.telegramCommandsSince = enabled ? Int64(Date().timeIntervalSince1970) : nil
            if enabled { self?.mirrorToggle?.isEnabled = true } else { self?.disableMirroring() }
        })
        contentStack.addArrangedSubview(labeledCheck("Mirror Mac questions and replies to Telegram", n.mirrorsChat) { [weak self] enabled in
            self?.draft.notifications.telegramMirrorChat = enabled
        })
        mirrorToggle?.isEnabled = n.telegramCommandsSince != nil
        hint("Mirroring shares new Mac exchanges and uses recent chat history for follow-up questions on both devices. Replies may include private email details.")
        hint("Allows this Telegram account to ask about mail, sync, run the agent, move spam and change stars. Replies can contain private mail. Send /help while the Mac app is running.")
        hint("Save with a token and chat ID to enable delivery. Clear both to disconnect. Attention alerts include account, message ID, sender, subject and reason. Connection and model alerts include only service status and account ID. Reports include dates, senders, subjects and Attention stars for new Inbox mail.")
        contentStack.addArrangedSubview(sectionLabel("Advanced"))
        contentStack.addArrangedSubview(labeledField("Telegram API URL", n.telegramBaseURL) { [weak self] in self?.draft.notifications.telegramBaseURL = $0 })
    }

    @objc private func openBotFather() { NSWorkspace.shared.open(URL(string: "https://t.me/BotFather")!) }

    @objc private func findChats() {
        view.window?.makeFirstResponder(nil)
        let n = draft.notifications
        let ticket = generation
        status("Checking Telegram…")
        ctx.jobs.run { [self] in
            do {
                try Task.checkCancellation()
                let (bot, found) = try await SetupDiscovery.telegram(n.telegramBotToken, base: n.telegramBaseURL)
                guard ticket == generation, n == draft.notifications else { return }
                chats = found
                rebuildSection()
                status(found.isEmpty ? "@\(bot) verified. Tap Start in Telegram and try again." : "@\(bot) verified. Choose a recent chat.")
            } catch { if ticket == generation { status(error.localizedDescription, error: true) } }
        }
    }

    private func buildNotificationsSection() {
        contentStack.addArrangedSubview(sectionLabel("macOS notifications"))
        contentStack.addArrangedSubview(labeledCheck("Enabled", draft.notifications.enabled) { [weak self] v in self?.draft.notifications.enabled = v })
        contentStack.addArrangedSubview(labeledCheck("Play sound", draft.notifications.playSound) { [weak self] v in self?.draft.notifications.playSound = v })
        contentStack.addArrangedSubview(sectionLabel("Scheduled summary"))
        contentStack.addArrangedSubview(labeledCheck("Send a summary when the agent runs", draft.notifications.dailyReportEnabled) { [weak self] v in self?.draft.notifications.dailyReportEnabled = v })
        contentStack.addArrangedSubview(labeledPopup("Frequency", ["Daily","Weekly"], draft.notifications.reportPeriod.capitalized) { [weak self] v in
            self?.draft.notifications.reportPeriod = v.lowercased()
            self?.rebuildSection()
        })
        if draft.notifications.reportPeriod == "weekly" {
            let days = Calendar.current.weekdaySymbols
            contentStack.addArrangedSubview(labeledPopup("Day", days, days[max(0,min(6,draft.notifications.weeklyDay-1))]) { [weak self] v in
                self?.draft.notifications.weeklyDay = (days.firstIndex(of: v) ?? 0) + 1
            })
        }
        let time = NSDatePicker()
        time.datePickerStyle = .textFieldAndStepper
        time.datePickerElements = .hourMinute
        time.dateValue = Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 1,
            hour: draft.notifications.dailyReportHour, minute: draft.notifications.dailyReportMinute)) ?? Date()
        time.target = self
        time.action = #selector(reportTimeChanged(_:))
        contentStack.addArrangedSubview(labeledRow("Report time (local)", time))
    }

    @objc private func reportTimeChanged(_ sender: NSDatePicker) {
        draft.notifications.dailyReportHour = Calendar.current.component(.hour, from: sender.dateValue)
        draft.notifications.dailyReportMinute = Calendar.current.component(.minute, from: sender.dateValue)
        refreshSaveState()
    }

    private func buildLoggingSection() {
        contentStack.addArrangedSubview(sectionLabel("Logging"))
        let levels = ["debug", "info", "warn", "error"]
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.addItems(withTitles: levels)
        popup.selectItem(at: levels.firstIndex(of: draft.logging.level) ?? 1)
        popup.target = self
        popup.action = #selector(loggingLevelChanged(_:))
        contentStack.addArrangedSubview(labeledRow("minimum level", popup))
        contentStack.addArrangedSubview(labeledStepper("max size (MB)", draft.logging.maxSizeMB, min: 1, max: 1024) { [weak self] v in self?.draft.logging.maxSizeMB = Int(v) })
        contentStack.addArrangedSubview(labeledCheck("Log completed runs",
                                                     draft.logging.logAgentPass) { [weak self] v in
            self?.draft.logging.logAgentPass = v
        })
        contentStack.addArrangedSubview(sectionLabel("Categories"))
        var cats = Set(draft.logging.categories)
        cats.formUnion(["app", "imap", "llm", "agent", "mail", "learning",
                        "notify", "telegram", "errors", "ui", "settings", "smoke", "guard"])
        let all = Array(cats).sorted()
        for chunk in stride(from: 0, to: all.count, by: 5) {
            let slice = Array(all[chunk..<min(chunk + 5, all.count)])
            let boxes = slice.map { cat in
                let b = NSButton(checkboxWithTitle: cat, target: self, action: #selector(categoryToggled(_:)))
                b.state = draft.logging.categories.contains(cat) ? .on : .off
                b.identifier = NSUserInterfaceItemIdentifier(cat)
                return b
            }
            let row = NSStackView(views: boxes)
            row.orientation = .horizontal
            row.spacing = 12
            contentStack.addArrangedSubview(row)
        }
    }

    @objc private func loggingLevelChanged(_ sender: NSPopUpButton) {
        draft.logging.level = sender.titleOfSelectedItem ?? "info"
        updateIssues()
    }

    @objc private func categoryToggled(_ sender: NSButton) {
        guard let cat = sender.identifier?.rawValue else { return }
        if sender.state == .on {
            if !draft.logging.categories.contains(cat) { draft.logging.categories.append(cat) }
        } else {
            draft.logging.categories.removeAll { $0 == cat }
        }
        updateIssues()
    }

    // MARK: Guardrails (v0.18.0)

    private func buildGuardrailsSection() {
        contentStack.addArrangedSubview(sectionLabel("Before analysis"))
        contentStack.addArrangedSubview(labeledCheck("Enable privacy filters", draft.guardrails.enabled) { [weak self] v in
            self?.draft.guardrails.enabled = v
        })
        contentStack.addArrangedSubview(labeledStepper("max chars per text", draft.guardrails.maxChars, min: 200, max: 100000) { [weak self] v in
            self?.draft.guardrails.maxChars = Int(v)
        })
        contentStack.addArrangedSubview(sectionLabel("Replacement rules"))
        for (idx, rule) in draft.guardrails.rules.enumerated() {
            let row = NSStackView()
            row.orientation = .horizontal
            row.spacing = 8
            let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(guardRuleToggled(_:)))
            box.tag = idx
            box.state = rule.enabled ? .on : .off
            box.translatesAutoresizingMaskIntoConstraints = false
            box.widthAnchor.constraint(equalToConstant: 18).isActive = true
            let name = NSTextField(labelWithString: rule.name)
            name.font = NSFont.systemFont(ofSize: 11, weight: .medium)
            name.translatesAutoresizingMaskIntoConstraints = false
            name.widthAnchor.constraint(equalToConstant: 200).isActive = true
            let bridge = Bridge(self)
            bridge.stringAction = { [weak self] t in self?.draft.guardrails.rules[idx].pattern = t }
            bindings.append(bridge)
            let field = NSTextField(string: rule.pattern)
            field.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
            field.delegate = self
            field.target = bridge
            field.action = #selector(Bridge.runString(_:))
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 310).isActive = true
            row.addArrangedSubview(box)
            row.addArrangedSubview(name)
            row.addArrangedSubview(field)
            contentStack.addArrangedSubview(row)
        }
    }

    @objc private func guardRuleToggled(_ sender: NSButton) {
        let idx = sender.tag
        guard idx >= 0, idx < draft.guardrails.rules.count else { return }
        draft.guardrails.rules[idx].enabled = (sender.state == .on)
        refreshSaveState()
    }

    private func buildClassificationSection() {
        buildSchedule()
        hint("Sync only receives mail. Run and the timer sort messages with Done unchecked. Closing the window keeps the timer running.")
        contentStack.addArrangedSubview(sectionLabel("What happens to each message"))
        hint("Spam moves to the account’s Spam folder. Mail needing attention gets an Attention star. Ordinary mail stays in place. Successful decisions check Done.")
        hint("Clear Done to ask for a new decision. Click a star without teaching. Use Set star (learn) or Remove star (learn) to teach attention preferences.")
        contentStack.addArrangedSubview(sectionLabel("Learning from corrections"))
        hint("Move with Learn to teach a pattern. Move Once makes a single exception. Only star actions marked (learn) teach attention preferences.")
        contentStack.addArrangedSubview(labeledStepper("Patterns per agent", draft.classification.fewShotExamples, min: 0, max: 10) { [weak self] in self?.draft.classification.fewShotExamples = Int($0) })
        hint("Only matching patterns are used. Zero pauses personalization. Review patterns and correction history under Learning in the mail window.")
        contentStack.addArrangedSubview(labeledStepper("Messages per folder", draft.classification.seedLimit, min: 1, max: 100000) { [weak self] in self?.draft.classification.seedLimit = Int($0) })
        hint("Only used when you choose Learn from current mailbox. This limits how many recent messages the assistant examines in each folder. Changing it does not start learning.")
    }

    // MARK: - Actions

    /// Accounts list row label (v0.22.0): the address, not the internal id.
    private func accountLabel(_ a: AccountSettings) -> String {
        a.username.isEmpty ? "New mailbox" : a.username + "  ·  " + a.host
    }

    @objc private func addLLMProfile() {
        let cur = draft.llm.activeProfile
        draft.llm.profiles.append(LLMProfile(name: "New model",
                                             baseURL: cur.baseURL, model: "",
                                             apiKey: cur.apiKey))
        draft.llm.activeProfileID = draft.llm.profiles.last?.id
        models = []
        rebuildSection()
        findModels()
    }

    @objc private func removeLLMProfile() {
        guard draft.llm.profiles.count > 1,
              let i = draft.llm.profiles.firstIndex(where: { $0.id == draft.llm.activeProfileID })
        else { return }
        models = []
        draft.llm.profiles.remove(at: i)
        draft.llm.activeProfileID = draft.llm.profiles.first?.id
        rebuildSection()
    }

    @objc private func addAccount() {
        var a = AccountSettings(id: "mail-" + UUID().uuidString.prefix(10).lowercased(), host: "", port: 993)
        a.mailboxColor = AccountSettings.suggestedColor(for: a.id, excluding: Set(draft.accounts.map { $0.mailboxColor.uppercased() }))
        a.username = ""
        draft.accounts.append(a)
        selectedAccountIndex = draft.accounts.count - 1
        rebuildSection()
    }

    @objc private func removeAccount() {
        guard selectedAccountIndex < draft.accounts.count else { return }
        let alert = NSAlert()
        alert.messageText = "Remove this mailbox?"
        alert.informativeText = "Saving will stop checking this account. Messages on the server are unchanged."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Remove")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        draft.accounts.remove(at: selectedAccountIndex)
        selectedAccountIndex = max(0, selectedAccountIndex - 1)
        rebuildSection()
    }

    @objc private func cancelPressed() {
        if confirmLeaving() { onClose?() }
    }

    func confirmLeaving() -> Bool {
        view.window?.makeFirstResponder(nil)
        guard draft != baseline else { return true }
        let alert = NSAlert()
        alert.messageText = "Save changes?"
        alert.informativeText = "The settings have unsaved changes."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return applySave()
        case .alertSecondButtonReturn:
            ctx.log.append(category: "settings", message: "settings pane: changes discarded")
            return true
        default:
            return false
        }
    }

    @objc private func save() {
        if ProcessInfo.processInfo.environment["MEA_DBG_GEOM"] != nil { fputs("SAVE click enabled=\(saveButtonRef.isEnabled) issues=\(draft.validationIssues().count): \(draft.validationIssues().joined(separator: " | ")) active=\(String(describing: draft.llm.activeProfileID))\n", stderr) }
        _ = applySave()
    }

    @discardableResult
    private func applySave() -> Bool {
        view.window?.makeFirstResponder(nil)
        let issues = draft.validationIssues()
        guard issues.isEmpty else {
            updateIssues()
            ctx.log.append(category: "settings", level: .warn, message: "settings save blocked: \(issues.first ?? "")")
            // v0.25.4: a blocked save used to be silent — the red issue line
            // sits at the pane bottom and "click Save, nothing happens" was
            // this all along (mock/pop3acct had empty usernames). Say it out
            // loud so the block is never mistaken for a dead button.
            let alert = NSAlert()
            alert.messageText = "Settings not saved"
            alert.informativeText = issues.count == 1
                ? issues[0]
                : "\(issues.count) issue(s):\n" + issues.prefix(4).joined(separator: "\n")
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return false
        }
        do {
            // v0.25.4: the draft is the pane's own copy, opened when the pane
            // appeared; fields the toolbar/resize path owns (the tumbler, the
            // window frame) would be clobbered by a stale value — carrying
            // them from the live settings keeps the two in memory consistent.
            var d = draft
            let live = ctx.settings.settings
            if d.llm.autoRun == baseline.llm.autoRun { d.llm.autoRun = live.llm.autoRun }
            if d.llm.agentTickSeconds == baseline.llm.agentTickSeconds { d.llm.agentTickSeconds = live.llm.agentTickSeconds }
            let profile = d.llm.activeProfile
            d.llm.baseURL = profile.baseURL
            d.llm.model = profile.model
            d.llm.apiKey = profile.apiKey
            d.uiLayout.folderSorts = live.uiLayout.folderSorts
            d.uiLayout.windowX = live.uiLayout.windowX
            d.uiLayout.windowY = live.uiLayout.windowY
            d.uiLayout.windowWidth = live.uiLayout.windowWidth
            d.uiLayout.windowHeight = live.uiLayout.windowHeight
            try ctx.settings.replace(d)
            if d.notifications.enabled && !live.notifications.enabled { Task { await ctx.notifier.ensureAuthorization() } }
            draft = d
            baseline = d
            if d.accounts != live.accounts || d.tlsIgnoreCertErrors != live.tlsIgnoreCertErrors {
                Task { await ctx.sync.disconnect() }
            }
            if live.llm.autoRun != d.llm.autoRun { ctx.loop.setAutoRun(d.llm.autoRun) }
            else { ctx.loop.scheduleTimer() }
            ctx.log.append(category: "settings", message: "settings saved")
            issueLabel.stringValue = "Saved ✓"
            issueLabel.textColor = .systemGreen
            refreshSaveState()
            return true
        } catch {
            issueLabel.stringValue = "Save failed: \(error)"
            issueLabel.textColor = .systemRed
            refreshSaveState()
            return false
        }
    }

    @objc private func importSettings() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            draft = try SettingsStore.load(from: url)
            normalizeProfiles()
            selectedAccountIndex = 0
            testedFolders.removeAll()
            models = []
            chats = []
            rebuildSection()
            issueLabel.stringValue = "Review imported settings and click Save to apply."
            ctx.log.append(category: "settings", message: "settings imported from \(url.lastPathComponent)")
        } catch {
            issueLabel.stringValue = "Import failed: \(error)"
            issueLabel.textColor = .systemRed
        }
    }

    @objc private func exportSettings() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.message = "This JSON file includes passwords, tokens and API keys. Save it in a private location."
        panel.message = "This file includes saved passwords, API keys and bot tokens. Store it privately."
        panel.nameFieldStringValue = "macemailagent-settings.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try ctx.settings.export(to: url)
            ctx.log.append(category: "settings", message: "settings exported to \(url.lastPathComponent)")
        } catch {
            issueLabel.stringValue = "Export failed: \(error)"
            issueLabel.textColor = .systemRed
        }
    }
}

// MARK: - Dirty tracking (Save enabled only with unsaved changes)
extension SettingsPaneController: NSTextFieldDelegate, NSTextViewDelegate {
    func controlTextDidChange(_ notification: Notification) {
        if let field = notification.object as? NSTextField, let bridge = field.target as? Bridge {
            bridge.stringAction?(field.stringValue)
            if field.placeholderString == "Server URL" || field.placeholderString == "API key (optional)" {
                models.removeAll()
            }
            if ["Bot token", "Chat ID", "Telegram API URL"].contains(field.placeholderString ?? "") {
                draft.notifications.telegramCommandsSince = nil
                commandToggle?.state = .off
                disableMirroring()
            }
            if field.placeholderString == "Bot token" || field.placeholderString == "Telegram API URL" {
                chats.removeAll()
            }
            if let stepper = bridge.stepper, let value = Int(field.stringValue),
               (stepper.minValue...stepper.maxValue).contains(Double(value)) {
                stepper.doubleValue = Double(value)
                bridge.doubleAction?(Double(value))
            }
        }
        refreshSaveState()
    }
    func textDidChange(_ notification: Notification) {
        if let tv = notification.object as? NSTextView, let (agent, entry) = promptCommits.first(where: { $0.value.0 === tv }) {
            metrics[agent]?.last?.stringValue = tv.string.count.formatted()
            draft.prompts[keyPath: entry.1] = tv.string
        }
        refreshSaveState()
    }
}

// MARK: - Tables

extension SettingsPaneController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        Section.allCases.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let item = Section(rawValue: row) else { return nil }
        let icon = NSImageView(image: NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .controlAccentColor
        icon.widthAnchor.constraint(equalToConstant: 22).isActive = true
        let text = NSTextField(labelWithString: item.title)
        text.font = .systemFont(ofSize: 13, weight: .medium)
        let group = NSStackView(views: [icon, text])
        group.spacing = 7
        return group
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard let tv = notification.object as? NSTableView else { return }
        if tv === sectionTable {
            let row = tv.selectedRow
            if row >= 0, let s = Section(rawValue: row), s != section {
                section = s
                rebuildSection()
            }
        }
    }
}
