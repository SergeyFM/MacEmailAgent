// ComposeWindowController.swift — the send surface (sending sprint, SPEC §4.1):
// To / Cc / Subject + plain-text body, Send submits via SendingService
// (SMTP + Sent copy over IMAP APPEND). Attachments and rich text stay in a
// later sprint; the service already accepts them.

import AppKit

final class ComposeWindowController: NSWindowController, NSWindowDelegate {
    let ctx: AppContext

    private var toField: NSTextField!
    private var ccField: NSTextField!
    private var subjectField: NSTextField!
    private var bodyView: NSTextView!
    private var statusLabel: NSTextField!
    private var sendButton: NSButton!
    private var cancelButton: NSButton!
    private var sending = false

    private let accountID: String
    init(ctx: AppContext, accountID: String) {
        self.accountID = accountID
        self.ctx = ctx
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 480),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false)
        let sender = ctx.settings.settings.accounts.first { $0.id == accountID }?.username ?? ""
        w.title = "New Message — \(sender.isEmpty ? accountID : sender)"
        w.minSize = NSSize(width: 420, height: 320)
        super.init(window: w)
        w.delegate = self
        buildUI()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:)") }

    private func buildUI() {
        guard let window else { return }
        let root = NSView()

        func labeled(_ title: String) -> NSTextField {
            let f = NSTextField(string: "")
            f.translatesAutoresizingMaskIntoConstraints = false
            f.placeholderString = title
            return f
        }

        toField = labeled("To")
        ccField = labeled("Cc")
        subjectField = labeled("Subject")
        for f in [toField, ccField, subjectField] { root.addSubview(f!) }

        bodyView = NSTextView()
        bodyView.autoresizingMask = [.width]
        bodyView.textContainerInset = NSSize(width: 8, height: 8)
        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = bodyView
        scroll.hasVerticalScroller = true
        root.addSubview(scroll)

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.font = NSFont.systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(statusLabel)

        sendButton = NSButton(title: "Send", target: self, action: #selector(send))
        sendButton.bezelStyle = .rounded
        sendButton.keyEquivalent = "\r"
        sendButton.keyEquivalentModifierMask = [.command]
        sendButton.toolTip = "Send (⌘Return)"
        sendButton.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sendButton)

        cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1B}"
        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(cancelButton)

        NSLayoutConstraint.activate([
            toField.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            toField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            toField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),

            ccField.topAnchor.constraint(equalTo: toField.bottomAnchor, constant: 8),
            ccField.leadingAnchor.constraint(equalTo: toField.leadingAnchor),
            ccField.trailingAnchor.constraint(equalTo: toField.trailingAnchor),

            subjectField.topAnchor.constraint(equalTo: ccField.bottomAnchor, constant: 8),
            subjectField.leadingAnchor.constraint(equalTo: toField.leadingAnchor),
            subjectField.trailingAnchor.constraint(equalTo: toField.trailingAnchor),

            scroll.topAnchor.constraint(equalTo: subjectField.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -6),

            statusLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            statusLabel.bottomAnchor.constraint(equalTo: sendButton.topAnchor, constant: -8),
            statusLabel.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -8),

            sendButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            sendButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),

            cancelButton.trailingAnchor.constraint(equalTo: sendButton.leadingAnchor, constant: -8),
            cancelButton.bottomAnchor.constraint(equalTo: sendButton.bottomAnchor),
        ])
        window.contentView = root
    }

    @objc private func send() {
        guard !sending else { return }
        let to: [String], cc: [String]
        do {
            to = try MIME.recipients(toField.stringValue)
            cc = try MIME.recipients(ccField.stringValue)
        } catch {
            statusLabel.stringValue = "\(error)"
            statusLabel.toolTip = statusLabel.stringValue
            return
        }
        guard !to.isEmpty else {
            statusLabel.stringValue = "No recipients — fill in To."
            return
        }
        let subject = subjectField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = bodyView.string
        var mail = OutgoingMail(accountID: accountID, subject: subject, text: body)
        mail.to = to
        mail.cc = cc
        setSending(true)
        statusLabel.stringValue = "Sending…"
        let log = ctx.log
        Task { [weak self] in
            let out = await self?.ctx.sending.send(mail) ?? .failed("compose lost")
            await MainActor.run {
                guard let self else { return }
                self.setSending(false)
                if out.ok {
                    log.append(category: "smtp", message: "compose: sent “\(subject.isEmpty ? "(no subject)" : subject)” to \(to.joined(separator: ", "))")
                    if out == .sentWithoutCopy {
                        let alert = NSAlert()
                        alert.messageText = "Sent without a saved copy"
                        alert.informativeText = out.reason
                        alert.runModal()
                    }
                    self.close()
                } else {
                    self.statusLabel.stringValue = out.reason
                    self.statusLabel.toolTip = out.reason
                }
            }
        }
    }

    private func setSending(_ busy: Bool) {
        sending = busy
        for field in [toField, ccField, subjectField] { field?.isEditable = !busy }
        bodyView.isEditable = !busy
        cancelButton.isEnabled = !busy
        sendButton.isEnabled = !busy
        window?.standardWindowButton(.closeButton)?.isEnabled = !busy
    }

    var hasDraft: Bool {
        !bodyView.string.isEmpty || !toField.stringValue.isEmpty || !ccField.stringValue.isEmpty || !subjectField.stringValue.isEmpty
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !sending else { return false }
        guard hasDraft else { return true }
        let alert = NSAlert()
        alert.messageText = "Discard this unsent message?"
        alert.informativeText = "Closing the draft removes its recipients and text."
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Discard")
        return alert.runModal() == .alertSecondButtonReturn
    }

    @objc private func cancel() { window?.performClose(nil) }
}