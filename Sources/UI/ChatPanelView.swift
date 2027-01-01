// ChatPanelView.swift — the agent chat as a bottom panel of the message
// column (SPEC §12, UI rework 2026-12-14): header with an X to close, the
// transcript, and the input row. Lifted from the old standalone chat window;
// MainViewController adds/removes it as an arranged subview of the middle
// column's vertical split view. Polls the store while the panel is open.

import AppKit

private final class ChatTranscript: NSTextView {
    static let band = NSAttributedString.Key("ChatDateBand")

    override func draw(_ dirtyRect: NSRect) {
        if let layout = layoutManager, let container = textContainer, let storage = textStorage {
            let origin = textContainerOrigin
            let visible = layout.glyphRange(forBoundingRect: dirtyRect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
            layout.enumerateLineFragments(forGlyphRange: visible) { rect, _, _, glyphs, _ in
                let index = layout.characterIndexForGlyph(at: glyphs.location)
                guard index < storage.length, storage.attribute(Self.band, at: index, effectiveRange: nil) != nil else { return }
                NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
                NSRect(x: 0, y: origin.y + rect.minY, width: self.bounds.width, height: rect.height).fill()
            }
        }
        super.draw(dirtyRect)
    }
}

final class ChatPanelView: NSView {
    let ctx: AppContext
    /// Invoked by the header X — MainViewController detaches the panel.
    var onClose: (() -> Void)?

    private var transcript: NSTextView!
    private var input: NSTextField!
    private var sendButton: NSButton!
    private var pollTimer: Timer?
    private var renderedID: Int64 = 0
    private var renderedDay = Date.distantPast
    private var followNext = true

    static func group(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let age = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if age == 0 { return "Today · " + date.formatted(date: .complete, time: .omitted) }
        if age == 1 { return "Yesterday" }
        if age < 7 { return date.formatted(.dateTime.weekday(.wide).day().month()) }
        if age < 28 { return age < 14 ? "A week ago" : "\(age / 7) weeks ago" }
        return date.formatted(.dateTime.month(.wide).year())
    }

    init(ctx: AppContext) {
        self.ctx = ctx
        super.init(frame: .zero)
        buildUI()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    private func buildUI() {
        translatesAutoresizingMaskIntoConstraints = false

        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        addSubview(header)

        let title = NSTextField(labelWithString: "Agent chat")
        title.font = .boldSystemFont(ofSize: 12)
        title.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(title)

        let closeX = NSButton()
        closeX.bezelStyle = .rounded
        closeX.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close chat")
        closeX.isBordered = false
        closeX.target = self
        closeX.action = #selector(closePressed)
        closeX.toolTip = "Close the chat panel"
        closeX.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(closeX)

        transcript = ChatTranscript()
        transcript.isEditable = false
        transcript.isRichText = true
        transcript.drawsBackground = false
        transcript.textContainerInset = NSSize(width: 2, height: 3)
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = transcript
        scroll.hasVerticalScroller = true
        addSubview(scroll)

        input = NSTextField(string: "")
        input.placeholderString = "What’s new?  ·  Mark #1A as spam  ·  /help"
        input.toolTip = "Type a question or correction for the agent"
        input.translatesAutoresizingMaskIntoConstraints = false
        input.target = self
        input.action = #selector(send)
        addSubview(input)

        sendButton = NSButton(title: "Send", target: self, action: #selector(send))
        sendButton.bezelStyle = .rounded
        sendButton.keyEquivalent = "\r"
        sendButton.toolTip = "Send the message to the agent"
        sendButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(sendButton)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            title.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 12),
            title.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            closeX.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -6),
            closeX.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            header.heightAnchor.constraint(equalToConstant: 28),

            scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: input.topAnchor, constant: -5),

            input.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            input.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            input.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -5),

            sendButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            sendButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
        ])
        refresh()
    }

    @objc private func closePressed() { onClose?() }

    /// Start/stop the store poller. Called by MainViewController when the
    /// panel is attached to / detached from the middle column.
    func setPolling(_ on: Bool) {
        pollTimer?.invalidate()
        pollTimer = nil
        guard on else { return }
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(pollTimer!, forMode: .common)
    }

    @objc private func send() {
        let text = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        input.stringValue = ""
        followNext = true
        ctx.jobs.run { [self] in
            _ = await ctx.chat.submit(text, in: ctx)
            refresh()
        }
    }

    func showNewest() {
        refresh()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil else { return }
            self.window?.contentView?.layoutSubtreeIfNeeded()
            if let container = self.transcript.textContainer {
                self.transcript.layoutManager?.ensureLayout(for: container)
            }
            self.transcript.scrollToEndOfDocument(nil)
        }
    }

    func refresh() {
        let today = Calendar.current.startOfDay(for: Date())
        guard let latestRow = try? ctx.store.chatHistory(limit: 1).last,
              latestRow.id != renderedID || renderedDay != today else { return }
        let history = (try? ctx.store.chatHistory(limit: 500)) ?? []
        let latest = history.last?.id ?? 0
        let visible = transcript.visibleRect
        let follow = followNext || visible.maxY >= transcript.bounds.maxY - 25
        followNext = false
        renderedDay = today
        renderedID = latest
        let attributed = NSMutableAttributedString()
        let body = NSMutableParagraphStyle()
        body.paragraphSpacing = 1
        let formatter = ISO8601DateFormatter()
        let divider = NSMutableParagraphStyle()
        divider.alignment = .center
        divider.paragraphSpacingBefore = 3
        divider.minimumLineHeight = 19
        divider.paragraphSpacing = 3
        var lastGroup = ""
        for row in history {
            let time = formatter.date(from: row.createdAt)
            let group = time.map { Self.group($0, now: today) } ?? "Earlier"
            if group != lastGroup {
                lastGroup = group
                attributed.append(NSAttributedString(string: "  \(group)  \n", attributes: [
                    .paragraphStyle: divider, .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                    .foregroundColor: NSColor.labelColor, ChatTranscript.band: true, .baselineOffset: 2
                ]))
            }
            let start = attributed.length
            let stamp = time.map { $0.formatted(date: Calendar.current.isDateInToday($0) ? .omitted : .abbreviated, time: .shortened) } ?? ""
            attributed.append(NSAttributedString(string: stamp + "  ", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor
            ]))
            let who = row.role == "user" ? "You" : (row.role == "assistant" ? "Agent" : row.role.capitalized)
            let header = NSAttributedString(string: "\(who)  ", attributes: [
                .font: NSFont.boldSystemFont(ofSize: 12),
                .foregroundColor: row.role == "user" ? NSColor.systemBlue : NSColor.systemGreen,
            ])
            let compact = row.content.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: #"\n(?:[ \t]*\n)+"#, with: "\n", options: .regularExpression)
            let content = NSAttributedString(string: compact + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: 13),
                .paragraphStyle: body,
            ])
            attributed.append(header)
            attributed.append(content)
            let first = body.mutableCopy() as! NSMutableParagraphStyle
            first.paragraphSpacingBefore = 3
            attributed.addAttribute(.paragraphStyle, value: first, range: NSRange(location: start, length: attributed.length - start - content.length + (content.string as NSString).paragraphRange(for: NSRange(location: 0, length: 1)).length))
        }
        transcript.textStorage?.setAttributedString(attributed)
        if follow {
            transcript.scrollRangeToVisible(NSRange(location: attributed.length, length: 0))
        } else {
            transcript.scroll(visible.origin)
        }
    }
}