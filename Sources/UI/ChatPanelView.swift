// ChatPanelView.swift — the agent chat as a bottom panel of the message
// column (SPEC §12, UI rework 2026-12-14): header with an X to close, the
// transcript, and the input row. Lifted from the old standalone chat window;
// MainViewController adds/removes it as an arranged subview of the middle
// column's vertical split view. Polls the store while the panel is open.

import AppKit

final class ChatPanelView: NSView {
    let ctx: AppContext
    /// Invoked by the header X — MainViewController detaches the panel.
    var onClose: (() -> Void)?

    private var transcript: NSTextView!
    private var input: NSTextField!
    private var sendButton: NSButton!
    private var pollTimer: Timer?
    private var renderedID: Int64 = 0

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

        transcript = NSTextView()
        transcript.isEditable = false
        transcript.isRichText = true
        transcript.drawsBackground = false
        transcript.textContainerInset = NSSize(width: 10, height: 10)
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
            scroll.bottomAnchor.constraint(equalTo: input.topAnchor, constant: -8),

            input.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            input.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            input.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -8),

            sendButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            sendButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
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
        Task {
            _ = await ctx.chat.submit(text, in: ctx)
            refresh()
        }
    }

    func refresh() {
        let history = (try? ctx.store.chatHistory(limit: 100)) ?? []
        let latest = history.last?.id ?? 0
        guard latest != renderedID else { return }
        renderedID = latest
        let attributed = NSMutableAttributedString()
        let body = NSMutableParagraphStyle()
        body.paragraphSpacing = 10
        for row in history {
            let who = row.role == "user" ? "You" : (row.role == "assistant" ? "Agent" : row.role)
            let header = NSAttributedString(string: "\(who)  ", attributes: [
                .font: NSFont.boldSystemFont(ofSize: 12),
                .foregroundColor: row.role == "user" ? NSColor.systemBlue : NSColor.systemGreen,
            ])
            let content = NSAttributedString(string: row.content + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: 13),
                .paragraphStyle: body,
            ])
            attributed.append(header)
            attributed.append(content)
        }
        transcript.textStorage?.setAttributedString(attributed)
        transcript.scrollRangeToVisible(NSRange(location: max(0, transcript.string.count - 1), length: 1))
    }
}