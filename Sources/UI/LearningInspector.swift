import AppKit

/// Local, account-scoped snapshot. Preview never fetches mail or runs the model.
final class LearningInspector: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    var onClose: (() -> Void)?

    override func viewDidDisappear() {
        super.viewDidDisappear()
        onClose?()
    }

    enum Agent: Int, CaseIterable {
        case spam, stars, assistant
        var name: String { ["Spam", "Stars", "Assistant"][rawValue] }

        func historyEntry(_ note: NoteRow) -> NoteRow? {
            guard self != .assistant else { return nil }
            switch note.kind {
            case "attention", "importance-exception": return self == .stars ? note : nil
            case "lesson", "user-move", "user-unmove", "spam-exception": return self == .spam ? note : nil
            case "verdict":
                // Joint verdicts can include another agent's supporting evidence.
                var decision = note
                decision.text = note.text.components(separatedBy: "\nMatching patterns supplied to the model\n")[0]
                let label = decision.text.split(separator: " ").dropFirst().first?.lowercased() ?? ""
                if label.hasPrefix("spam") { return self == .spam ? decision : nil }
                if ["attention", "important", "ordinary"].contains(where: { label.hasPrefix($0) }) {
                    return self == .stars ? decision : nil
                }
                return nil
            default: return nil
            }
        }
    }
    typealias Axis = AdaptiveLearning.Axis
    typealias Pattern = AdaptiveLearning.Pattern
    private struct Entry {
        let title: String
        let subtitle: String
        let detail: String
        var pattern: Pattern? = nil
    }
    private let ctx: AppContext
    private let accounts: [AccountSettings]
    private let selectedID: String?
    private let account = NSPopUpButton()
    private let agent: Agent
    private let preview: Bool
    private let tabs = NSSegmentedControl(labels: ["Patterns", "Conflicts", "Examples", "History", "Prompt details"], trackingMode: .selectOne, target: nil, action: nil)
    private let summary = NSTextField(labelWithString: "")
    private let search = NSSearchField()
    private let table = NSTableView()
    private let list = NSScrollView()
    private let left = NSStackView()
    private let detail = NSTextView()
    private let actions = NSStackView()
    private let toggle = NSButton()
    private let positive = NSButton()
    private let negative = NSButton()
    private let reset = NSButton()
    private let forget = NSButton()
    private var entries = [Entry]()
    private var shown = [Entry]()
    private var samples = [Int64: ExampleRow]()
    private var axis: Axis { agent == .stars ? .stars : .spam }
    private var accountID: String { accounts[account.indexOfSelectedItem].id }
    private var current: Entry? { shown.indices.contains(table.selectedRow) ? shown[table.selectedRow] : nil }

    init(ctx: AppContext, accountID: String, message: MailMessage?, preview: Bool = false, agent: Agent = .spam) {
        self.ctx = ctx
        self.agent = agent
        self.preview = preview
        accounts = ctx.settings.settings.accounts
        selectedID = message?.shortHex
        super.init(nibName: nil, bundle: nil)
        for a in accounts {
            account.menu?.addItem(withTitle: a.username.isEmpty ? a.id : a.username, action: nil, keyEquivalent: "")
        }
        if !accounts.isEmpty { account.selectItem(at: accounts.firstIndex { $0.id == accountID } ?? 0) }
        tabs.selectedSegment = 0
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 920, height: 630))
        view = root
        let caption = preview ? "Classification prompt" : agent.name + " agent inspector"
        title = caption
        let heading = NSTextField(labelWithString: caption)
        heading.font = .systemFont(ofSize: 20, weight: .semibold)
        let done = NSButton(title: "Done", target: self, action: #selector(closeInspector))
        done.keyEquivalent = "\u{1b}"
        let refresh = NSButton(image: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh")!, target: self, action: #selector(reload))
        let standalone = preview || agent == .assistant
        let top = NSStackView(views: [heading, NSView()])
        if !standalone { top.addArrangedSubview(account) }
        top.addArrangedSubview(refresh)
        top.addArrangedSubview(done)
        account.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true
        for control in [account as NSControl, tabs] {
            control.target = self
            control.action = #selector(changed)
        }
        let nav = NSStackView(views: [tabs, NSView()])
        search.placeholderString = "Search patterns, examples or history"
        search.delegate = self
        summary.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail
        table.addTableColumn(NSTableColumn(identifier: .init("entry")))
        table.headerView = nil
        table.rowHeight = 46
        table.style = .plain
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.delegate = self
        table.dataSource = self
        list.documentView = table
        list.hasVerticalScroller = true
        list.borderType = .bezelBorder
        left.addArrangedSubview(search)
        left.addArrangedSubview(list)
        left.orientation = .vertical
        left.alignment = .width
        left.widthAnchor.constraint(equalToConstant: 338).isActive = true
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        detail.isEditable = false
        detail.isSelectable = true
        detail.isRichText = false
        detail.font = .systemFont(ofSize: 13)
        detail.textContainerInset = NSSize(width: 14, height: 14)
        detail.isHorizontallyResizable = false
        detail.autoresizingMask = [.width]
        detail.textContainer?.widthTracksTextView = true
        scroll.documentView = detail
        let body = NSStackView(views: [left, scroll])
        body.alignment = .height
        body.spacing = 12
        body.detachesHiddenViews = true
        for (index, button) in [toggle, positive, negative, reset, forget].enumerated() {
            button.tag = index
            button.bezelStyle = .rounded
            button.target = self
            button.action = #selector(changeRule(_:))
            actions.addArrangedSubview(button)
        }
        reset.title = "Use learned result"
        forget.title = "Forget…"
        let foot = NSTextField(labelWithString: standalone ? "Saved settings · Preview does not run the model" : "Saved settings · Changes to patterns apply immediately · Preview does not run the model")
        foot.textColor = .secondaryLabelColor
        foot.font = .systemFont(ofSize: 11)
        let stack = NSStackView(views: standalone ? [top, summary, body, foot] : [top, nav, summary, body, actions, foot])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        for row in [top, nav, body] where row.superview != nil { row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            summary.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            body.heightAnchor.constraint(greaterThanOrEqualToConstant: 245)
        ])
        reload()
    }

    @objc private func closeInspector() { dismiss(nil) }
    @objc private func changed() { search.stringValue = ""; reload() }
    private func display(_ text: String) {
        detail.string = text
        detail.scrollToBeginningOfDocument(nil)
    }
    private func describe(_ row: ExampleRow) -> String {
        let label = axis.label(row.kind == "spam" || row.kind == "important")
        return "\(label) · \(row.createdAt)\n\(row.sender)\n\(row.subject)\n\(row.snippet)\n\(row.mailbox) · UID \(row.uid) · \(row.source)"
    }

    @objc private func reload() {
        let mode = preview ? 4 : (agent == .assistant ? 5 : tabs.selectedSegment)
        let full = mode >= 4
        left.isHidden = full
        actions.isHidden = mode >= 2
        entries = []
        shown = []
        samples = [:]
        table.reloadData()
        guard mode == 5 || accounts.indices.contains(account.indexOfSelectedItem) else {
            actions.isHidden = true
            summary.stringValue = "Add a mailbox to inspect its learning."
            display("")
            return
        }
        do {
            let settings = ctx.settings.settings
            let p = settings.prompts
            if mode == 5 {
                summary.stringValue = "Chat history \(p.chatHistory ? "on" : "off") · Up to \(p.briefingSize) messages per account · No automatic training from chat"
                display("CHAT · SYSTEM TEMPLATE\n\n" + AgentLoop.assistantInstructions(p, folders: "[current mailbox counts]") +
                        "\n\nBRIEFING · SYSTEM\n\n" + AgentChat.briefingInstructions(p) +
                        "\n\nThe question, referenced mail, permitted history and tool results depend on the conversation.")
                return
            }
            if mode == 4 {
                guard let id = selectedID, let message = try ctx.store.message(shortHex: id), message.accountID == accountID else {
                    summary.stringValue = "No email selected in this account"
                    display("Select an email in the message list, then choose Preview agent prompt from its context menu.")
                    return
                }
                let request = try ctx.loop.classificationPrompt(message, only: preview ? nil : axis)
                summary.stringValue = "#\(id) · \(message.subject) · Current cached mail and saved settings"
                let text = request.messages.map { $0.role.uppercased() + "\n\n" + ($0.content ?? "") }.joined(separator: "\n\n")
                let scope = preview ? "Complete classification input." : "Showing only the \(agent.name) portion of the shared classification input."
                let comparison = request.comparison.isEmpty ? "" : "PURPOSE COMPARISON\n\n" +
                    request.comparison.compactMap(\.content).joined(separator: "\n\n") +
                    "\n\nCLASSIFICATION · The model’s comparison is appended at run time.\n\n"
                display(comparison + text + "\n\n—— Preview details ——\n" + scope + (request.evidence.isEmpty ? "\nNo matching evidence supplied." : "") +
                        "\nPrivacy filters triggered on mail: " + (request.fired.isEmpty ? "none" : request.fired.joined(separator: ", ")))
                return
            }
            if mode == 3 {
                let rows = try ctx.store.feedbackHistory(accountID: accountID).compactMap(agent.historyEntry)
                summary.stringValue = "\(rows.count) recorded decisions and corrections · Newest first"
                entries = rows.map { note in
                    Entry(title: note.text, subtitle: "\(note.kind) · \(note.createdAt)",
                          detail: "\(note.kind) · \(note.createdAt)\n\(note.mailbox) · UID \(note.uid)\n\n\(note.text)")
                }
                filter()
                return
            }
            let kinds = axis == .spam ? ["spam", "not_spam"] : ["important", "not_important"]
            let all = try kinds.flatMap { try ctx.store.examples(kind: $0, accountID: accountID, limit: -1) }.sorted { $0.id > $1.id }
            let human = all.filter { $0.source != "agent" }
            let pos = human.filter { $0.kind == kinds[0] }.count
            let counts = "\(pos) \(axis.label(true)) · \(human.count - pos) \(axis.label(false))"
            samples = Dictionary(uniqueKeysWithValues: human.map { ($0.id, $0) })
            let plan = try ctx.learning.lastCompaction()?.accounts[accountID]
            if mode == 2 {
                let active = Set(kinds.flatMap { kind in human.lazy.filter { $0.kind == kind }.prefix(500).map(\.id) })
                let scope = plan == nil ? "\(active.count) in learning window" : "Full history analyzed"
                summary.stringValue = counts + " · " + scope + " · \(all.count - human.count) automatic predictions excluded"
                entries = all.map { row in
                    let state = row.source == "agent" ? "Prediction only" :
                        (plan.map { row.id <= $0.through ? "Analyzed" : "New feedback" } ?? (active.contains(row.id) ? "Learning window" : "Older example"))
                    return Entry(title: row.subject.isEmpty ? row.sender : row.subject, subtitle: "\(state) · \(row.sender)", detail: state + "\n\n" + describe(row))
                }
            } else {
                let model = try ctx.learning.model(for: accountID)
                let patterns = mode == 1 ? model.conflicts(axis, history: human) : model.inspect(axis)
                let enabled = (axis == .spam ? p.learnSpam : p.learnStars) && settings.classification.fewShotExamples > 0
                let recurring = patterns.filter { $0.status == "Recurring" || $0.general && $0.eligible }.count
                let mixed = patterns.filter(\.conflict).count
                summary.stringValue = counts + " · \(recurring) recurring · \(mixed) mixed · " + (enabled ? "Up to \(settings.classification.fewShotExamples) matches per email" : "Personalization paused")
                if mode == 1 {
                    summary.stringValue = counts + " · \(mixed) mixed patterns across all feedback · Archived patterns are withheld"
                }
                entries = patterns.sorted {
                    if $0.samples.count != $1.samples.count { return $0.samples.count > $1.samples.count }
                    return $0.key < $1.key
                }.map { item in
                    Entry(title: item.key, subtitle: "\(item.status) · \(item.samples.count) · \(item.comparesPurposes ? "Compare examples" : axis.label(item.positive))", detail: "", pattern: item)
                }
            }
            filter()
        } catch { summary.stringValue = "Could not read agent data"; display(String(describing: error)) }
    }

    func controlTextDidChange(_ obj: Notification) { filter() }
    private func filter(select key: String? = nil) {
        let query = search.stringValue
        shown = query.isEmpty ? entries : entries.filter { ($0.title + " " + $0.subtitle + " " + $0.detail).localizedCaseInsensitiveContains(query) }
        table.reloadData()
        if !shown.isEmpty {
            let index = shown.firstIndex { $0.pattern?.key == key } ?? 0
            table.selectRowIndexes([index], byExtendingSelection: false)
            table.scrollRowToVisible(index)
        }
        showSelection()
    }
    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard shown.indices.contains(row) else { return nil }
        let entry = shown[row]
        let cell = NSTableCellView()
        let title = NSTextField(labelWithString: entry.title)
        title.font = .systemFont(ofSize: 13, weight: .medium)
        let sub = NSTextField(labelWithString: entry.subtitle)
        sub.font = .systemFont(ofSize: 11)
        sub.textColor = .secondaryLabelColor
        for (index, label) in [title, sub].enumerated() {
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
                label.topAnchor.constraint(equalTo: cell.topAnchor, constant: index == 0 ? 5 : 24)
            ])
        }
        return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) { showSelection() }
    private func showSelection() {
        actions.isHidden = current?.pattern == nil
        guard let entry = current else { display("No matching records."); return }
        guard let item = entry.pattern else { display(entry.detail); return }
        toggle.title = item.rule.disabled ? "Enable" : "Disable"
        positive.title = axis == .spam ? "Mark Spam" : "Needs attention"
        negative.title = axis == .spam ? "Mark Legitimate" : "No attention needed"
        reset.isEnabled = item.rule.correction != nil || item.rule.disabled
        let evidence = item.samples.reversed().compactMap { samples[$0] }.map(describe).joined(separator: "\n\n")
        let confidence = String(format: "%.1f", item.confidence * 100)
        let observation = item.conflict ? " · Mixed feedback" : ""
        display("""
        \(item.key)

        \(item.status) · \(item.eligible ? (item.comparesPurposes ? "Compare similar examples without a sender-wide verdict" : axis.label(item.positive)) : "Withheld")
        \(item.positives) \(axis.label(true)) · \(item.samples.count - item.positives) \(axis.label(false))
        \(confidence)% weighted agreement in the original evidence\(observation)

        Recent feedback has more weight. Generalized subject terms require three unanimous examples. Other recurring patterns need two examples and 72% agreement. Sender and subject combinations can match once. Spam reviews compare up to one example of each outcome from this sender. Manual corrections take priority.

        SUPPORTING EXAMPLES

        \(evidence)
        """)
    }

    @objc private func changeRule(_ sender: NSButton) {
        guard let item = current?.pattern else { return }
        var rule = item.rule
        switch sender.tag {
        case 0: rule.disabled.toggle()
        case 1, 2: rule.disabled = false; rule.correction = sender.tag == 1
        case 3: rule.disabled = false; rule.correction = nil
        default:
            let confirm = NSAlert()
            confirm.messageText = "Forget this pattern?"
            confirm.informativeText = item.key + "\n\nPast examples will no longer contribute to this pattern. Other patterns, mail and history remain. New feedback can teach it again."
            confirm.addButton(withTitle: "Cancel")
            confirm.addButton(withTitle: "Forget")
            guard confirm.runModal() == .alertSecondButtonReturn else { return }
            rule = .init(forgottenThrough: item.samples.max() ?? 0)
        }
        do {
            try ctx.learning.setRule(rule, account: accountID, axis: axis, key: item.key)
            reload()
            filter(select: item.key)
        } catch { NSAlert(error: error).runModal() }
    }
}
