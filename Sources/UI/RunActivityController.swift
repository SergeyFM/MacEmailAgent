import AppKit

final class RunActivityController: NSViewController, NSTextViewDelegate {
    private let activity: RunActivity?
    private let today: [String: MailStore.DailyCounts]?
    private let previous: RunActivity?
    private let labels: [String: String]
    private let openMessage: (String) -> Bool

    init(activity: RunActivity?, previous: RunActivity?, labels: [String: String],
         today: [String: MailStore.DailyCounts]? = nil, openMessage: @escaping (String) -> Bool) {
        self.today = today
        self.activity = activity
        self.previous = activity?.reviews.isEmpty == true ? previous : nil
        self.labels = labels
        self.openMessage = openMessage
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let count = (activity?.reviews.count ?? 0) + (previous?.reviews.count ?? 0)
        let dayHeight = today.map { CGFloat(35 + 46 * $0.count) } ?? 0
        let size = NSSize(width: 440, height: min(440, 132 + dayHeight + 104 * CGFloat(count) + (previous == nil ? 0 : 80)))
        let scroll = NSScrollView(frame: NSRect(origin: .zero, size: size))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let text = NSTextView(frame: scroll.contentView.bounds)
        text.isEditable = false
        text.isSelectable = true
        text.drawsBackground = false
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: 12, height: 14)
        text.delegate = self
        text.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        scroll.documentView = text
        view = scroll
        preferredContentSize = size

        let content = NSMutableAttributedString()
        func line(_ value: String, size: CGFloat = 12, bold: Bool = false,
                  color: NSColor = .labelColor, gap: CGFloat = 3, id: String? = nil) {
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = gap
            let row = NSMutableAttributedString(string: value + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular),
                .foregroundColor: color, .paragraphStyle: style
            ])
            if let id { row.addAttribute(.link, value: id, range: NSRange(location: 0, length: id.utf16.count + 1)) }
            content.append(row)
        }
        func section(_ run: RunActivity, title: String) {
            line(title, size: 15, bold: true)
            let start = run.started.formatted(date: .abbreviated, time: .standard)
            let end = run.finished.formatted(date: .omitted, time: .standard)
            line("\(start) – \(end)", color: .secondaryLabelColor)
            line(run.summary, bold: true, gap: 8)
            for item in run.other where !run.summary.contains(item) { line(item) }
            if run.incomplete { line("Some work failed. See the activity log for details.", color: .systemOrange) }
            if run.stopped && (run.pending ?? 0) > 0 { line("Choose Run to review pending mail.", gap: 10) }
            for review in run.reviews {
                guard let account = labels[review.account] else { continue }
                line("#\(review.id)   \(review.decision.rawValue)  ·  \(account)", bold: true, id: review.id)
                line(review.subject, size: 13, bold: true)
                line(review.reason, color: .secondaryLabelColor, gap: 14)
            }
        }
        if let today {
            line("Today · " + Date().formatted(date: .abbreviated, time: .omitted), size: 15, bold: true)
            for id in today.keys.sorted() {
                guard let count = today[id] else { continue }
                line(labels[id] ?? id, bold: true)
                line("\(count.inbox) Inbox · \(count.spam) Spam", color: .secondaryLabelColor, gap: 10)
            }
        }
        if let activity { section(activity, title: "Latest activity") }
        else { line("No checks yet this session. Showing cached mail.", color: .secondaryLabelColor) }
        if let previous { section(previous, title: "Last email review") }
        text.textStorage?.setAttributedString(content)
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let id = link as? String else { return true }
        if !openMessage(id) {
            let alert = NSAlert()
            alert.messageText = "Email unavailable"
            alert.informativeText = "This email may have been removed. Sync to refresh your mailboxes."
            alert.runModal()
        }
        return true
    }
}
