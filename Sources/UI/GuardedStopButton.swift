import AppKit

/// Only the second activation invokes the destructive action.
final class GuardedStopButton: NSButton {
    private(set) var armed = false
    private var lift: CGFloat = 0
    private var animation: Timer?
    private var monitor: Any?
    var onStop: (() -> Void)?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 34, height: 32))
        isBordered = false
        title = ""
        target = self
        action = #selector(activateStop)
        updateLabel()
        NotificationCenter.default.addObserver(self, selector: #selector(lostFocus),
            name: NSWindow.didResignKeyNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { NSSize(width: 34, height: 32) }
    private var pressed = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        disarm()
        guard window != nil else { return }
        // The unified titlebar can intercept clicks even when AppKit hit-tests
        // the embedded button. Consume only this control's own mouse sequence.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp,
                                                              .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
            guard let self, let window = self.window else { return event }
            if event.type == .keyDown {
                if self.armed && event.keyCode == 53 { self.disarm(); return nil }
                return event
            }
            if !self.armed && !self.pressed && event.type != .leftMouseDown { return event }
            let point = self.convert(event.locationInWindow, from: nil)
            let inside = event.window === window && self.isEnabled && !self.isHiddenOrHasHiddenAncestor &&
                self.bounds.contains(point) && self.visibleRect.contains(point)
            switch event.type {
            case .leftMouseDown where inside:
                self.pressed = true
                self.highlight(true)
                return nil
            case .leftMouseDragged where self.pressed:
                self.highlight(inside)
                return nil
            case .leftMouseUp where self.pressed:
                self.pressed = false
                self.highlight(false)
                if inside { self.activateStop() }
                return nil
            case .leftMouseDown, .rightMouseDown, .otherMouseDown:
                self.disarm()
            default: break
            }
            return event
        }
    }

    @objc private func lostFocus(_ note: Notification) {
        if note.object as? NSWindow === window { disarm() }
    }

    @objc private func activateStop() {
        if armed {
            disarm()
            onStop?()
        } else {
            armed = true
            animateCover()
        }
    }

    func disarm() {
        if pressed { pressed = false; highlight(false) }
        guard armed else { return }
        armed = false
        animateCover()
    }

    private func updateLabel() {
        let label = armed ? "Stop immediately (Esc to cancel)" : "Open emergency stop cover"
        toolTip = label
        setAccessibilityLabel(label)
    }

    private func animateCover() {
        updateLabel()
        animation?.invalidate()
        let from = lift, end: CGFloat = armed ? 1 : 0
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            lift = end; needsDisplay = true; return
        }
        let start = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1/60, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let t = min(1, (CACurrentMediaTime() - start) / 0.18)
            self.lift = from + (end - from) * t * t * (3 - 2*t)
            self.needsDisplay = true
            if t >= 1 { timer.invalidate() }
        }
        animation = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    override func draw(_ dirtyRect: NSRect) {
        func grey(_ n: CGFloat, _ alpha: CGFloat = 1) -> NSColor { NSColor(white: n, alpha: alpha) }
        func box(_ rect: NSRect, _ radius: CGFloat, _ color: NSColor, _ stroke: NSColor? = nil) {
            let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            color.setFill(); path.fill()
            if let stroke { stroke.setStroke(); path.lineWidth = 0.7; path.stroke() }
        }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let transform = NSAffineTransform()
        transform.translateX(by: bounds.midX, yBy: bounds.midY)
        let scale = min(1, bounds.height / 32)
        transform.scaleX(by: scale, yBy: isFlipped ? scale : -scale)
        transform.concat()
        box(NSRect(x: -11, y: -11, width: 22, height: 22), 5, grey(0.7, 0.12), grey(0.6, 0.6))
        box(NSRect(x: -7, y: -7, width: 14, height: 14), 3, isHighlighted ? .systemRed : NSColor(srgbRed: 0.96, green: 0.105, blue: 0.12, alpha: 1))
        let lip = 11 - 26 * lift
        let width = 24 + 2 * lift
        let glass = NSRect(x: -width/2, y: min(-10, lip), width: width, height: max(1, abs(lip + 10)))
        let path = NSBezierPath(roundedRect: glass, xRadius: 4, yRadius: 4)
        NSGradient(colors: [grey(1,0.81), grey(0.88,0.19), grey(1,0.45), grey(0.72,0.15)])?.draw(in: path, angle: 55)
        box(glass, 4, .clear, grey(0.56,0.85))
        if glass.height > 4 { box(glass.insetBy(dx: 1, dy: 1), 3, .clear, grey(1,0.95)) }
        box(NSRect(x: -4, y: lip + (lip > -10 ? -2 : 1), width: 8, height: 1.2), 0.6, grey(0.65,0.8))
        box(NSRect(x: -5, y: -12, width: 10, height: 3), 1.5, grey(0.75), grey(0.5))
        box(NSRect(x: -4, y: -11.5, width: 8, height: 0.7), 0.3, .white)
    }
}
