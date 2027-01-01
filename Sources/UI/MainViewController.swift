// MainViewController.swift — the Outlook-style three-pane window (SPEC §11):
//   [ mailboxes | messages (+ chat panel) | reading pane ]
// Message list carries the agent checkbox (SPEC v0.3 item 7) and the flag
// column; right-click offers Move to/out of spam (once)/(learn) for the whole
// selection, flag toggles and re-process. The middle column stacks a collapsible
// agent-chat panel (X to close, movable separator). Settings replaces the whole
// window as an opaque pane. Toolbar carries Run now / red forced stop / timer
// switch / Chat / Log / Settings with the spec's key equivalents and hover
// tooltips. A status line at the bottom reports counts, queue and agent state.
// Column dividers are drag-free: minimums only, initial positions via
// setPosition (equality constraints used to fight the drag).

import AppKit
import WebKit
import QuartzCore

/// A translucent fill sits behind the text. Only the animated rim draws
/// above the native selection, leaving the center clear for the cells.
final class MessageRowView: NSTableRowView {
    private let wash = CAGradientLayer()
    private let rim = CAGradientLayer()
    private let outline = CAShapeLayer()

    var isWorking = false {
        didSet {
            guard isWorking != oldValue else { return }
            if isWorking {
                wantsLayer = true
                for gradient in [wash, rim] {
                    gradient.startPoint = CGPoint(x: 0, y: 0.5)
                    gradient.endPoint = CGPoint(x: 1, y: 0.5)
                    gradient.cornerRadius = 6
                }
                outline.fillColor = nil
                outline.strokeColor = NSColor.white.cgColor
                outline.lineWidth = 2.5
                rim.mask = outline
                rim.zPosition = 10
                rim.locations = [0, 0.28, 0.57, 0.82, 1]
                layer?.insertSublayer(wash, at: 0)
                layer?.addSublayer(rim)
                updateColors()
                needsLayout = true
                if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    let flow = CABasicAnimation(keyPath: "locations")
                    flow.fromValue = [0, 0.13, 0.36, 0.65, 1]
                    flow.toValue = [0, 0.35, 0.64, 0.87, 1]
                    flow.duration = 2.2
                    flow.autoreverses = true
                    flow.repeatCount = .infinity
                    flow.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    rim.add(flow, forKey: "flow")
                }
            } else {
                rim.removeAnimation(forKey: "flow")
                rim.removeFromSuperlayer()
                wash.removeFromSuperlayer()
            }
        }
    }

    override var isSelected: Bool {
        didSet { if isWorking { updateColors() } }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if isWorking { updateColors() }
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let palette: [NSColor] = isSelected
                ? [.cyan, .white, NSColor(srgbRed: 1, green: 0.55, blue: 0.96, alpha: 1), .yellow, .cyan]
                : [.systemBlue, .systemTeal, .systemPurple, .systemPink, .systemBlue]
            rim.colors = palette.map { $0.cgColor }
            wash.colors = palette.map { $0.withAlphaComponent(isSelected ? 0.08 : 0.2).cgColor }
        }
    }

    override func layout() {
        super.layout()
        guard isWorking else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        wash.frame = bounds.insetBy(dx: 1, dy: 1)
        rim.frame = wash.frame
        outline.frame = rim.bounds
        let inset = outline.lineWidth / 2
        outline.path = CGPath(roundedRect: rim.bounds.insetBy(dx: inset, dy: inset),
                              cornerWidth: 6 - inset, cornerHeight: 6 - inset, transform: nil)
        CATransaction.commit()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        isWorking = false
    }
}

/// v0.20.0: an NSTableView inside the scroll view does not pop the
/// delegate's context menu on synthetic (harness) right-clicks, so this
/// subclass pops it explicitly whenever the delegate offers one.
final class ContextMenuTableView: NSTableView {
    // v0.25.0: row drag & drop onto the Mailboxes panel. NSTableView's own
    // drag path never started here (no pasteboardWriterForRow call under the
    // synthetic HID drag), so the session is begun by hand on the first
    // mouseDragged past the threshold.
    private var dragStartPoint: NSPoint?
    private var dragRow = -1
    private var dragSessionStarted = false
    /// v0.25.4: the row the last plain click landed on — the anchor of a
    /// shift+click range selection.
    private var anchorRow: Int?
    /// v0.25.4: shift+↑/↓ extend the selection like shift+click does.
    /// Returning true means "handled"; anything else falls through to
    /// NSTableView's own key handling.
    var folderMenu: ((Int) -> NSMenu?)?
    var keyHandler: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if let keyHandler, keyHandler(event) { return }
        super.keyDown(with: event)
    }

    /// The shift+click anchor, for the view controller's arrow-key extension.
    var selectionAnchor: Int? {
        get { anchorRow }
        set { anchorRow = newValue }
    }

    // v0.25.2: NSTableView's own mouseDown runs a tracking loop that eats
    // every mouseDragged and never starts a drag session here (the writer
    // delegate is never consulted), so the press drives its own trackMouse
    // loop: selection up front, drag session past the threshold. Double
    // clicks stay on AppKit's path so row double-click behaviour survives.
    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        // v0.25.4: the custom press path below never calls super for plain
        // row hits, so the table never became first responder and the
        // shift+↑/↓ extension went nowhere. Claim the keyboard focus here.
        if let w = self.window, w.firstResponder !== self { w.makeFirstResponder(self) }
        let r = row(at: pt)
        dragStartPoint = event.locationInWindow
        dragRow = r
        dragSessionStarted = false
        if ProcessInfo.processInfo.environment["MEA_DBG_DND"] != nil {
            fputs("DND mouseDown row=\(r) pt=\(pt) rows=\(numberOfRows) frame=\(frame)\n", stderr)
        }
        if keyHandler == nil || event.clickCount >= 2 {
            super.mouseDown(with: event)
            return
        }
        // v0.25.4: the trackMouse loop below eats every press, so the ✓ and
        // ☆ cell buttons never saw a mouse-down — forwarding control hits
        // to AppKit keeps the whole narrow column clickable (its stated
        // purpose since v0.15.3).
        if r >= 0, let hit = hitTest(pt), hit is NSButton {
            super.mouseDown(with: event)
            return
        }
        // Preserve the full selection until a plain click is released.
        // Collapsing on mouse-down loses all but one row before the drag starts.
        let deferSelection = r >= 0 && selectedRowIndexes.count > 1 && selectedRowIndexes.contains(r)
            && event.modifierFlags.intersection([.command, .shift]).isEmpty
        if r >= 0 && !deferSelection {
            let shift = event.modifierFlags.contains(.shift)
            if shift, let anchor = anchorRow, anchor >= 0, anchor < numberOfRows {
                // v0.25.4: shift+click selects the whole range between the
                // anchor row and this one, Finder-style. selectRowIndexes
                // byExtendingSelection only unioned the rows before, which
                // is why "select a letter, shift+click another" left gaps.
                let lo = Swift.min(anchor, r)
                let hi = Swift.max(anchor, r)
                selectRowIndexes(IndexSet(Int(lo)...Int(hi)), byExtendingSelection: false)
            } else {
                if event.modifierFlags.contains(.command) && isRowSelected(r) {
                    deselectRow(r)
                } else {
                    selectRowIndexes([r], byExtendingSelection: event.modifierFlags.contains(.command))
                }
                anchorRow = r
            }
        } else if r < 0 {
            selectRowIndexes([], byExtendingSelection: false)
        }
        while let w = self.window, let e = w.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if ProcessInfo.processInfo.environment["MEA_DBG_DND"] != nil {
                fputs("DND loop type=\(e.type.rawValue)\n", stderr)
            }
            if e.type == .leftMouseUp {
                if deferSelection && r < numberOfRows {
                    selectRowIndexes([r], byExtendingSelection: false)
                    anchorRow = r
                }
                break
            }
            if !self.dragSessionStarted, let st = self.dragStartPoint {
                let dx = e.locationInWindow.x - st.x
                let dy = e.locationInWindow.y - st.y
                if dx * dx + dy * dy > 36 && self.dragRow >= 0 {
                    self.attemptDrag(with: e)
                    break
                }
            }
        }
        dragStartPoint = nil
        dragRow = -1
        dragSessionStarted = false
    }

    private func attemptDrag(with event: NSEvent) {
        if ProcessInfo.processInfo.environment["MEA_DBG_DND"] != nil {
            fputs("DND attemptDrag started=\(dragSessionStarted) row=\(dragRow)\n", stderr)
        }
        guard !dragSessionStarted,
              let st = dragStartPoint,
              let mvc = delegate as? MainViewController,
              abs(event.locationInWindow.x - st.x) + abs(event.locationInWindow.y - st.y) > 4,
              dragRow >= 0,
              let first = mvc.dragItems(forRow: dragRow).first else {
            if ProcessInfo.processInfo.environment["MEA_DBG_DND"] != nil {
                fputs("DND attemptDrag FAILED started=\(dragSessionStarted) st=\(String(describing: dragStartPoint)) ev=\(event.locationInWindow) row=\(dragRow)\n", stderr)
            }
            return
        }
        if ProcessInfo.processInfo.environment["MEA_DBG_DND"] != nil {
            fputs("DND session begin row=\(dragRow)\n", stderr)
        }
        dragSessionStarted = true
        // v0.25.6: the payload carries the WHOLE selection when the press is
        // on a selected row (one item, one line per message) — "select five,
        // drag to spam" files all five.
        let dItem = NSDraggingItem(pasteboardWriter: first)
        // v0.25.2: draggingFrame defaults to a zero-size rect and
        // beginDraggingSession throws on it — give it the dragged row's rect.
        dItem.draggingFrame = rect(ofRow: dragRow)
        beginDraggingSession(with: [dItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        dragStartPoint = nil
        dragRow = -1
        dragSessionStarted = false
        super.mouseUp(with: event)
    }

    func draggingSession(_ session: NSDraggingSession, movedToPoint point: NSPoint) {
        if ProcessInfo.processInfo.environment["MEA_DBG_DND"] != nil {
            fputs("DND movedToPoint \(point)\n", stderr)
        }
    }

    override func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if ProcessInfo.processInfo.environment["MEA_DBG_DND"] != nil {
            fputs("DND sessionEnded at \(screenPoint) op=\(operation.rawValue)\n", stderr)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        if ProcessInfo.processInfo.environment["MEA_DBG_DND"] != nil {
            fputs("DND mouseMoved flags=\(event.type.rawValue)\n", stderr)
        }
        super.mouseMoved(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if ProcessInfo.processInfo.environment["MEA_DBG_DND"] != nil {
            fputs("DND drag2 type=\(event.type.rawValue)\n", stderr)
        }
        super.mouseDragged(with: event)
        attemptDrag(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        if let folderMenu {
            let point = convert(event.locationInWindow, from: nil)
            folderMenu(row(at: point))?.popUp(positioning: nil, at: point, in: self)
            return
        }
        guard keyHandler != nil else { super.rightMouseDown(with: event); return }
        let clicked = row(at: convert(event.locationInWindow, from: nil))
        guard clicked >= 0 else { return }
        if !isRowSelected(clicked) {
            selectRowIndexes([clicked], byExtendingSelection: false)
            anchorRow = clicked
        }
        // Synthetic right-clicks never reach AppKit's own menu popup for a
        // plain NSTableView inside a scroll view here, so pop the
        // delegate's menu ourselves when one is offered (no double menu:
        // AppKit's path stays silent).
        if let mvc = delegate as? MainViewController,
           let menu = mvc.tableView(self, menuFor: event) {
            // v0.25.4 batch 8, measured with a winlist of the menu window at
            // three click positions: `popUp(at:in:)` adds the `in:` view's
            // screen origin to x, and the table is a flipped document view,
            // so table-local coordinates with `in: self` land the menu's
            // top-left within a few points of the cursor (the old window
            // coordinates with `in: nil` put it a window-width away).
            let loc = event.locationInWindow
            let p = self.convert(loc, from: nil)
            if ProcessInfo.processInfo.environment["MEA_DBG_DND"] != nil {
                fputs("MENU loc=\(loc) p=\(p) at=\(p)\n", stderr)
            }
            menu.popUp(positioning: nil, at: p, in: self)
        }
    }
}

/// v0.25.0: a label cell swallows mouseDragged, so a drag that starts on the
/// From/Subject text never reaches the table and no drag session begins.
/// These labels pass every hit back to the table view.
final class PassthroughLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// v0.25.5: the shared working-state animation for the Sync and Run
/// toolbar buttons. Both are now standard bordered items — the same
/// control type, bezel, size and glyph tint as Stop/Chat/Log/Settings —
/// and the busy state swaps `item.image` between the still glyph and
/// pre-rendered rotation frames: one vsync-locked CADisplayLink per
/// button (the macOS 14+ `NSScreen.displayLink` API), one turn in 1.1 s,
/// clockwise (the direction the v0.25.4 report asked for). The frame
/// index is computed from wall-clock time, so the turn period is exact no
/// matter the refresh rate, and the vsync cadence keeps it smooth even
/// while the main thread is busy syncing. Pre-rendered frames are what a
/// standard item can display (it has no view to carry a live layer
/// animation). Frames are template images, so the system tints them with
/// the same label colour as the still glyph in either appearance.
final class ToolbarBusySpinner {
    private let item: NSToolbarItem
    private let restImage: NSImage
    private let frames: [NSImage]
    private let period: TimeInterval
    /// Identity for the MEA_DBG_SPIN log (so a case can tell the two shared
    /// spinners apart); empty in production.
    private let tag: String
    private var displayLink: CADisplayLink?
    private var idx = 0
    private var startTime: CFTimeInterval = 0
    /// Frame budget for one turn; the display link is vsync-locked and the
    /// index is computed from wall-clock time, so one turn takes exactly
    /// `period` seconds regardless of refresh rate or main-thread load.
    static let fps: Double = 30
    static let turnDuration: TimeInterval = 1.1
    /// True while the rotation frames are being cycled.
    var spinning = false {
        didSet {
            guard oldValue != spinning else { return }
            if spinning { start() } else { stop() }
        }
    }
    init(item: NSToolbarItem, restImage: NSImage, symbol: String,
         tag: String = "", period: TimeInterval = ToolbarBusySpinner.turnDuration) {
        self.item = item
        self.restImage = restImage
        self.period = period
        self.tag = tag
        // Render the frames from the SAME unconfigured symbol image the
        // system draws for a standard item, so the busy glyph lands at the
        // exact size and tint of the still glyph.
        let base = NSImage(systemSymbolName: symbol, accessibilityDescription: "working…")
        let count = max(2, Int((Self.fps * period).rounded()))
        frames = Self.rotatedFrames(base: base, count: count)
    }
    deinit { stop() }
    private func start() {
        stop()
        guard frames.count > 1, let screen = NSScreen.main else { return }
        idx = 0
        startTime = CACurrentMediaTime()
        item.image = frames[0]
        if ProcessInfo.processInfo.environment["MEA_DBG_SPIN"] != nil { fputs("SPIN start [\(tag)] frames=\(frames.count) base=\(frames[0].size)\n", stderr) }
        // Adding the (unpaused) link to the main run loop starts it firing
        // at every vsync; it runs on the main thread, so `item.image` can
        // be set directly in the tick.
        let link = screen.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }
    /// Called on the main thread at every vsync. Computes the time-based
    /// frame index; the turn period stays exactly `period` even if the
    /// run loop drops frames under load.
    @objc private func tick(_ link: CADisplayLink) {
        let elapsed = CACurrentMediaTime() - startTime
        let n = frames.count
        let newIdx = (Int((elapsed / period) * Double(n)) % n + n) % n
        guard newIdx != idx else { return }
        idx = newIdx
        item.image = frames[newIdx]
    }
    private func stop() {
        displayLink?.invalidate()
        displayLink = nil
        idx = 0
        if ProcessInfo.processInfo.environment["MEA_DBG_SPIN"] != nil { fputs("SPIN stop [\(tag)]\n", stderr) }
        item.image = restImage
    }
    /// `count` evenly-rotated clockwise copies of `base`, each a template
    /// image the toolbar tints like any symbol.
    private static func rotatedFrames(base: NSImage?, count: Int) -> [NSImage] {
        guard let base else { return [] }
        let sz = base.size
        var out: [NSImage] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let f = NSImage(size: sz)
            f.lockFocus()
            if let ctx = NSGraphicsContext.current?.cgContext {
                // Negative angle = clockwise on screen (image space is y-up).
                ctx.translateBy(x: sz.width / 2, y: sz.height / 2)
                ctx.rotate(by: -2 * .pi * CGFloat(i) / CGFloat(count))
                ctx.translateBy(x: -sz.width / 2, y: -sz.height / 2)
            }
            base.draw(at: .zero, from: NSRect(origin: .zero, size: sz),
                      operation: .sourceOver, fraction: 1)
            f.unlockFocus()
            f.isTemplate = true
            out.append(f)
        }
        return out
    }
}

final class MainViewController: NSViewController {
    let ctx: AppContext

    private var folderTable: NSTableView!
    private var messageTable: NSTableView!
    private var searchField: NSSearchField!
    private var countLabel: NSTextField!
    // Receive-now toolbar control with circling-arrows animation (v0.24.0)
    private var receiveItem: NSToolbarItem?
    private var dbgToolbarFrames = false
    // v0.25.5: the Sync button is a standard bordered item; the busy state
    // is a frame-swapped spin (ToolbarBusySpinner), no custom view.
    private var receiveSpinner: ToolbarBusySpinner?
    private var receiveBusy = false
    // v0.25.4: the Run-now item is a glyph view too — spinning gear while
    // the agent loop works, play glyph at rest (engine state, not clicks).
    // v0.25.5: standard bordered item + ToolbarBusySpinner like Sync.
    private weak var guardedStop: GuardedStopButton?
    private var runItem: NSToolbarItem?
    private var runSpinner: ToolbarBusySpinner?
    private var runBusy = false
    private var listedRevision: UInt64 = 0
    private var updatingTables = false
    private var manualSyncStarted: CFTimeInterval?
    private var finishSyncAnimation: Task<Void, Never>?
    // Clickable column sort (v0.17.0): date newest-first is the standing
    // default; a header click re-sorts and toggles direction on repeats.
    private var defaultSort = FolderSort()
    private var sortKey = "date"
    private var sortAsc = false
    private var webView: WKWebView!
    private let readingPolicy = ReadingNetworkPolicy()
    private var sourceScroll: NSScrollView!
    private var sourceTextView: NSTextView!
    private var sourceButton: NSButton!
    private var sourceCloseButton: NSButton!
    private var viewModeButton: NSPopUpButton!     // v0.20.0 reading view mode
    private var addressChecks: [String: NSButton] = [:]
    // v0.20.0: the unified toolbar floats over the content view, so the
    // pane buttons need its height added on every layout pass.
    private var sourceButtonTopC: NSLayoutConstraint!
    private var sourceCloseButtonTopC: NSLayoutConstraint!
    private weak var rightPane: NSView?   // v0.20.0: z-order lift for the
                                           // pane controls above the webView
    private var sourceMessage: MailMessage?
    private var sourceVisible = false
    private var tableLayoutSaveTimer: Timer?
    private var layoutSaveSuppressedUntil = Date()
    /// v0.25.0: one column-resize pass at a time (see tableViewColumnDidResize).
    private var inColumnResize = false
    private var attachmentStack: NSStackView!
    private var previewContainer: NSView!
    private var previewHeight: NSLayoutConstraint!
    private var previewImageView: NSImageView!
    private var previewScroll: NSScrollView!
    private var previewTextView: NSTextView!
    private var previewInfoLabel: NSTextField!
    private var emptyLabel: NSTextField!
    private var statusField: NSTextField!
    private let activityButton = NSButton()
    private var activityLeading: NSLayoutConstraint!
    private let activityPopover = NSPopover()
    private var dailySnapshot: (day: DateInterval, revision: UInt64, folders: [String: String],
                                counts: [String: MailStore.DailyCounts])?
    private var nextFollowTime: CFTimeInterval = 0
    private struct StarBatch {
        let account: String
        let ids: Set<Int>
        var completed = 0
    }
    private var starBatches: [UUID: StarBatch] = [:]
    private var recentLesson: (account: String, title: String, expires: Date)?
    private let learningButton = NSButton()

    // UI rework 2026-12-14: column split, middle column split (messages over
    // collapsible chat + log panels — log always last), in-window settings
    // pane, divider placement.
    private var mainSplit: NSSplitView!
    private var middleStack: NSStackView!
    private var chatDivider: HairDivider!
    private var logDivider: HairDivider!
    private var chatHeightC: NSLayoutConstraint?
    private var logHeightC: NSLayoutConstraint?
    private var chatWidthC: NSLayoutConstraint?
    private var logWidthC: NSLayoutConstraint?
    private var messagesBox: NSView!
    private var chatPanel: ChatPanelView?
    private var logPanel: LogPanelView?
    private var chatVisible = false
    private var logVisible = false
    // A covered AppKit view may still supply window-level tooltips. Keep the
    // inactive pane off-window, retaining its controls and selection for return.
    private(set) var mailContent = NSView()
    private var settingsPane: SettingsPaneController?
    private var dividersPlaced = false
    private var middleDumped = false
    private var textDumped = false
    /// Drag targets centered over the native split dividers.
    private var columnLines: [SeamView] = []
    private var leftWC: NSLayoutConstraint!
    private var middleWC: NSLayoutConstraint!
    private var columnSaveTimer: Timer?
    private var statusTimer: Timer?
    private var timerItem: NSToolbarItem?
    private var previewCloseButton: NSButton!

    private var currentAccount = ""
    private var unified = false
    private var catalog = [UnifiedFolder]()
    private var mailboxTints = [String: NSColor]()
    private var accountLabels = [String: String]()
    private var messageLayoutKey: String { unified ? "messagesUnified" : "messages" }
    private var activePaths: [String: String] {
        if unified { return catalog.first { $0.key == currentFolder }?.paths ?? [:] }
        return currentAccount.isEmpty ? [:] : [currentAccount: currentFolder]
    }
    var selectedAccountID: String {
        guard unified else { return currentAccount }
        let ids = Set(selectedMessages().map(\.accountID))
        return ids.count == 1 ? (ids.first ?? "") : ""
    }
    /// One row per account header + per mailbox under it (grouped tree,
    /// v0.14.0 "support several mailboxes").
    private struct FolderRow: Equatable {
        var accountID: String
        var name: String
        var count: Int
        var isHeader: Bool
        var isStatus: Bool = false   // v0.24.0: brief per-account error note
    }
    private var folderRows: [FolderRow] = []
    private var currentFolder = "INBOX"
    private var messages: [MailMessage] = []
    private var messageIndexes = [Int: Int]()
    private var isSearchMode = false
    private var refreshTimer: Timer?

    init(ctx: AppContext) {
        self.ctx = ctx
        super.init(nibName: nil, bundle: nil)
        ctx.loop.onManualSync = { [weak self] event in
            self?.showManualSync(event)
        }
        // v0.25.3: sync edges drive the spinner immediately; the 1 Hz
        // status tick alone let the circling arrows lag the "syncing…"
        // label by up to a second.
        ctx.loop.onLessonSaved = { [weak self] account, id, spam in
            guard let self else { return }
            let title = "✓ Learned #\(id) as \(spam ? "spam" : "legitimate")"
            self.recentLesson = (account, title, Date().addingTimeInterval(15))
            if self.isViewLoaded { self.updateLearningButton() }
        }
        ctx.loop.onWorkingMessageChange = { [weak self] in
            guard let self, self.isViewLoaded else { return }
            self.followWorkingMessage()
            self.refreshWorkingRows()
        }
        ctx.loop.onSyncState = { [weak self] _ in
            guard let self, self.isViewLoaded, self.statusField != nil else { return }
            self.updateStatus()
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - View construction

    override func loadView() {
        unified = ctx.settings.settings.uiLayout.unifiedMailboxes
        let root = mailContent
        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.translatesAutoresizingMaskIntoConstraints = false
        split.delegate = self
        mainSplit = split
        root.addSubview(split)
        for _ in 0..<2 {
            let line = SeamView()
            line.wantsLayer = true
            line.layer?.backgroundColor = NSColor.clear.cgColor
            line.isHidden = true
            line.onDrag = { [weak self] view, event in self?.seamDragged(view: view, event: event) }
            line.onDragEnd = { [weak self] in self?.seamDragEnd() }
            root.addSubview(line)
            columnLines.append(line)
        }
        // Window border grab strips: the panes' cursor rects otherwise cover
        // the resize zone at the left/right edges (v0.14.2).
        for isLeft in [true, false] {
            let edge = EdgeGrabView()
            edge.isLeftEdge = isLeft
            edge.onDrag = { [weak self] v, e in self?.edgeDragged(view: v, event: e) }
            edge.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(edge)
            NSLayoutConstraint.activate([
                edge.widthAnchor.constraint(equalToConstant: 6),
                edge.topAnchor.constraint(equalTo: root.topAnchor),
                edge.bottomAnchor.constraint(equalTo: root.bottomAnchor),
                isLeft ? edge.leadingAnchor.constraint(equalTo: root.leadingAnchor)
                       : edge.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            ])
        }

        // Left pane: grouped mailbox tree (one header per account).
        let left = NSVisualEffectView()
        left.material = .sidebar
        left.blendingMode = .behindWindow
        folderTable = makeTableView()
        (folderTable as? ContextMenuTableView)?.folderMenu = { [weak self] in self?.folderContextMenu(row: $0) }
        folderTable.dataSource = self
        folderTable.delegate = self
        folderTable.registerForDraggedTypes([MainViewController.meaMessage])
        folderTable.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        let nameCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        nameCol.title = "Mailboxes"
        let countCol = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("count"))
        countCol.title = "Mail"
        countCol.width = 40
        folderTable.addTableColumn(nameCol)
        folderTable.addTableColumn(countCol)
        folderTable.rowHeight = 30
        applySavedTableLayout(folderTable, key: "folders")
        nameCol.minWidth = 72
        countCol.minWidth = 44
        countCol.maxWidth = 64
        countCol.headerCell.alignment = .right
        folderTable.usesAlternatingRowBackgroundColors = false
        folderTable.backgroundColor = .clear
        folderTable.selectionHighlightStyle = .regular
        let folderScroll = NSScrollView()
        folderScroll.translatesAutoresizingMaskIntoConstraints = false
        folderScroll.documentView = folderTable
        folderScroll.hasVerticalScroller = true
        folderScroll.drawsBackground = false
        folderScroll.autohidesScrollers = true
        left.addSubview(folderScroll)
        let mode = NSSegmentedControl(images: [
            NSImage(systemSymbolName: "tray.2", accessibilityDescription: "Separate mailboxes")!,
            NSImage(systemSymbolName: "tray.full", accessibilityDescription: "Unified mailbox")!
        ], trackingMode: .selectOne, target: self, action: #selector(changeMailboxMode(_:)))
        mode.identifier = .init("mailboxMode")
        mode.controlSize = .small
        mode.segmentStyle = .rounded
        mode.selectedSegment = unified ? 1 : 0
        mode.setToolTip("Separate mailboxes", forSegment: 0)
        mode.setToolTip("Unified mailbox", forSegment: 1)
        mode.setAccessibilityLabel("Mailbox view")
        for i in 0...1 { mode.setWidth(32, forSegment: i) }
        mode.translatesAutoresizingMaskIntoConstraints = false
        left.addSubview(mode)
        let cleanup = NSButton(image: NSImage(systemSymbolName: "trash", accessibilityDescription: "Empty Trash & Junk")!,
                               target: self, action: #selector(emptyWasteFolders(_:)))
        cleanup.setAccessibilityLabel("Empty Trash & Junk…")
        cleanup.controlSize = .small
        cleanup.bezelStyle = .rounded
        cleanup.toolTip = "Review and permanently empty Trash, Junk and Spam across all IMAP accounts"
        cleanup.translatesAutoresizingMaskIntoConstraints = false
        left.addSubview(cleanup)

        // Middle pane: message list (+ empty-state label) stacked over a
        // collapsible chat panel — two arranged subviews of a horizontal
        // (stacked) split view; the chat panel is detached while closed.
        messagesBox = NSView()
        messageTable = makeTableView()
        messageTable.dataSource = self
        messageTable.delegate = self
        // v0.25.4: shift+↑/↓ extend the selection from the click anchor,
        // the same range shift+click produces.
        (messageTable as? ContextMenuTableView)?.keyHandler = { [weak self] ev in
            guard let self else { return false }
            if [51, 117].contains(ev.keyCode),
               ev.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                // Delete in Trash must never invoke the separate Empty Trash action.
                if self.unified {
                    if !ev.isARepeat && self.currentFolder != "Trash" { self.moveSelected(to: "Trash", learn: false) }
                } else if !ev.isARepeat, let trash = self.ctx.sync.trashMailbox(accountID: self.currentAccount),
                   trash != self.currentFolder {
                    self.moveSelected(to: trash, learn: false)
                }
                return true
            }
            return self.extendSelectionWithArrows(ev)
        }
        messageTable.setDraggingSourceOperationMask(.move, forLocal: true)
        messageTable.setDraggingSourceOperationMask([], forLocal: false)
        // See folderTable: user-resized widths win over any auto-stretch.
        messageTable.columnAutoresizingStyle = .noColumnAutoresizing
        messageTable.usesAlternatingRowBackgroundColors = false
        messageTable.selectionHighlightStyle = .regular
        // The agent checkbox and the Attention star get short headers (the
        // columns are narrow); the ID column (v0.15.0) shows the app-assigned
        // hex short id — the same handle the chat accepts as "#1A".
        configureMessageColumns()
        // v0.25.4: the default sort is date-descending; the header must
        // already carry the arrow on the very first frame (the report:
        // "the Date header has no sort symbol" on a fresh launch).
        updateHeaderArrows()
        for id in ["from", "to"] {
            let button = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleAddress(_:)))
            button.toolTip = id == "from" ? "Show sender addresses instead of names" : "Show recipient addresses instead of names"
            button.setAccessibilityLabel(button.toolTip)
            button.state = (id == "from" ? ctx.settings.settings.fromEmailFirst : ctx.settings.settings.toEmailOnly) ? .on : .off
            button.controlSize = .small
            addressChecks[id] = button
            messageTable.headerView?.addSubview(button)
        }
        layoutAddressChecks()
        // A single click handler prevents a second toggle via header-cell actions.
        if let hv = messageTable.headerView {
            let g = NSClickGestureRecognizer(target: self,
                                             action: #selector(headerGesture(_:)))
            hv.addGestureRecognizer(g)
        }
        messageTable.rowHeight = 27
        let msgScroll = NSScrollView()
        msgScroll.translatesAutoresizingMaskIntoConstraints = false
        msgScroll.documentView = messageTable
        msgScroll.hasVerticalScroller = true
        NotificationCenter.default.addObserver(self, selector: #selector(mailScrollEnded),
            name: NSScrollView.didEndLiveScrollNotification, object: msgScroll)
        NotificationCenter.default.addObserver(self, selector: #selector(userScrolledMail),
            name: NSScrollView.didLiveScrollNotification, object: msgScroll)
        // No width pin, no stretch: the table follows the pane via its
        // .width autoresizing mask, columns keep their user-given widths,
        // and overflow gets a horizontal scroller instead of a silently
        // widened last column (v0.15.1).
        msgScroll.hasHorizontalScroller = true
        messagesBox.addSubview(msgScroll)
        emptyLabel = NSTextField(labelWithString: "No messages")
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.alignment = .center
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.isHidden = true
        messagesBox.addSubview(emptyLabel)
        // Middle column: a manual vertical stack with hairline drag
        // dividers between the message list and the optional chat/log
        // panels (log always last). NSSplitView's free layout kept
        // collapsing the panels to their minima; explicit height
        // constraints on a stack view are deterministic.
        chatDivider = HairDivider()
        logDivider = HairDivider()
        middleStack = NSStackView()
        middleStack.orientation = .vertical
        middleStack.translatesAutoresizingMaskIntoConstraints = false
        middleStack.spacing = 1
        // Fill the column: the default centerX alignment centers every panel
        // at its fitting width, which left dead margins on the log/chat panels.
        middleStack.alignment = .width
        middleStack.setHuggingPriority(.defaultLow, for: .vertical)
        messagesBox.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        chatDivider.onDrag = { [weak self] delta in self?.dragMiddleDivider(delta, which: .chat) }
        logDivider.onDrag = { [weak self] delta in self?.dragMiddleDivider(delta, which: .log) }
        chatDivider.onDragEnd = { [weak self] in self?.saveMiddleSizes() }
        logDivider.onDragEnd = { [weak self] in self?.saveMiddleSizes() }
        messagesBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true

        // Right pane: attachments bar + sanitized-HTML reading pane.
        let right = NSView()
        attachmentStack = NSStackView()
        attachmentStack.translatesAutoresizingMaskIntoConstraints = false
        attachmentStack.orientation = .horizontal
        attachmentStack.spacing = 8
        attachmentStack.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        attachmentStack.isHidden = true
        // v0.25.4: clip the strip to its own width so overflow chips are cut
        // instead of running under the floating pane buttons.
        attachmentStack.wantsLayer = true
        attachmentStack.clipsToBounds = true
        right.addSubview(attachmentStack)
        // Attachment preview pane (v0.9.0): hidden strip between the
        // attachment chips and the reading pane; height animates 0 ↔ 200.
        previewContainer = NSView()
        previewContainer.translatesAutoresizingMaskIntoConstraints = false
        previewContainer.isHidden = true
        previewContainer.wantsLayer = true
        previewContainer.layer?.backgroundColor =
            NSColor.controlBackgroundColor.withAlphaComponent(0.6).cgColor
        right.addSubview(previewContainer)
        previewCloseButton = NSButton()
        previewCloseButton.isBordered = false
        previewCloseButton.image = NSImage(systemSymbolName: "xmark.circle.fill",
                                           accessibilityDescription: "Close preview")
        previewCloseButton.contentTintColor = .secondaryLabelColor
        previewCloseButton.target = self
        previewCloseButton.action = #selector(closePreview)
        previewCloseButton.toolTip = "Close preview"
        previewCloseButton.translatesAutoresizingMaskIntoConstraints = false
        previewContainer.addSubview(previewCloseButton)
        // Raw-source view (v0.15.0): a small "{ }" button at the top-right of
        // the reading pane swaps the whole pane for the RFC 5322 blob; the X
        // at the same spot puts the rendered message back.
        sourceScroll = NSScrollView()
        sourceScroll.translatesAutoresizingMaskIntoConstraints = false
        sourceScroll.hasVerticalScroller = true
        sourceScroll.isHidden = true
        sourceTextView = NSTextView()
        sourceTextView.isEditable = false
        sourceTextView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        sourceScroll.documentView = sourceTextView
        right.addSubview(sourceScroll)
        sourceButton = NSButton()
        sourceButton.isBordered = false
        if let img = NSImage(systemSymbolName: "curlybraces",
                             accessibilityDescription: "Show source") {
            sourceButton.image = img
        } else {
            sourceButton.title = "{ }"
        }
        sourceButton.contentTintColor = .secondaryLabelColor
        // v0.20.0: the "{ }" and the source-close X were symbol-default
        // small; 16 pt symbols in a 28x24 hit area read at a distance.
        if let img = sourceButton.image {
            sourceButton.image = img.withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: 16, weight: .regular)) ?? img
        }
        sourceButton.target = self
        sourceButton.action = #selector(showSource)
        sourceButton.toolTip = "Show the raw source of this message"
        sourceButton.translatesAutoresizingMaskIntoConstraints = false
        rightPane = right
        right.addSubview(sourceButton)
        sourceCloseButton = NSButton()
        sourceCloseButton.isBordered = false
        sourceCloseButton.image = NSImage(systemSymbolName: "xmark.circle.fill",
                                          accessibilityDescription: "Close source")
        sourceCloseButton.contentTintColor = .secondaryLabelColor
        if let img = sourceCloseButton.image {
            sourceCloseButton.image = img.withSymbolConfiguration(
                NSImage.SymbolConfiguration(pointSize: 16, weight: .regular)) ?? img
        }
        sourceCloseButton.target = self
        sourceCloseButton.action = #selector(closeSource)
        sourceCloseButton.toolTip = "Close the source view"
        sourceCloseButton.isHidden = true
        sourceCloseButton.translatesAutoresizingMaskIntoConstraints = false
        right.addSubview(sourceCloseButton)
        // v0.20.0: view mode selector beside the source button — the reading
        // pane is a document viewer, not a browser, so the mode is a setting.
        viewModeButton = NSPopUpButton(frame: .zero, pullsDown: false)
        viewModeButton.translatesAutoresizingMaskIntoConstraints = false
        viewModeButton.toolTip = "How the reading pane renders the message"
        for case let mode in ReadingViewMode.allCases {
            viewModeButton.addItem(withTitle: mode.title)
            viewModeButton.lastItem?.toolTip = mode.explanation
        }
        let current = ReadingViewMode.parse(ctx.settings.settings.readingViewMode)
        viewModeButton.selectItem(withTitle: current.title)
        viewModeButton.toolTip = current.explanation
        viewModeButton.target = self
        viewModeButton.action = #selector(viewModeChanged(_:))
        right.addSubview(viewModeButton)
        previewHeight = previewContainer.heightAnchor.constraint(equalToConstant: 0)
        previewImageView = NSImageView()
        previewImageView.translatesAutoresizingMaskIntoConstraints = false
        previewImageView.imageScaling = .scaleProportionallyUpOrDown
        previewImageView.isHidden = true
        previewContainer.addSubview(previewImageView)
        previewScroll = NSScrollView()
        previewScroll.translatesAutoresizingMaskIntoConstraints = false
        previewScroll.hasVerticalScroller = true
        previewScroll.isHidden = true
        previewTextView = NSTextView()
        previewTextView.isEditable = false
        previewTextView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        previewScroll.documentView = previewTextView
        previewContainer.addSubview(previewScroll)
        previewInfoLabel = NSTextField(labelWithString: "")
        previewInfoLabel.translatesAutoresizingMaskIntoConstraints = false
        previewInfoLabel.isHidden = true
        previewInfoLabel.font = .systemFont(ofSize: 11)
        previewInfoLabel.textColor = .secondaryLabelColor
        previewContainer.addSubview(previewInfoLabel)
        // Raise the close button above the scroll view / text view so the X
        // stays visible over preview content (added first, otherwise painted
        // over by the opaque text background).
        previewContainer.addSubview(previewCloseButton)
        webView = WKWebView(frame: .zero, configuration: ReadingNetworkPolicy.configuration())
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.clipsToBounds = true
        webView.navigationDelegate = self
        // The web document's minimum width must not stretch the window: the
        // reading pane is the split view's remainder, so anything with a
        // required/intrinsic width here becomes a required window width.
        webView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        webView.setContentHuggingPriority(.defaultLow, for: .horizontal)
        right.addSubview(webView)

        // Status line.
        statusField = NSTextField(labelWithString: "")
        statusField.translatesAutoresizingMaskIntoConstraints = false
        statusField.font = .systemFont(ofSize: 12, weight: .medium)
        statusField.textColor = .secondaryLabelColor
        statusField.lineBreakMode = .byTruncatingTail
        statusField.identifier = .init("folderStatus")
        statusField.setContentCompressionResistancePriority(.init(600), for: .horizontal)
        root.addSubview(statusField)
        activityButton.translatesAutoresizingMaskIntoConstraints = false
        activityButton.isBordered = false
        activityButton.title = ""
        activityButton.font = .systemFont(ofSize: 12, weight: .semibold)
        activityButton.contentTintColor = .controlAccentColor
        activityButton.lineBreakMode = .byTruncatingTail
        activityButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        activityButton.target = self
        activityButton.action = #selector(showRunActivity)
        activityButton.identifier = .init("runActivity")
        root.addSubview(activityButton)
        activityLeading = activityButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 440)
        learningButton.translatesAutoresizingMaskIntoConstraints = false
        learningButton.bezelStyle = .inline
        learningButton.controlSize = .small
        learningButton.setContentCompressionResistancePriority(.init(800), for: .horizontal)
        learningButton.lineBreakMode = .byTruncatingTail
        learningButton.title = "Learning"
        learningButton.target = self
        learningButton.action = #selector(showLearning)
        learningButton.toolTip = "Review recent lessons and see which ones guide the next decision"
        root.addSubview(learningButton)

        // Search field (created here, not lazily in the toolbar delegate —
        // selection changes can fire before the toolbar builds its items).
        searchField = NSSearchField()
        searchField.toolTip = "Search this folder by text or #ID. Click the magnifying glass to filter."
        let filters = NSMenu()
        for (title, token) in [("Pending", "is:pending"), ("Done", "is:done"),
                               ("Starred", "is:starred"), ("Downloaded attachments", "has:attachment"),
                               ("Clear search", "")] {
            if token.isEmpty { filters.addItem(.separator()) }
            let item = filters.addItem(withTitle: title, action: #selector(applySearchFilter(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = token
        }
        searchField.searchMenuTemplate = filters
        searchField.placeholderString = "Search or filter"
        searchField.target = self
        searchField.action = #selector(searchChanged)
        countLabel = NSTextField(labelWithString: "")
        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        countLabel.textColor = .secondaryLabelColor
        countLabel.alignment = .right
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([countLabel.widthAnchor.constraint(equalToConstant: 120)])

        split.addArrangedSubview(left)
        split.addArrangedSubview(middleStack)
        split.addArrangedSubview(right)
        let leftMin = left.widthAnchor.constraint(greaterThanOrEqualToConstant: 150)
        leftMin.priority = .required
        let middleMin = middleStack.widthAnchor.constraint(greaterThanOrEqualToConstant: 320)
        middleMin.priority = .required
        let rightMin = right.widthAnchor.constraint(greaterThanOrEqualToConstant: 280)
        rightMin.priority = .required
        leftWC = left.widthAnchor.constraint(equalToConstant: 190)
        leftWC.priority = NSLayoutConstraint.Priority(999)
        middleWC = middleStack.widthAnchor.constraint(equalToConstant: 560)
        middleWC.priority = NSLayoutConstraint.Priority(999)
        // The right pane stays free: its width is the split view's remainder.
        // A required equality on it pinned the sum of the panes — and with it
        // the window width — so dragging the left divider resized the window.
        // v0.20.0: named so viewDidLayout can push them below the toolbar.
        let sbTop = sourceButton.topAnchor.constraint(equalTo: right.topAnchor, constant: 4)
        let scTop = sourceCloseButton.topAnchor.constraint(equalTo: right.topAnchor, constant: 4)
        sourceButtonTopC = sbTop
        sourceCloseButtonTopC = scTop
        // Reserve the controls' full height even when the attachment strip is empty.
        let astTop = attachmentStack.topAnchor.constraint(equalTo: sourceButton.bottomAnchor, constant: 6)
        let attTrailConstraint = attachmentStack.trailingAnchor.constraint(
            equalTo: right.trailingAnchor, constant: -6)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: split.topAnchor),
            root.leadingAnchor.constraint(equalTo: split.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: split.trailingAnchor),

            folderScroll.topAnchor.constraint(equalTo: left.topAnchor, constant: 8),
            folderScroll.leadingAnchor.constraint(equalTo: left.leadingAnchor),
            folderScroll.trailingAnchor.constraint(equalTo: left.trailingAnchor),
            folderScroll.bottomAnchor.constraint(equalTo: cleanup.topAnchor, constant: -6),
            mode.leadingAnchor.constraint(equalTo: left.leadingAnchor, constant: 8),
            mode.centerYAnchor.constraint(equalTo: cleanup.centerYAnchor),
            cleanup.leadingAnchor.constraint(greaterThanOrEqualTo: mode.trailingAnchor, constant: 4),
            cleanup.widthAnchor.constraint(equalToConstant: 30),
            cleanup.trailingAnchor.constraint(equalTo: left.trailingAnchor, constant: -8),
            cleanup.bottomAnchor.constraint(equalTo: left.bottomAnchor, constant: -9),

            msgScroll.topAnchor.constraint(equalTo: messagesBox.topAnchor),
            msgScroll.leadingAnchor.constraint(equalTo: messagesBox.leadingAnchor),
            msgScroll.trailingAnchor.constraint(equalTo: messagesBox.trailingAnchor),
            msgScroll.bottomAnchor.constraint(equalTo: messagesBox.bottomAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: messagesBox.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: messagesBox.centerYAnchor),

            attachmentStack.leadingAnchor.constraint(equalTo: right.leadingAnchor),
            astTop,
            // v0.25.4: the view-mode popup and the { } / ✕ buttons float over
            // the pane's top-right; without this the chips ran under them and
            // the strip overlapped the drop-down on multi-attachment mail.
            // Low priority on purpose: as a required constraint the chip row
            // raised the window's content minimum and case 12's 1200 pt
            // resize landed on 1217 instead.
            attTrailConstraint,
            previewContainer.topAnchor.constraint(equalTo: attachmentStack.bottomAnchor),
            previewContainer.leadingAnchor.constraint(equalTo: right.leadingAnchor),
            previewContainer.trailingAnchor.constraint(equalTo: right.trailingAnchor),
            previewHeight,
            previewCloseButton.topAnchor.constraint(equalTo: previewContainer.topAnchor, constant: 4),
            previewCloseButton.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -6),
            previewImageView.topAnchor.constraint(equalTo: previewContainer.topAnchor, constant: 8),
            previewImageView.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 8),
            previewImageView.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -8),
            previewImageView.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor, constant: -8),
            previewScroll.topAnchor.constraint(equalTo: previewContainer.topAnchor, constant: 8),
            previewScroll.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 8),
            previewScroll.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -8),
            previewScroll.bottomAnchor.constraint(equalTo: previewContainer.bottomAnchor, constant: -8),
            previewInfoLabel.topAnchor.constraint(equalTo: previewContainer.topAnchor, constant: 8),
            previewInfoLabel.leadingAnchor.constraint(equalTo: previewContainer.leadingAnchor, constant: 10),
            previewInfoLabel.trailingAnchor.constraint(equalTo: previewContainer.trailingAnchor, constant: -10),
            webView.topAnchor.constraint(equalTo: previewContainer.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: right.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: right.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: right.bottomAnchor),
            sourceScroll.topAnchor.constraint(equalTo: sourceCloseButton.bottomAnchor, constant: 6),
            sourceScroll.leadingAnchor.constraint(equalTo: right.leadingAnchor),
            sourceScroll.trailingAnchor.constraint(equalTo: right.trailingAnchor),
            sourceScroll.bottomAnchor.constraint(equalTo: right.bottomAnchor),
            sbTop,
            sourceButton.trailingAnchor.constraint(equalTo: right.trailingAnchor, constant: -6),
            scTop,
            sourceCloseButton.trailingAnchor.constraint(equalTo: right.trailingAnchor, constant: -6),
            sourceButton.widthAnchor.constraint(equalToConstant: 34),
            sourceButton.heightAnchor.constraint(equalToConstant: 28),
            sourceCloseButton.widthAnchor.constraint(equalToConstant: 34),
            sourceCloseButton.heightAnchor.constraint(equalToConstant: 28),
            viewModeButton.centerYAnchor.constraint(equalTo: sourceButton.centerYAnchor),
            viewModeButton.trailingAnchor.constraint(equalTo: sourceButton.leadingAnchor, constant: -6),

            statusField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            statusField.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -14),
            activityLeading,
            activityButton.centerYAnchor.constraint(equalTo: statusField.centerYAnchor),
            learningButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            learningButton.centerYAnchor.constraint(equalTo: statusField.centerYAnchor),
            statusField.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -6),
            mainSplit.bottomAnchor.constraint(equalTo: statusField.topAnchor, constant: -4),
            leftMin,
            middleMin,
            rightMin,
            leftWC,
            middleWC,
        ] )
        // The window adopts the content view's frame — give it a real one,
        // otherwise the window collapses to the constraint minimums.
        root.frame = NSRect(x: 0, y: 0, width: 1250, height: 780)
        relayoutMiddlePanels()
        let host = NSView(frame: root.frame)
        root.autoresizingMask = [.width, .height]
        host.addSubview(root)
        self.view = host
    }

    override func viewWillLayout() {
        super.viewWillLayout()
        layoutStatusBar()
    }

    private func layoutStatusBar() {
        guard let activityLeading, let root = statusField.superview else { return }
        let gap: CGFloat = 14
        let right = root.bounds.width - gap
        let greyEnd = gap + ceil(statusField.intrinsicContentSize.width)
        let blueWidth = ceil(activityButton.intrinsicContentSize.width)
        let learningWidth = ceil(learningButton.intrinsicContentSize.width)
        let preferred = max(440, greyEnd + gap)
        // Drop Learning before squeezing the link towards the grey text.
        // Measure hidden controls too so widening the window restores them.
        let hasActivity = !activityButton.title.isEmpty
        let spaceNeeded = hasActivity ? preferred + blueWidth : greyEnd
        learningButton.isHidden = spaceNeeded + gap + learningWidth > right
        let x = min(preferred, right - blueWidth)
        activityButton.isHidden = !hasActivity || x < greyEnd + gap
        let position = activityButton.isHidden ? gap : x
        if activityLeading.constant != position { activityLeading.constant = position }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard mailContent.superview != nil else { return }
        if ProcessInfo.processInfo.environment["MEA_DBG_TOOLBAR"] != nil,
           !dbgToolbarFrames, let tb = view.window?.toolbar,
           tb.items.count > 0 {
            dbgToolbarFrames = true
            for it in tb.items {
                let v = it.view
                fputs("[toolbar] \(it.itemIdentifier.rawValue) view=\(v.map { String(describing: $0.frame) } ?? "nil")\n", stderr)
            }
        }
        placeColumnDividerLines()
        // The From header checkbox tracks the column's x on every layout
        // pass (v0.20.0); it is one frame write, so the cost is nil.
        layoutAddressChecks()
        // v0.20.0: the unified toolbar floats over the content view; keep
        // the pane's source/close buttons clear of it.
        // The webView / source scroll are added after the pane buttons and
        // would cover them: lift the controls on every layout pass.
        if let rp = rightPane {
            // Re-adding moves a subview to the front of the z-order.
            rp.addSubview(sourceButton)
            rp.addSubview(sourceCloseButton)
            rp.addSubview(viewModeButton)
        }
        if let win = view.window, sourceButtonTopC != nil {
            // contentView can extend under the unified toolbar; the delta
            // between the content view's top and the content-layout-rect top
            // is exactly the toolbar band (0 when the view starts below it).
            let tbH = max(0, view.frame.maxY - win.contentLayoutRect.maxY)
            let off = max(4, tbH + 4)
            if sourceButtonTopC.constant != off {
                sourceButtonTopC.constant = off
                sourceCloseButtonTopC.constant = off
            }
        }
        if !dividersPlaced, mainSplit.bounds.width > 400 {
            let u = ctx.settings.settings.uiLayout
            leftWC.constant = CGFloat(u.columnWidth1)
            middleWC.constant = CGFloat(u.columnWidth2)
            dividersPlaced = true
        }
    }

    /// The seam line drives the split position itself: NSSplitView's own
    /// divider drag re-resolves every pane on mouseDown (the jump and
    /// snap-back), while setPosition moves exactly one boundary.
    private func seamDragged(view: SeamView, event: NSEvent) {
        guard let i = columnLines.firstIndex(where: { $0 === view }),
              mainSplit.arrangedSubviews.count >= 3 else { return }
        let x = mainSplit.convert(event.locationInWindow, from: nil).x - mainSplit.dividerThickness / 2
        let panes = mainSplit.arrangedSubviews
        let gap = mainSplit.dividerThickness
        if i == 0 {
            let edge = panes[1].frame.maxX
            let left = max(150, min(x, edge - gap - 320))
            leftWC.constant = left
            middleWC.constant = max(320, edge - left - gap)
        } else {
            leftWC.constant = panes[0].frame.width
            let start = leftWC.constant + gap
            middleWC.constant = max(320, min(x, mainSplit.bounds.width - gap - 280) - start)
        }
        self.view.layoutSubtreeIfNeeded()
        placeColumnDividerLines()
    }

    private func seamDragEnd() {
        scheduleColumnDividerSave()
    }

    @objc private func endUserResize() {
        (NSApp.delegate as? AppDelegate)?.userResizing = false
        (NSApp.delegate as? AppDelegate)?.resetClampBudget()
    }

    /// Border drag: resize the window from the left or right edge, keeping
    /// the content minimum and the screen's visible frame as limits.
    private func edgeDragged(view: EdgeGrabView, event: NSEvent) {
        guard let w = view.window else { return }
        // Opt out of the windowDidResize clamp while the user drags an edge
        // (v0.14.6); it resets 0.25 s after the last drag event.
        (NSApp.delegate as? AppDelegate)?.userResizing = true
        NSObject.cancelPreviousPerformRequests(withTarget: self,
                                              selector: #selector(endUserResize), object: nil)
        perform(#selector(endUserResize), with: nil, afterDelay: 0.25)
        let screenX = w.frame.minX + view.convert(event.locationInWindow, from: nil).x
        var f = w.frame
        let minWidth = max(w.minSize.width, 900)
        // Capture the edges first: NSRect.maxX/minX recompute from the
        // mutated origin, which silently froze the width at its old value.
        let edgeL = f.minX
        let edgeR = f.maxX
        let vf = NSScreen.main?.visibleFrame
        if view.isLeftEdge {
            var x = min(screenX, edgeR - minWidth)
            if let vf { x = max(x, edgeR - vf.width) }
            f.origin.x = x
            f.size.width = edgeR - x
        } else {
            var width = screenX - edgeL
            width = max(width, minWidth)
            if let vf { width = min(width, vf.maxX - edgeL) }
            f.size.width = width
        }
        if let vf {
            f.size.width = min(f.size.width, vf.width)
            f.origin.x = min(max(f.origin.x, vf.minX), vf.maxX - f.size.width)
        }
        w.setFrame(f, display: true)
    }

    /// Bold black lines over the two column seams, following the split view.
    private func placeColumnDividerLines() {
        guard columnLines.count == 2,
              mainSplit.arrangedSubviews.count >= 3,
              mainSplit.window != nil else { return }
        let f = mainSplit.arrangedSubviews.prefix(3).map { $0.frame }
        if f[0].width <= 1 {
            // The split view has not laid out its panes yet; retry next pass.
            DispatchQueue.main.async { [weak self] in self?.placeColumnDividerLines() }
            return
        }
        let seams = [f[0].maxX, f[1].maxX]
        for (i, line) in columnLines.enumerated() {
            line.isHidden = false
            line.frame = NSRect(x: mainSplit.frame.minX + seams[i] - 5,
                                y: mainSplit.frame.minY,
                                width: 11, height: mainSplit.frame.height)
        }
    }

    private func scheduleColumnDividerSave() {
        columnSaveTimer?.invalidate()
        columnSaveTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: false) { [weak self] _ in
            guard let self, self.mainSplit.arrangedSubviews.count >= 3 else { return }
            let f = self.mainSplit.arrangedSubviews
            let w1 = Double(f[0].frame.width)
            let w2 = Double(f[1].frame.width)
            try? self.ctx.settings.update {
                $0.uiLayout.columnWidth1 = w1
                $0.uiLayout.columnWidth2 = w2
            }
        }
    }

    /// Persist chat/log panel heights after a divider drag (mouse-up).
    private func saveMiddleSizes() {
        let ch = chatHeightC.map { Double($0.constant) }
        let lh = logHeightC.map { Double($0.constant) }
        try? ctx.settings.update { s in
            if let ch { s.uiLayout.chatHeight = ch }
            if let lh { s.uiLayout.logHeight = lh }
        }
    }

    /// Drag a hairline divider: the pane above shrinks/grows with the mouse.
    /// `deltaY` is in stack coordinates (flipped: positive = downward).
    private enum MiddleDivider { case chat, log }

    private func dragMiddleDivider(_ deltaY: CGFloat, which: MiddleDivider) {
        let h = middleStack.bounds.height
        // Each divider band is 9 pt plus the stack's 1 pt spacing.
        let dividers: CGFloat = ((chatVisible ? 1 : 0) + (logVisible ? 1 : 0)) * 10
        let free = h - dividers
        let logH = logVisible ? (logPanel?.bounds.height ?? 200) : 0
        let chatH = chatVisible ? (chatPanel?.bounds.height ?? 240) : 0
        switch which {
        case .chat:
            guard let c = chatHeightC else { return }
            let maxChat = free - logH - 120
            c.constant = min(max(140, chatH - deltaY), max(140, maxChat))
        case .log:
            guard let c = logHeightC else { return }
            let maxLog = free - chatH - 120
            c.constant = min(max(120, logH - deltaY), max(120, maxLog))
        }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        // The toolbar must be attached once the window exists (viewDidLoad
        // runs before the window is attached when using contentViewController).
        if view.window?.toolbar == nil,
           ProcessInfo.processInfo.environment["MEA_NOTOOLBAR"] != "1" {
            let tb = NSToolbar(identifier: "MainToolbar")
            tb.delegate = self
            tb.displayMode = .iconOnly
            tb.allowsUserCustomization = false
            view.window?.toolbar = tb
            // With a toolbar attached, the window server's own title-bar
            // double click never reaches windowShouldZoom (the toolbar view
            // swallows it), so the zoom gesture is recognised explicitly
            // (v0.15.2).
            let dc = NSClickGestureRecognizer(target: self,
                                               action: #selector(titlebarDoubleClicked))
            dc.numberOfClicksRequired = 2
            if let titlebarView = view.window?.standardWindowButton(.closeButton)?.superview {
                titlebarView.addGestureRecognizer(dc)
            }
        }
    }

    @objc private func titlebarDoubleClicked() {
        NSLog("TB-DBLCLICK")
        view.window?.performZoom(nil)
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if ProcessInfo.processInfo.environment["MEA_DBG_TICK"] != nil { fputs("VIEW didAppear\n", stderr) }
        if ProcessInfo.processInfo.environment["MEA_DBG_VIEWS"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                guard let self else { return }
                func walk(_ v: NSView, _ d: Int) {
                    let f = v.frame
                    let img = (v as? NSImageView)?.image != nil ? " IMG" : ""
                    fputs(String(repeating: "  ", count: d) + "\(type(of: v)) \(Int(f.origin.x)),\(Int(f.origin.y)) \(Int(f.width))x\(Int(f.height))\(img)\n", stderr)
                    for s in v.subviews { walk(s, d + 1) }
                }
                fputs("=== VIEW TREE ===\n", stderr)
                if let w = self.view.window, let tf = w.contentView?.superview { walk(tf, 0) }
                fputs("=== END ===\n", stderr)
            }
        }
        if MailStoreSupportDirectory.isTest, ProcessInfo.processInfo.environment["MEA_TEXTDUMP"] != nil {
            NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] e in
                guard let s = self, let hv = s.view.hitTest(s.view.convert(e.locationInWindow, from: nil)) else { return e }
                fputs("CLICKAT|loc=\(Int(e.locationInWindow.x)),\(Int(e.locationInWindow.y))|hit=\(type(of: hv))\n", stderr)
                return e
            }
        }
        if ProcessInfo.processInfo.environment["MEA_SORTCLICK"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                guard let s = self, s.messageTable.tableColumns.count > 4 else { return }
                let hc = s.messageTable.tableColumns[4].headerCell
                fputs("PROGCLICK|\(String(describing: hc.identifier))\n", stderr)
                s.applySort(s.messageTable.tableColumns[4].identifier.rawValue)
            }
        }
        // Harness hook: seed the column sort (MEA_SORT="subject:asc") so cases
        // can assert ordering without clicking headers.
        if let sp = ProcessInfo.processInfo.environment["MEA_SORT"], !sp.isEmpty {
            let parts = sp.split(separator: ":")
            if !parts.isEmpty { defaultSort.column = String(parts[0]) }
            if parts.count > 1 { defaultSort.ascending = String(parts[1]).lowercased() == "asc" }
        }
        refreshAll()
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            if ProcessInfo.processInfo.environment["MEA_DBG_TICK"] != nil { fputs("TICK refreshAll\n", stderr) }
            self?.refreshAll()
        }
        RunLoop.main.add(refreshTimer!, forMode: .common)
        // 1 Hz status tick: the countdown to the next timer fire (v0.14.6).
        statusTimer?.invalidate()
        statusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.updateStatus()
        }
        RunLoop.main.add(statusTimer!, forMode: .common)
        // Harness hook: exercise the drag & drop wiring end to end (the
        // synthetic HID drag never emits mouseDragged, so a self-test
        // drives validateDrop/acceptDrop directly) — v0.25.0. v0.25.6: the
        // value is the ROW COUNT — MEA_DND_TEST=2 selects rows 0…1 and
        // drags them, so the multi-select payload (one line per row) is
        // exercised through the same drop handlers.
        if MailStoreSupportDirectory.isTest, let dndArg = ProcessInfo.processInfo.environment["MEA_DND_TEST"] {
            let rowCount = max(Int(dndArg) ?? 1, 1)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                guard let self else { return }
                let n = min(rowCount, self.messages.count)
                if n > 1 {
                    self.messageTable.selectRowIndexes(IndexSet(0..<n), byExtendingSelection: false)
                }
                guard let item = self.dragItems(forRow: 0).first,
                      let str = item.string(forType: MainViewController.meaMessage) else {
                    fputs("DND-TEST no writer item\n", stderr)
                    return
                }
                let dndUids = Self.dragLines(str).compactMap { Int($0.components(separatedBy: "|")[1]) }
                fputs("DND-TEST payload rows=\(dndUids.count) uids=\(dndUids.map(String.init).joined(separator: ","))\n", stderr)
                var junkRow = -1
                for (i, r) in self.folderRows.enumerated() where !r.isHeader && !r.isStatus {
                    if r.name.lowercased().hasPrefix("junk") { junkRow = i; break }
                }
                let pb = NSPasteboard(name: .drag)
                pb.clearContents()
                pb.setString(str, forType: MainViewController.meaMessage)
                let op = self.dndValidate(pb, row: max(junkRow, 0))
                fputs("DND-TEST validate=\(op == .move ? "move" : "reject") junkRow=\(junkRow)\n", stderr)
                if op == .move {
                    let ok = self.dndAccept(pb, row: max(junkRow, 0))
                    fputs("DND-TEST accept=\(ok)\n", stderr)
                }
            }
        }
        // Harness hook: seed the search box so the search UI can be
        // screenshotted without synthetic clicks (v0.15.0).
        if let q = ProcessInfo.processInfo.environment["MEA_SEARCH"], !q.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self else { return }
                self.searchField.stringValue = q
                self.searchChanged()
                self.dumpTextDumpOnce()
            }
        } else {
            // No seeded search: dump whatever the list shows on first paint.
            dumpTextDumpOnce()
        }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        if ProcessInfo.processInfo.environment["MEA_DBG_TICK"] != nil { fputs("VIEW didDisappear\n", stderr) }
        refreshTimer?.invalidate()
        refreshTimer = nil
        statusTimer?.invalidate()
        statusTimer = nil
        // Stop the toolbar spinners: each CADisplayLink retains its target
        // (the spinner), so leaving one running would keep the spinner — and
        // the toolbar item image state — alive past the window's lifetime.
        finishSyncAnimation?.cancel()
        finishSyncAnimation = nil
        manualSyncStarted = nil
        setReceiveBusy(false)
        setRunBusy(false)
    }

    private func makeTableView() -> NSTableView {
        let tv = ContextMenuTableView()
        tv.usesAlternatingRowBackgroundColors = true
        tv.style = .plain
        // Follow the scroll view's width so lastColumnOnlyAutoresizingStyle
        // has a frame to stretch the last column against.
        tv.autoresizingMask = [.width]
        return tv
    }

    // MARK: - Refresh

    private func configureMessageColumns() {
        let header = messageTable.headerView
        for column in messageTable.tableColumns { messageTable.removeTableColumn(column) }
        for (id, title, width) in [
            ("id", "ID", 44), ("agent", "\u{2713}", 26), ("flag", "\u{2606}", 24),
            ("date", "Date", ProcessInfo.processInfo.environment["MEA_DATEW"] != nil ? 96 : 130),
            ("mailbox", "Mailbox", 154), ("from", "From", 116), ("to", "To", 100), ("subject", "Subject", 215),
        ] {
            if id == "mailbox" && !unified { continue }
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = title
            c.width = CGFloat(width)
            c.minWidth = 24
            messageTable.addTableColumn(c)
        }
        if let header { messageTable.headerView = header }
        applySavedTableLayout(messageTable, key: messageLayoutKey)
    }

    @objc private func changeMailboxMode(_ sender: NSSegmentedControl) {
        let next = sender.selectedSegment == 1
        guard next != unified else { return }
        let focus = selectedMessages().first
        let oldPaths = activePaths
        rememberPosition()
        tableLayoutSaveTimer?.invalidate()
        messageTable.tableLayoutSave(key: messageLayoutKey, into: ctx.settings)
        do { try ctx.settings.update { $0.uiLayout.unifiedMailboxes = next } }
        catch {
            sender.selectedSegment = unified ? 1 : 0
            showMailError("Couldn’t save mailbox view", detail: error.localizedDescription)
            return
        }
        unified = next
        searchField.stringValue = ""
        isSearchMode = false
        configureMessageColumns()
        layoutAddressChecks()
        let account = focus?.accountID ?? ctx.settings.settings.accounts.first { oldPaths[$0.id] != nil }?.id
        refreshAll(focus: account.flatMap { id in oldPaths[id].map { (id, $0) } }, switching: true)
        if let focus { selectMessage(focus) }
    }

    private func refreshAll(focus: (String, String)? = nil, switching: Bool = false) {
        let accounts = ctx.settings.settings.accounts
        let oldLabels = accountLabels
        let oldTints = mailboxTints
        mailboxTints = [:]
        for account in accounts {
            mailboxTints[account.id] = account.displayColor.withAlphaComponent(0.30)
        }
        let colorsChanged = oldTints != mailboxTints
        let oldPaths = activePaths
        let counts = (try? ctx.store.visibleCounts()) ?? [:]
        let duplicates = Dictionary(grouping: accounts, by: \.username)
        accountLabels = [:]
        for acc in accounts {
            accountLabels[acc.id] = acc.username.isEmpty ? acc.id :
                (duplicates[acc.username]?.count == 1 ? acc.username : "\(acc.username) (\(acc.id))")
        }
        var rows: [FolderRow] = []
        let oldCatalog = catalog
        catalog = unified ? ((try? UnifiedFolder.catalog(ctx)) ?? []) : []
        if unified {
            rows.append(FolderRow(accountID: "", name: "Unified Mailbox", count: 0, isHeader: true))
            for folder in catalog {
                let total = folder.paths.reduce(0) { $0 + (counts[$1.key]?[$1.value] ?? 0) }
                rows.append(FolderRow(accountID: "", name: folder.key, count: total, isHeader: false))
            }
        }
        for acc in accounts {
            let label = accountLabels[acc.id] ?? acc.id
            if !unified { rows.append(FolderRow(accountID: acc.id, name: label, count: 0, isHeader: true)) }
            if let err = ctx.loop.accountErrors[acc.id] {
                rows.append(FolderRow(accountID: acc.id, name: "· " + (unified ? label + " " : "") + err,
                                      count: 0, isHeader: true, isStatus: true))
            }
            if unified { continue }
            for mb in (try? ctx.store.mailboxes(accountID: acc.id)) ?? [] {
                rows.append(FolderRow(accountID: acc.id, name: mb.name,
                                      count: counts[acc.id]?[mb.name] ?? 0, isHeader: false))
            }
        }
        let changed = colorsChanged || rows != folderRows || catalog != oldCatalog || oldLabels != accountLabels
        folderRows = rows
        let valid = switching || oldPaths.isEmpty ? nil : rows.firstIndex { !$0.isHeader && $0.accountID == currentAccount && $0.name == currentFolder }
        let preferred = focus.flatMap { folderIndex(account: $0.0, path: $0.1) }
        let selected = preferred ?? valid ?? rows.firstIndex { !$0.isHeader && $0.name == "INBOX" } ?? rows.firstIndex { !$0.isHeader }
        updatingTables = true
        if changed { folderTable.reloadData() }
        if let selected, selected != folderTable.selectedRow {
            folderTable.selectRowIndexes([selected], byExtendingSelection: false)
        }
        updatingTables = false
        if valid != nil && (colorsChanged || oldPaths != activePaths || oldLabels != accountLabels) {
            reloadMessages(preserveSelection: true)
        } else if valid == nil || (changed && messages.isEmpty && !isSearchMode) {
            let folder = selected.map { rows[$0] }
            setFolder(account: folder?.accountID ?? "", mailbox: folder?.name ?? "")
            if valid == nil {
                searchField.stringValue = ""
                isSearchMode = false
            }
            if changed || folder != nil || !messages.isEmpty { reloadMessages() }
        }
        updateStatus()
    }

    private func folderIndex(account: String, path: String) -> Int? {
        if unified {
            guard let key = catalog.first(where: { $0.paths[account] == path })?.key else { return nil }
            return folderRows.firstIndex { !$0.isHeader && $0.name == key }
        }
        return folderRows.firstIndex { !$0.isHeader && $0.accountID == account && $0.name == path }
    }

    func revealMessage(_ hex: String) {
        guard let message = try? ctx.store.message(shortHex: hex) else { return }
        refreshAll()
        guard let folder = folderIndex(account: message.accountID, path: message.mailbox) else { return }
        searchField.stringValue = ""
        isSearchMode = false
        setFolder(account: folderRows[folder].accountID, mailbox: folderRows[folder].name)
        folderTable.selectRowIndexes([folder], byExtendingSelection: false)
        reloadMessages()
        selectMessage(message)
    }

    private func selectMessage(_ message: MailMessage) {
        guard let index = messages.firstIndex(where: { $0.shortID == message.shortID }) else { return }
        messageTable.selectRowIndexes([index], byExtendingSelection: false)
        messageTable.scrollRowToVisible(index)
        rememberPosition()
        loadReading(message)
    }

    private func reloadMessages(preserveSelection: Bool = false, refreshStatus: Bool = true) {
        let keep = preserveSelection ? Set(selectedMessages().map(\.shortID)) : []
        listedRevision = ctx.store.db.messageRevision
        do {
            messages = try ctx.store.list(query: isSearchMode ? searchField.stringValue : nil,
                                          scope: .folders(activePaths), sortKey: sortKey, sortAsc: sortAsc)
            if ["mailbox", "from", "to", "subject"].contains(sortKey) {
                let keyed = messages.map { ($0, messageText($0, column: sortKey).trimmingCharacters(in: .whitespacesAndNewlines)) }
                messages = keyed.sorted {
                    if $0.1.isEmpty != $1.1.isEmpty { return !$0.1.isEmpty }
                    return $0.1.localizedCaseInsensitiveCompare($1.1) == (sortAsc ? .orderedAscending : .orderedDescending)
                }.map { $0.0 }
            }
            emptyLabel.stringValue = isSearchMode ? "No matching messages" :
                (activePaths.isEmpty ? "Add a mailbox or sync to get started" : "No messages")
        } catch {
            messages = []
            emptyLabel.stringValue = "Couldn’t load messages"
            ctx.log.append(category: "errors", level: .warn, message: "Message list failed \(error)")
        }
        messageIndexes = Dictionary(uniqueKeysWithValues: messages.indices.map { (messages[$0].shortID, $0) })
        updatingTables = true
        messageTable.reloadData()
        let restore = restoringFolder
        restoringFolder = false
        let position = restore ? savedPosition() : nil
        var indexes = IndexSet(messages.indices.filter { keep.contains(messages[$0].shortID) })
        if let selected = position?.selected, let index = messages.firstIndex(where: { $0.shortID == selected }) {
            indexes = [index]
        }
        if indexes.isEmpty && !messages.isEmpty && !preserveSelection { indexes.insert(0) }
        messageTable.selectRowIndexes(indexes, byExtendingSelection: false)
        if restore, let clip = messageTable.enclosingScrollView?.contentView {
            messageTable.layoutSubtreeIfNeeded()
            var bounds = clip.bounds
            let anchor = position.flatMap { saved in messages.firstIndex { $0.shortID == saved.anchor } }
            let top = anchor ?? indexes.first ?? 0
            bounds.origin.y = messages.isEmpty ? 0 : messageTable.rect(ofRow: top).minY
            if anchor != nil { bounds.origin.y += position?.offset ?? 0 }
            clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
            clip.enclosingScrollView?.reflectScrolledClipView(clip)
        }
        updatingTables = false
        emptyLabel.isHidden = !messages.isEmpty
        updateCountLabel()
        if indexes.isEmpty {
            clearReading()
        } else if let first = indexes.first, !preserveSelection || !keep.contains(readingID ?? -1) ||
                    !indexes.contains(where: { messages[$0].shortID == readingID }) {
            let m = messages[first]
            loadReading(m)
        }
        if refreshStatus { updateStatus() }
    }

    /// v0.25.5: both working buttons are standard bordered items; the busy
    /// state only toggles the shared frame-swapped spin — nothing to mount,
    /// re-centre or tear down (that machinery is what the v0.25.2…v0.25.4
    /// "the spinner never settles / wrong centre" reports chased).
    private func setReceiveBusy(_ busy: Bool) {
        guard receiveBusy != busy else { return }
        receiveBusy = busy
        receiveSpinner?.spinning = busy
    }
    private func setRunBusy(_ busy: Bool) {
        guard runBusy != busy else { return }
        runBusy = busy
        runSpinner?.spinning = busy
    }

    /// Swaps the Sync glyph to spinning circling arrows while any account
    /// communication is in flight, and back afterwards.
    private func updateReceiveButton() {
        let busy = ctx.loop.isSyncing
        guard manualSyncStarted == nil else { return }
        setReceiveBusy(busy)
    }

    /// v0.25.4: the agent button shows the working animation whenever the
    /// loop runs — button click, timer fire or wake alike (engine state,
    /// not click state). v0.25.5: one shared 1.1 s clockwise turn, same as
    /// Sync (the 1.4 s gear was the last non-uniform animation).
    private func updateAgentButton() {
        setRunBusy(ctx.loop.running || !moveTasks.isEmpty)
    }

    private func refreshDailyStatus() {
        guard let day = Calendar.current.dateInterval(of: .day, for: Date()) else { return }
        let revision = ctx.store.db.messageRevision
        var folders = [String: String]()
        for account in ctx.settings.settings.accounts {
            folders[account.id] = ctx.sync.spamMailbox(accountID: account.id)
        }
        if let snapshot = dailySnapshot, snapshot.day == day, snapshot.revision == revision,
           snapshot.folders == folders { return }
        guard let counts = try? ctx.store.dailyCounts(day: day, spamFolders: folders) else {
            dailySnapshot = nil
            activityButton.title = "Today · Count unavailable  ›"
            activityButton.toolTip = "Show recent activity"
            return
        }
        dailySnapshot = (day, revision, folders, counts)
        let total = counts.values.reduce(into: MailStore.DailyCounts()) { sum, count in
            sum.inbox += count.inbox
            sum.spam += count.spam
        }
        let title = total.summary + "  ›"
        if activityButton.title != title { activityButton.title = title }
        activityButton.toolTip = "Mail dated today in Inbox and Spam across all accounts. Click for mailbox totals and recent decisions."
    }

    @objc private func showRunActivity() {
        if activityPopover.isShown { activityPopover.performClose(nil); return }
        refreshDailyStatus()
        activityPopover.behavior = .transient
        activityPopover.contentViewController = RunActivityController(activity: ctx.loop.lastActivity,
            previous: ctx.loop.lastReview, labels: accountLabels, today: dailySnapshot?.counts) { [weak self] id in
            guard let self, let m = try? self.ctx.store.message(shortHex: id),
                  self.accountLabels[m.accountID] != nil else { return false }
            self.activityPopover.performClose(nil)
            self.revealMessage(id)
            return true
        }
        activityPopover.show(relativeTo: activityButton.bounds, of: activityButton, preferredEdge: .maxY)
    }

    private func updateStatus() {
        updateReceiveButton()
        updateAgentButton()
        followWorkingMessage()
        // Reload on the next tick if a write arrives while the query runs.
        if !updatingTables && listedRevision != ctx.store.db.messageRevision {
            reloadMessages(preserveSelection: true, refreshStatus: false)
        }
        refreshDailyStatus()
        let pending = activePaths.reduce(0) { $0 + ((try? ctx.store.count(accountID: $1.key, mailbox: $1.value, pendingOnly: true)) ?? 0) }
        let address = folderRows.first { $0.isHeader && !$0.isStatus && $0.accountID == currentAccount }?.name ?? "No mailbox selected"
        // Timer / execution segment (v0.14.6): the last execution's error
        // wins, then the tumbler state, then the countdown to the next fire.
        let agentPart: String
        if ctx.loop.running {
            agentPart = ctx.loop.isStopped ? "Stopping…" : "Review in progress…"
        } else if ctx.loop.forcedStop {
            agentPart = ctx.telegram.isConfigured ? "Timer off · Run to resume Telegram" : "Forced stop · timer off"
        } else if let err = ctx.loop.lastRunError {
            agentPart = "error during execution: \(err)"
        } else if !ctx.settings.settings.llm.autoRun {
            agentPart = "timer is off"
        } else if ctx.loop.isStopped {
            agentPart = "timer on · stopped"
        } else if let next = ctx.loop.nextRunDate {
            agentPart = "next execution in \(MainViewController.humanInterval(next.timeIntervalSinceNow))"
        } else {
            agentPart = "timer on"
        }
        let line = activePaths.isEmpty ? "\(agentPart) · \(address)" :
            "\(agentPart) · \(pending) pending in \(folderLabel(currentAccount, currentFolder)) · \(address)"
        statusField.toolTip = ctx.loop.lastRunError ?? line
        statusField.stringValue = line
        updateLearningButton()
    }

    /// "1h 32m 5s" / "4m 5s" / "5s" — the status-bar countdown format.
    static func humanInterval(_ t: TimeInterval) -> String {
        var s = max(0, Int(t.rounded()))
        let h = s / 3600; s %= 3600
        let m = s / 60; s %= 60
        return h > 0 ? "\(h)h \(m)m \(s)s" : (m > 0 ? "\(m)m \(s)s" : "\(s)s")
    }

    // MARK: - Reading pane

    private var readingTask: Task<Void, Never>?
    private var readingID: Int?

    private func clearReading() {
        readingTask?.cancel()
        guard readingID != nil || sourceMessage != nil else { return }
        readingID = nil
        sourceMessage = nil
        sourceTextView.string = ""
        if sourceVisible { closeSource() }
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
        attachmentStack.isHidden = true
        hidePreview()
        view.needsLayout = true
    }

    private func loadReading(_ row: MailMessage) {
        let (acc, uid, mailbox) = (row.accountID, row.uid, row.mailbox)
        readingTask?.cancel()
        if readingID != row.shortID {
            sourceMessage = nil
            sourceTextView.string = ""
            webView.stopLoading()
            webView.loadHTMLString("", baseURL: nil)
            attachmentStack.isHidden = true
            hidePreview()
            view.needsLayout = true
        }
        readingID = row.shortID
        readingTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let available: Bool
            do {
                available = try await ctx.sync.ensureBody(accountID: acc, uid: uid, mailbox: mailbox)
            } catch {
                guard !Task.isCancelled else { return }
                ctx.log.append(category: "errors", level: .warn, message: "Body #\(row.shortHex) unavailable. \(error)")
                available = false
            }
            guard !Task.isCancelled, readingID == row.shortID, activePaths[acc] == mailbox else { return }
            guard var m = try? ctx.store.message(accountID: acc, uid: uid, mailbox: mailbox),
                  m.shortID == row.shortID, !m.isDeleted else { clearReading(); return }
            sourceMessage = m
            if !available {
                m.bodyText = "Couldn’t download the message. Sync and select it again to retry."
            }
            if ProcessInfo.processInfo.environment["MEA_NOHTML"] != "1" {
                let mode = ReadingViewMode.parse(ctx.settings.settings.readingViewMode)
                var effectiveMode = mode
                do {
                    try await readingPolicy.apply(mode, to: webView)
                } catch {
                    guard !Task.isCancelled else { return }
                    effectiveMode = .text
                    ctx.log.append(category: "errors", level: .warn, message: "Offline filter unavailable. Showing plain text. \(error)")
                }
                guard !Task.isCancelled, readingID == row.shortID else { return }
                viewModeButton.selectItem(withTitle: effectiveMode.title)
                viewModeButton.toolTip = effectiveMode.explanation
                webView.loadHTMLString(ReadingPane.html(for: m, mode: effectiveMode), baseURL: nil)
                showAttachments(m)
            }
            if sourceVisible || ProcessInfo.processInfo.environment["MEA_SOURCE"] == "1" { renderSource(m) }
        }
    }

    @objc private func showSource() {
        guard let selected = selectedMessages().first(where: { $0.shortID == readingID }) else { return }
        renderSource(sourceMessage ?? selected)
    }

    private func renderSource(_ m: MailMessage) {
        sourceMessage = m
        let raw = m.rawSource
        sourceScroll.isHidden = false
        sourceCloseButton.isHidden = false
        sourceButton.isHidden = true
        webView.isHidden = true
        attachmentStack.isHidden = true
        previewContainer.isHidden = true
        // v0.25.0: the view-mode popup would sit on top of the raw text.
        viewModeButton.isHidden = true
        sourceVisible = true
        if raw.isEmpty || IMAPClient.isLiteralMarker(raw) {
            // v0.25.6: nothing usable stored — an empty raw (headers-only
            // sync) or a bare "{n}" marker (the pre-fix parser bug that left
            // the source view looking empty). Fetch the real source on
            // demand instead of showing the marker; the result re-renders
            // this pane (or is picked up the next time it opens).
            sourceTextView.string = "(fetching source…)"
            ctx.jobs.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                let fetched = await ctx.sync.ensureRawSource(accountID: m.accountID, uid: m.uid, mailbox: m.mailbox)
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled, self.sourceVisible,
                          let cur = self.sourceMessage,
                          cur.shortID == m.shortID && self.readingID == m.shortID else { return }
                    self.sourceTextView.string = fetched.isEmpty
                        ? "(no raw source stored for this message)"
                        : fetched
                }
            }
        } else {
            sourceTextView.string = raw
        }
    }

    @objc private func closeSource() {
        sourceVisible = false
        sourceScroll.isHidden = true
        sourceCloseButton.isHidden = true
        sourceButton.isHidden = false
        webView.isHidden = false
        viewModeButton.isHidden = false
        // Back to the rendered message: the attachment chips and the preview
        // strip come back with it.
        if let m = sourceMessage { showAttachments(m) }
    }

    private func showAttachments(_ m: MailMessage) {
        attachmentStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        hidePreview()
        guard let data = m.attachmentsJSON.data(using: .utf8),
              let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
              !arr.isEmpty else {
            attachmentStack.isHidden = true
            // The strip's top constant is recomputed in viewDidLayout;
            // hiding/showing the stack alone does not dirty the layout.
            view.needsLayout = true
            return
        }
        attachmentStack.isHidden = false
        for a in arr {
            let name = a["name"] as? String ?? "attachment"
            let path = a["path"] as? String ?? ""
            let button = NSButton(title: "📎 \(name)", target: self, action: #selector(openAttachment(_:)))
            button.bezelStyle = .rounded
            button.toolTip = "Open in the default app for this file type — right-click for Save / Preview"
            button.identifier = NSUserInterfaceItemIdentifier(path)
            button.menu = attachmentMenu(path: path)
            // v0.25.4 batch 5: compressible chips — the strip's required
            // trailing guard then clips them at narrow panes instead of
            // sliding them under the view-mode menu, and the guard no longer
            // raises the window's content minimum (case 12).
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            attachmentStack.addArrangedSubview(button)
        }
        // Probe hook: open the first preview so screenshots can show the pane.
        if ProcessInfo.processInfo.environment["MEA_PREVIEW"] == "1",
           let p = arr.first?["path"] as? String, !p.isEmpty {
            previewPath(p)
        }
        view.needsLayout = true
    }

    /// Right-click menu on an attachment chip (v0.13.0): the separate 👁
    /// button is gone; Open stays as the chip's left-click action.
    private func attachmentMenu(path: String) -> NSMenu {
        let menu = NSMenu()
        func item(_ title: String, _ sel: Selector, _ tip: String) -> NSMenuItem {
            let it = NSMenuItem(title: title, action: sel, keyEquivalent: "")
            it.target = self
            it.identifier = NSUserInterfaceItemIdentifier(path)
            it.toolTip = tip
            return it
        }
        menu.addItem(item("Open", #selector(openAttachment(_:)), "Open in the default app for this file type"))
        menu.addItem(item("Save…", #selector(saveAttachment(_:)), "Save a copy to a folder of your choice"))
        menu.addItem(item("Preview", #selector(previewAttachment(_:)), "Render inline in the preview pane"))
        return menu
    }

    private func attachmentPath(_ sender: Any) -> String {
        if let b = sender as? NSButton { return b.identifier?.rawValue ?? "" }
        if let m = sender as? NSMenuItem { return m.identifier?.rawValue ?? "" }
        return ""
    }

    @objc private func openAttachment(_ sender: Any) {
        let path = attachmentPath(sender)
        guard !path.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        let executable = ["app", "command", "sh", "bash", "zsh", "scpt", "applescript", "workflow", "pkg", "dmg", "webloc", "url", "terminal"]
        if executable.contains(url.pathExtension.lowercased()) || FileManager.default.isExecutableFile(atPath: path) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Open \(url.lastPathComponent)?"
            alert.informativeText = "This attachment could run software or open an external link. Only open it if you trust the sender and expected this file."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Open")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        if !NSWorkspace.shared.open(url) { showMailError("Couldn’t open the attachment", detail: url.lastPathComponent) }
    }

    @objc private func saveAttachment(_ sender: Any) {
        let path = attachmentPath(sender)
        guard !path.isEmpty else { return }
        let src = URL(fileURLWithPath: path)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = src.lastPathComponent
        panel.begin { [weak self] resp in
            guard resp == .OK, let url = panel.url else { return }
            do {
                try Data(contentsOf: src, options: .mappedIfSafe).write(to: url, options: .atomic)
                self?.ctx.log.append(category: "mail", message: "attachment saved: \(url.path)")
            } catch {
                self?.showMailError("Couldn’t save the attachment", detail: error.localizedDescription)
            }
        }
    }

    @objc private func previewAttachment(_ sender: Any) {
        let path = attachmentPath(sender)
        guard !path.isEmpty else { return }
        previewPath(path)
    }

    private func previewPath(_ path: String) {
        guard let content = AttachmentPreview.content(for: path) else { return }
        previewImageView.isHidden = true
        previewScroll.isHidden = true
        previewInfoLabel.isHidden = true
        switch content {
        case .image(let img):
            previewImageView.image = img
            previewImageView.isHidden = false
        case .text(let s):
            previewTextView.string = s
            previewScroll.isHidden = false
        case .info(let s):
            previewInfoLabel.stringValue = s
            previewInfoLabel.isHidden = false
        }
        previewContainer.isHidden = false
        previewHeight.constant = 200
    }

    private func hidePreview() {
        previewImageView.isHidden = true
        previewScroll.isHidden = true
        previewInfoLabel.isHidden = true
        previewContainer.isHidden = true
        previewHeight.constant = 0
    }

    @objc private func closePreview() {
        hidePreview()
        ctx.log.append(category: "ui", message: "preview pane closed")
    }

    // MARK: - Selection / context menu actions

    private func selectedMessages() -> [MailMessage] {
        messageTable.selectedRowIndexes.compactMap { i in
            i >= 0 && i < messages.count ? messages[i] : nil
        }
    }

    private func isSpamFolder(_ name: String) -> Bool {
        unified ? name == "Spam" : name == ctx.sync.spamMailbox(accountID: currentAccount)
    }

    private func messageMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let sel = selectedMessages()
        let enabled = !sel.isEmpty
        let folderIsSpam = isSpamFolder(currentFolder)
        let accounts = Set(sel.map(\.accountID))
        func available(_ key: String) -> Bool {
            !unified || catalog.first { $0.key == key }?.supports(accounts) == true
        }
        func add(_ title: String, tag: Int, enabled: Bool) {
            let item = NSMenuItem(title: title, action: #selector(ctxAction(_:)), keyEquivalent: "")
            item.target = self
            item.tag = tag
            let key = [1: "Spam", 2: "Spam", 3: "INBOX", 4: "INBOX", 8: "Trash"][tag]
            item.isEnabled = enabled && (key.map(available) ?? true)
            if let key, enabled && !available(key) { item.toolTip = missingDestination(key, accounts) }
            menu.addItem(item)
        }
        if folderIsSpam {
            // v0.25.4: learning is the default move — dragging or clicking
            // "Move out of spam" teaches the classifier at once; "(once)" is
            // the explicit no-learn variant (it used to be the other way
            // round, so the first menu item taught nothing).
            add("Move out of spam (learn)", tag: 3, enabled: enabled)
            add("Move out of spam (once)", tag: 4, enabled: enabled)
        } else if currentFolder == "INBOX" {
            add("Move to spam (learn)", tag: 1, enabled: enabled)
            add("Move to spam (once)", tag: 2, enabled: enabled)
        } else {
            add("Move to spam", tag: 2, enabled: enabled)
        }
        menu.addItem(.separator())
        let anyUnflagged = sel.contains { !$0.isFlagged }
        let anyFlagged = sel.contains { $0.isFlagged }
        let anyUndone = sel.contains { !$0.agentDone }
        let anyDone = sel.contains { $0.agentDone }
        add("Mark done", tag: 9, enabled: enabled && anyUndone)
        add("Mark not done", tag: 10, enabled: enabled && anyDone)
        add("Set star", tag: 5, enabled: enabled && anyUnflagged)
        add("Set star (learn)", tag: 12, enabled: enabled)
        add("Remove star", tag: 6, enabled: enabled && anyFlagged)
        add("Remove star (learn)", tag: 13, enabled: enabled)
        menu.addItem(.separator())
        add("Show decision history…", tag: 11, enabled: sel.count == 1)
        add("Preview agent prompt…", tag: 14, enabled: sel.count == 1)
        add("Request a fresh decision on next run", tag: 7, enabled: enabled && !folderIsSpam)
        menu.addItem(.separator())
        if unified {
            let destinations = NSMenu()
            destinations.autoenablesItems = false
            for folder in catalog where folder.key != currentFolder && folder.canFile {
                let item = destinations.addItem(withTitle: folder.title, action: #selector(moveToFolder(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = folder.key
                item.isEnabled = folder.supports(accounts)
                if !item.isEnabled { item.toolTip = missingDestination(folder.key, accounts) }
            }
            let move = menu.addItem(withTitle: "Move To", action: nil, keyEquivalent: "")
            move.submenu = destinations
            move.isEnabled = enabled && !destinations.items.isEmpty
            add("Move to Trash", tag: 8, enabled: enabled && currentFolder != "Trash")
        } else {
            let trash = ctx.sync.trashMailbox(accountID: currentAccount)
            add(trash == currentFolder ? "Empty entire Trash…" : "Move to Trash", tag: 8, enabled: enabled && trash != nil)
        }
        return menu
    }

    @objc private func moveToFolder(_ sender: NSMenuItem) {
        guard unified, let key = sender.representedObject as? String else { return }
        moveSelected(to: key, learn: false)
    }

    @objc private func ctxAction(_ sender: NSMenuItem) {
        switch sender.tag {
        case 1: moveSelected(to: unified ? "Spam" : ctx.sync.spamMailbox(accountID: currentAccount), learn: true)
        case 2: moveSelected(to: unified ? "Spam" : ctx.sync.spamMailbox(accountID: currentAccount), learn: false)
        case 3: moveSelected(to: "INBOX", learn: true)
        case 4: moveSelected(to: "INBOX", learn: false)
        case 5: markSelected(flagged: true)
        case 6: markSelected(flagged: false)
        case 7: reprocessSelected()
        case 8: deleteSelected()
        case 9: markSelectedDone(done: true)
        case 10: markSelectedDone(done: false)
        case 11: showDecisionHistory()
        case 14: showInspector(preview: true)
        case 12: markSelected(flagged: true, learn: true)
        case 13: markSelected(flagged: false, learn: true)
        default: break
        }
    }

    private func updateLearningButton() {
        defer { layoutStatusBar() }
        let currentAccount = selectedAccountID
        learningButton.toolTip = currentAccount.isEmpty ? "Select mail from one account to review its lessons." :
            "Review learning for " + (accountLabels[currentAccount] ?? currentAccount)
        learningButton.isEnabled = !currentAccount.isEmpty
        let batches = starBatches.values.filter { (unified || $0.account == currentAccount) && $0.completed < $0.ids.count }
        if !batches.isEmpty {
            let done = batches.reduce(0) { $0 + $1.completed }
            let total = batches.reduce(0) { $0 + $1.ids.count }
            learningButton.title = "Learning stars · \(done) of \(total)"
            return
        }
        guard !currentAccount.isEmpty else { learningButton.title = "Learning · Select a mailbox"; return }
        do {
            let pending = try ctx.store.db.int("SELECT count(*) FROM messages WHERE account_id=?1 AND agent_done=0 AND agent_done_by='learn' AND lower(flags) NOT LIKE '%deleted%'") { $0.bindText(currentAccount, 1) }
            let counts = try ctx.store.db.stmt("""
                SELECT count(*) FILTER (WHERE kind='lesson'),
                       count(*) FILTER (WHERE kind='attention'),
                       count(*) FILTER (WHERE kind='lesson' AND text LIKE 'spam:%'),
                       count(*) FILTER (WHERE kind='lesson' AND text LIKE 'legitimate:%')
                FROM notes WHERE account_id=?1 AND kind IN ('lesson','attention')
                """)
            counts.bindText(currentAccount, 1)
            guard counts.step() else { learningButton.title = "Review learning"; return }
            let spam = counts.int64(0), stars = counts.int64(1)
            let flagged = counts.int64(2), legitimate = counts.int64(3)
            let other = spam - flagged - legitimate
            let breakdown = "\(flagged) spam · \(legitimate) legitimate" + (other > 0 ? " · \(other) other" : "")
            learningButton.toolTip = """
                \(accountLabels[currentAccount] ?? currentAccount) · \(spam + stars) saved lessons
                Spam filter · \(breakdown)
                Stars · \(stars) attention preferences
                Click to review learning for this account.
                """
            let title = pending > 0 ? "Learning · Spam filter · \(pending) pending" :
                "Learning · \(spam) spam filter lesson\(spam == 1 ? "" : "s") · \(stars) star lesson\(stars == 1 ? "" : "s")"
            if pending == 0, let lesson = recentLesson, lesson.account == currentAccount, lesson.expires > Date() {
                learningButton.title = lesson.title
            } else if learningButton.title != title { learningButton.title = title }
        } catch { learningButton.title = "Review learning" }
    }

    @objc private func showLearning() {
        let menu = NSMenu()
        for agent in LearningInspector.Agent.allCases {
            let item = menu.addItem(withTitle: agent.name + " agent", action: #selector(openAgentInspector(_:)), keyEquivalent: "")
            item.tag = agent.rawValue
            item.target = self
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: learningButton.bounds.maxY), in: learningButton)
    }

    @objc private func openAgentInspector(_ sender: NSMenuItem) {
        guard let agent = LearningInspector.Agent(rawValue: sender.tag) else { return }
        showInspector(agent: agent)
    }

    private func showInspector(preview: Bool = false, agent: LearningInspector.Agent = .spam) {
        guard !selectedAccountID.isEmpty else { return }
        let inspector = LearningInspector(ctx: ctx, accountID: selectedAccountID,
                                          message: selectedMessages().first, preview: preview, agent: agent)
        inspector.onClose = { [weak self] in self?.settingsPane?.refreshAgentStatistics() }
        presentAsModalWindow(inspector)
    }

    private func showDecisionHistory() {
        guard let m = selectedMessages().first else { return }
        let notes: [NoteRow]
        do { notes = try ctx.store.notes(accountID: m.accountID, uid: m.uid, mailbox: m.mailbox) }
        catch { showMailError("Couldn’t load decision history", detail: "\(error)"); return }
        let labels = ["verdict": "Agent decision", "lesson": "Learned pattern", "user-move": "Moved to Spam",
                      "user-unmove": "Rescued from Spam", "importance-exception": "Attention feedback", "attention": "Attention star feedback",
                      "spam-exception": "Spam feedback"]
        let history = notes.reversed().map { note in
            "\(labels[note.kind] ?? note.kind)  ·  \(note.createdAt)\n\(note.text)"
        }.joined(separator: "\n\n")
        let alert = NSAlert()
        alert.messageText = "Decision history for #\(m.shortHex)"
        alert.informativeText = "\(m.mailbox)  ·  \(m.agentDone ? "Done" : "Pending")  ·  \(m.isFlagged ? "Starred" : "No star")"
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 430, height: 220))
        scroll.hasVerticalScroller = true
        let text = NSTextView(frame: scroll.contentView.bounds)
        text.isEditable = false
        text.isSelectable = true
        text.font = .systemFont(ofSize: 13)
        text.textContainerInset = NSSize(width: 8, height: 8)
        text.textContainer?.widthTracksTextView = true
        text.autoresizingMask = [.width]
        text.string = history.isEmpty ? "No recorded decisions for this message. A Done mark can also come from the initial sync or a manual change." : history
        scroll.documentView = text
        alert.accessoryView = scroll
        alert.addButton(withTitle: "Close")
        alert.runModal()
    }

    private func showMailError(_ title: String, detail: String) {
        ctx.log.append(category: "errors", level: .warn, message: "\(title) · \(detail)")
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        if let window = view.window { alert.beginSheetModal(for: window) }
        else { alert.runModal() }
    }

    private var clearingFolder = false

    func folderContextMenu(row: Int) -> NSMenu? {
        guard !unified, folderRows.indices.contains(row) else { return nil }
        let target = folderRows[row]
        guard !target.isHeader, !target.isStatus,
              let account = ctx.settings.settings.accounts.first(where: { $0.id == target.accountID }),
              let box = try? ctx.store.mailboxes(accountID: account.id).first(where: { $0.name == target.name }),
              !box.attributes.lowercased().contains("\\noselect") else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let item = menu.addItem(withTitle: "Delete All Messages…", action: #selector(clearClickedFolder(_:)), keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        item.representedObject = (account, target.name)
        item.isEnabled = !clearingFolder && account.provider == "imap"
        if account.provider != "imap" { item.title = "Delete All Messages (IMAP only)" }
        return menu
    }

    @objc private func emptyWasteFolders(_ button: NSButton) {
        guard !clearingFolder else { return }
        clearingFolder = true
        button.isEnabled = false
        let title = button.toolTip
        button.toolTip = "Checking…"
        ctx.jobs.run { [self] in
            defer {
                clearingFolder = false
                button.toolTip = title
                button.isEnabled = true
            }
            do {
                let failures = try await ctx.sync.clearWasteFolders { @MainActor [weak self] preview in
                    guard let self, self.view.window?.isVisible == true else { return false }
                    let alert = NSAlert()
                    alert.messageText = preview.total > 0 ? "Permanently delete \(preview.total) messages?" :
                        (preview.lines.isEmpty ? "No folders available to empty" : "All checked folders are empty")
                    var lines = preview.lines
                    if !preview.skipped.isEmpty { lines += ["", "Skipped"] + preview.skipped }
                    alert.informativeText = "Trash, Junk and Spam across IMAP accounts. Counts include hidden and server-only mail. Folders stay in place."
                    if !lines.isEmpty {
                        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 390, height: min(230, CGFloat(lines.count * 21 + 18))))
                        scroll.hasVerticalScroller = true
                        scroll.autohidesScrollers = true
                        scroll.borderType = .bezelBorder
                        let text = NSTextView(frame: scroll.contentView.bounds)
                        text.isEditable = false
                        text.textContainerInset = NSSize(width: 5, height: 5)
                        text.font = .systemFont(ofSize: 13)
                        text.string = lines.joined(separator: "\n")
                        scroll.documentView = text
                        alert.accessoryView = scroll
                    }
                    guard preview.total > 0 else { alert.runModal(); return false }
                    alert.alertStyle = .warning
                    alert.informativeText += " This cannot be undone."
                    alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
                    alert.addButton(withTitle: "Delete Permanently").hasDestructiveAction = true
                    guard alert.runModal() == .alertSecondButtonReturn else { return false }
                    button.toolTip = "Emptying…"
                    return true
                }
                guard let failures else { return }
                refreshAll()
                reloadMessages(preserveSelection: true)
                if !failures.isEmpty {
                    showMailError("Some folders could not be emptied", detail: failures.joined(separator: "\n") + "\nSync before retrying.")
                }
            } catch { showMailError("Cleanup interrupted", detail: "\(error)") }
        }
    }

    @objc private func clearClickedFolder(_ sender: NSMenuItem) {
        guard !clearingFolder, let (account, folder) = sender.representedObject as? (AccountSettings, String) else { return }
        clearingFolder = true
        ctx.jobs.run { [self] in
            defer { clearingFolder = false }
            do {
                let deleted = try await ctx.sync.clearFolder(account: account, folder: folder) { @MainActor [weak self] count in
                    guard self?.view.window?.isVisible == true else { return false }
                    let alert = NSAlert()
                    alert.messageText = count == 0 ? "“\(folder)” is empty" : "Permanently delete all \(count) messages in “\(folder)”?"
                    alert.informativeText = "\(account.username.isEmpty ? account.id : account.username) · \(account.host)"
                    guard count > 0 else { alert.runModal(); return false }
                    alert.alertStyle = .warning
                    alert.informativeText += "\n\nThis includes hidden messages and messages only on the server. The folder stays. Messages bypass Trash and cannot be recovered."
                    alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
                    alert.addButton(withTitle: "Delete All Messages").hasDestructiveAction = true
                    return alert.runModal() == .alertSecondButtonReturn
                }
                if deleted == nil { return }
            } catch {
                showMailError("Couldn’t clear “\(folder)”", detail: "\(error)\nSync to check the folder before retrying.")
            }
            refreshAll()
            if currentAccount == account.id && currentFolder == folder { reloadMessages(preserveSelection: true) }
        }
    }

    private func deleteSelected() {
        if unified {
            if currentFolder != "Trash" { moveSelected(to: "Trash", learn: false) }
            return
        }
        let sel = selectedMessages()
        let acc = currentAccount
        guard !sel.isEmpty, let trash = ctx.sync.trashMailbox(accountID: acc) else { return }
        guard sel.allSatisfy({ $0.mailbox == trash }) else {
            performMoves(sel, destination: trash, learn: false)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Empty the entire \(trash) folder?"
        let username = ctx.settings.settings.accounts.first { $0.id == acc }?.username ?? ""
        alert.informativeText = "Permanently remove every message in \(trash) for \(username.isEmpty ? acc : username), including unselected messages. This cannot be undone."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Empty Trash")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        ctx.jobs.run { [self] in
            do { _ = try await ctx.sync.expungeTrash(accountID: acc, expectedFolder: trash) }
            catch { showMailError("Couldn’t empty \(trash)", detail: "\(error)") }
            reloadMessages(preserveSelection: true)
        }
    }

    /// User move — once or learn (SPEC v0.3 item 4). "once" records only the
    /// per-message guard note; "learn" additionally records an example so the
    /// heuristic and future classifications improve (with narration in the log).
    private func moveSelected(to request: String, learn: Bool) {
        let sel = selectedMessages()
        guard !sel.isEmpty else { return }
        performMoves(sel, destination: request, learn: learn)
    }

    private var moveTasks: [UUID: Task<Void, Never>] = [:]
    private var finishMoves = false

    private func missingDestination(_ key: String, _ accounts: Set<String>) -> String {
        let folder = catalog.first { $0.key == key }
        let missing = accounts.filter { folder?.paths[$0] == nil }.map { accountLabels[$0] ?? $0 }.sorted()
        return "\(folder?.title ?? key) is unavailable for " + missing.joined(separator: ", ")
    }

    private func performMoves(_ selection: [MailMessage], destination: String, learn: Bool) {
        let accounts = Set(selection.map(\.accountID))
        let paths: [String: String]
        if unified {
            guard let target = catalog.first(where: { $0.key == destination }), target.supports(accounts) else {
                showMailError("No messages moved", detail: missingDestination(destination, accounts))
                return
            }
            guard let fresh = try? UnifiedFolder.catalog(ctx).first(where: { $0.key == destination }),
                  fresh == target else {
                refreshAll()
                showMailError("No messages moved", detail: "The destination changed. Check the folders and try again.")
                return
            }
            paths = target.paths
        } else {
            guard accounts == [currentAccount] else { return }
            paths = [currentAccount: destination]
        }
        let plan = selection.compactMap { m -> (MailMessage, String)? in
            guard let path = paths[m.accountID], path != m.mailbox else { return nil }
            return (m, path)
        }
        guard !plan.isEmpty else { return }
        let id = UUID()
        finishMoves = false
        moveTasks[id] = Task {
            defer { moveTasks[id] = nil; updateAgentButton() }
            updateAgentButton()
            var failures: [String] = []
            var moved = 0
            for (message, path) in plan {
                guard !Task.isCancelled && !finishMoves else { break }
                do {
                    try await ctx.moveByUser(message, to: path, learn: learn) { !self.finishMoves }
                    moved += 1
                } catch {
                    if Task.isCancelled { break }
                    failures.append("\(accountLabels[message.accountID] ?? message.accountID) · #\(message.shortHex) · \(error)")
                }
            }
            reloadMessages(preserveSelection: true)
            refreshAll()
            let summary = "\(moved) moved, \(failures.count) failed, \(plan.count - moved - failures.count) unfinished"
            ctx.log.append(category: "mail", message: summary)
            if !failures.isEmpty {
                showMailError(summary, detail: failures.prefix(4).joined(separator: "\n"))
            }
        }
    }

    // MARK: - Drag & drop onto the Mailboxes panel (v0.25.0)

    static let meaMessage = NSPasteboard.PasteboardType("org.macemailagent.message")

    /// Include the stable ID to reject stale drags after a move or resync.
    func dragItem(forRow row: Int) -> NSPasteboardItem? {
        guard row >= 0, row < messages.count else { return nil }
        let m = messages[row]
        let item = NSPasteboardItem()
        item.setString("\(m.accountID)|\(m.uid)|\(m.shortID)|\(m.mailbox)", forType: MainViewController.meaMessage)
        return item
    }

    /// v0.25.6: the drag payload for a press on `row` — the WHOLE selection
    /// when the pressed row is part of it (multi-select drag), else the
    /// single row. One pasteboard item, one line per message: the drop side
    /// parses every line, so "select five, drag to spam" files all five.
    /// (A session of one NSDraggingItem per row would leave `pb.string`
    /// returning only the first line — the rest would drop on the floor.)
    func dragItems(forRow row: Int) -> [NSPasteboardItem] {
        let sel = messageTable.selectedRowIndexes
        let rows: IndexSet = (row >= 0 && sel.contains(row) && sel.count > 1)
            ? sel : IndexSet(integer: max(row, 0))
        let lines = rows.sorted().compactMap { r -> String? in
            guard r >= 0, r < messages.count else { return nil }
            let m = messages[r]
            return "\(m.accountID)|\(m.uid)|\(m.shortID)|\(m.mailbox)"
        }
        guard !lines.isEmpty else { return [] }
        let item = NSPasteboardItem()
        item.setString(lines.joined(separator: "\n"), forType: MainViewController.meaMessage)
        return [item]
    }

    /// One line per message in the dragged selection.
    static func dragLines(_ str: String) -> [String] {
        str.split(separator: "\n").map(String.init).filter { $0.contains("|") }
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardItem? {
        guard tableView === messageTable else { return nil }
        if ProcessInfo.processInfo.environment["MEA_DBG_DND"] != nil {
            fputs("DND writer row=\(row)\n", stderr)
        }
        return dragItem(forRow: row)
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo,
                   proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        if ProcessInfo.processInfo.environment["MEA_DBG_DND"] != nil {
            fputs("DND folder validate row=\(row) op=\(op.rawValue) types=\(info.draggingPasteboard.types?.map { $0.rawValue } ?? [])\n", stderr)
        }
        guard tableView === folderTable, let source = info.draggingSource as? NSTableView, source === messageTable else { return [] }
        let hit = folderTable.row(at: folderTable.convert(info.draggingLocation, from: nil))
        guard dndValidate(info.draggingPasteboard, row: hit) == .move else { return [] }
        folderTable.setDropRow(hit, dropOperation: .on)
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo,
                   row: Int, dropOperation op: NSTableView.DropOperation) -> Bool {
        guard tableView === folderTable, let source = info.draggingSource as? NSTableView, source === messageTable else { return false }
        return dndAccept(info.draggingPasteboard, row: row)
    }

    /// The drag & drop logic without NSDraggingInfo, so the harness
    /// self-test can drive it without a live drag session (v0.25.0).
    private func dropSelection(_ pb: NSPasteboard, row: Int) -> [MailMessage]? {
        guard folderRows.indices.contains(row), let items = pb.pasteboardItems, !items.isEmpty else { return nil }
        let target = folderRows[row]
        guard !target.isHeader, !target.isStatus, target.accountID == currentAccount else { return nil }
        let source = activePaths
        let paths: [String: String]
        if unified {
            guard let folder = catalog.first(where: { $0.key == target.name }), folder.canFile else { return nil }
            paths = folder.paths
        } else {
            paths = [target.accountID: target.name]
        }
        var dragged = [MailMessage]()
        var seen = Set<Int>()
        for item in items {
            guard let value = item.string(forType: Self.meaMessage) else { return nil }
            for line in value.split(separator: "\n", omittingEmptySubsequences: false) {
                let parts = line.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
                guard parts.count == 4, let uid = Int(parts[1]), let id = Int(parts[2]),
                      seen.insert(id).inserted, let index = messageIndexes[id], messages.indices.contains(index) else { return nil }
                let m = messages[index]
                guard m.shortID == id, m.uid == uid, m.accountID == parts[0], m.mailbox == parts[3],
                      source[m.accountID] == m.mailbox, let path = paths[m.accountID], path != m.mailbox else { return nil }
                dragged.append(m)
            }
        }
        return dragged.isEmpty ? nil : dragged
    }

    func dndValidate(_ pb: NSPasteboard, row: Int) -> NSDragOperation {
        dropSelection(pb, row: row) == nil ? [] : .move
    }

    @discardableResult
    func dndAccept(_ pb: NSPasteboard, row: Int) -> Bool {
        guard let dragged = dropSelection(pb, row: row) else { return false }
        let destination = folderRows[row].name
        let learns = (currentFolder == "INBOX" && isSpamFolder(destination)) ||
            (isSpamFolder(currentFolder) && destination == "INBOX")
        performMoves(dragged, destination: destination, learn: learns)
        return true
    }

    /// v0.25.4: shift+↑/↓ in the message list extend the selection from the
    /// click anchor exactly like shift+click does; the reading pane follows
    /// the moving edge (125 = ↓, 126 = ↑).
    private func extendSelectionWithArrows(_ event: NSEvent) -> Bool {
        if ProcessInfo.processInfo.environment["MEA_DBG_KEY"] != nil {
            fputs("KEY shift=\(event.modifierFlags.contains(.shift)) code=\(event.keyCode)\n", stderr)
        }
        guard event.modifierFlags.contains(.shift) else { return false }
        let delta: Int
        switch event.keyCode {
        case 125: delta = 1
        case 126: delta = -1
        default: return false
        }
        let count = messages.count
        guard count > 0 else { return false }
        let tv: NSTableView = messageTable
        let sel = tv.selectedRowIndexes
        let anchor = (tv as? ContextMenuTableView)?.selectionAnchor ?? sel.first ?? 0
        var focus: Int
        if sel.isEmpty {
            focus = anchor
        } else if delta > 0 {
            focus = (sel.max() ?? sel.first!) + 1
        } else {
            focus = (sel.min() ?? sel.first!) - 1
        }
        focus = max(0, min(count - 1, focus))
        let lo = min(anchor, focus), hi = max(anchor, focus)
        tv.selectRowIndexes(IndexSet(lo...hi), byExtendingSelection: false)
        if ProcessInfo.processInfo.environment["MEA_DBG_KEY"] != nil {
            fputs("KEY extend anchor=\(anchor) focus=\(focus) sel=\(tv.selectedRowIndexes.count)\n", stderr)
        }
        if focus >= 0, focus < messages.count {
            let m = messages[focus]
            loadReading(m)
        }
        return true
    }

    private func markSelected(flagged: Bool, learn: Bool = false) {
        updateStars(selectedMessages().filter { learn || $0.isFlagged != flagged }, flagged: flagged, learn: learn)
    }

    private func updateStars(_ rows: [MailMessage], flagged: Bool, learn: Bool = false) {
        guard !rows.isEmpty else { return }
        let id = UUID()
        let started = CACurrentMediaTime()
        if learn {
            finishMoves = false
            starBatches[id] = StarBatch(account: rows[0].accountID, ids: Set(rows.map(\.shortID)))
            refreshWorkingRows()
            updateLearningButton()
        }
        let task = Task {
            defer {
                moveTasks[id] = nil
                updateAgentButton()
                if learn {
                    starBatches[id] = nil
                    refreshWorkingRows()
                    updateLearningButton()
                    updateAgentButton()
                }
            }
            var failures: [String] = []
            var saved = 0
            for m in rows {
                if Task.isCancelled || (learn && finishMoves) { break }
                do {
                    try await ctx.starByUser(m, flagged: flagged, learn: learn)
                    saved += 1
                } catch {
                    if Task.isCancelled { break }
                    failures.append("#\(m.shortHex) · \(error)")
                }
                if learn {
                    starBatches[id]?.completed += 1
                    updateLearningButton()
                }
            }
            if learn {
                starBatches[id]?.completed = rows.count
                if saved > 0 {
                    let label = flagged ? "needs attention" : "no attention needed"
                    let count = rows.count == 1 ? "#\(rows[0].shortHex)" : "\(saved) of \(rows.count)"
                    recentLesson = (rows[0].accountID, "✓ Learned \(count) · \(label)", Date().addingTimeInterval(15))
                }
            }
            reloadMessages(preserveSelection: true)
            if !failures.isEmpty { showMailError("Couldn’t update \(failures.count) star(s)", detail: failures.prefix(4).joined(separator: "\n")) }
            // Keep fast local corrections visible without delaying the writes.
            let remaining = 1.5 - (CACurrentMediaTime() - started)
            if learn && remaining > 0 {
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            }
        }
        moveTasks[id] = task
        updateAgentButton()
    }

    /// Mark done / not done for the current selection — one row or many,
    /// mirroring the Done-column bulk menu but scoped to the selection
    /// (v0.25.4). "Not done" also re-queues classification, exactly like
    /// unchecking the agent checkbox does for a single row.
    private func markSelectedDone(done: Bool) {
        let sel = selectedMessages()
        guard !sel.isEmpty else { return }
        var n = 0
        for m in sel {
            _ = try? ctx.store.setAgentDone(accountID: m.accountID, uid: m.uid,
                                            done: done, by: "user", mailbox: m.mailbox)
            if let i = messages.firstIndex(where: { $0.shortID == m.shortID }) {
                messages[i].agentDone = done
            }
            n += 1
            if !done {
                _ = try? ctx.tasks.enqueueClassify(accountID: m.accountID, uid: m.uid,
                                                   mailbox: m.mailbox)
            }
        }
        // Keep the selection: the whole point is acting on many rows, and
        // the next menu action must see the same selection (markSelected
        // reloads with preserveSelection for the same reason).
        reloadMessages(preserveSelection: true)
        let verb = done ? "marked done" : "re-opened"
        ctx.log.append(category: "agent", message: "context menu: \(n) message(s) \(verb)")
    }

    private func reprocessSelected() {
        let sel = selectedMessages()
        guard !sel.isEmpty else { return }
        for m in sel {
            let acc = m.accountID
            _ = try? ctx.store.setAgentDone(accountID: acc, uid: m.uid, done: false, by: "recheck", mailbox: m.mailbox)
            _ = try? ctx.tasks.enqueueClassify(accountID: acc, uid: m.uid, mailbox: m.mailbox)
        }
        ctx.log.append(category: "agent",
                       message: "re-process requested for \(sel.count) message(s) — re-queued")
        reloadMessages(preserveSelection: true)
    }

    /// Agent checkbox (SPEC v0.3 item 7): uncheck → considered new → queued;
    /// check → ignored by the agent. The control is an icon button now, so
    /// the new state comes from the model, not from the button (v0.15.3).
    @objc private func toggleAgentDone(_ sender: NSButton) {
        let row = sender.tag
        guard row >= 0, row < messages.count else { return }
        let m = messages[row]
        let done = !m.agentDone
        _ = try? ctx.store.setAgentDone(accountID: m.accountID, uid: m.uid, done: done, by: "user", mailbox: m.mailbox)
        messages[row].agentDone = done
        // Immediate visual feedback: without this the icon sits stale until
        // the next periodic refresh (v0.15.4).
        messageTable.reloadData(forRowIndexes: IndexSet(integer: row),
                                columnIndexes: IndexSet(integersIn: 0..<messageTable.numberOfColumns))
        if !done {
            _ = try? ctx.tasks.enqueueClassify(accountID: m.accountID, uid: m.uid, mailbox: m.mailbox)
            ctx.log.append(category: "agent", message: "checkbox: uid \(m.uid) re-opened — considered new, queued for the agent")
        } else {
            ctx.log.append(category: "agent", message: "checkbox: uid \(m.uid) checked — agent ignores it")
        }
        updateStatus()
    }

    /// A direct click changes only the Attention star, with immediate visual feedback.
    @objc private func toggleFlagStar(_ sender: NSButton) {
        let row = sender.tag
        guard row >= 0, row < messages.count else { return }
        let m = messages[row]
        let flagged = !m.isFlagged
        var flags = m.flags
        if flagged, !flags.contains("\\Flagged") { flags.append("\\Flagged") }
        if !flagged { flags.removeAll { $0 == "\\Flagged" } }
        messages[row].flags = flags
        messageTable.reloadData(forRowIndexes: IndexSet(integer: row),
                                columnIndexes: IndexSet(integersIn: 0..<messageTable.numberOfColumns))
        updateStars([m], flagged: flagged)
    }

    // MARK: - Toolbar actions

    @objc private func runNowAction() {
        if ProcessInfo.processInfo.environment["MEA_DBG_SPIN"] != nil { fputs("ACTION runNow running=\(ctx.loop.running) spinner=\(runSpinner != nil)\n", stderr) }
        ctx.loop.runNow()
    }
    @objc private func receiveNowAction() {
        ctx.jobs.run { [self] in _ = await ctx.loop.receiveNow() }
    }

    /// The button, Agent Chat and Telegram all drive this same toolbar.
    /// Keep a quick sync visible for one rotation without delaying its reply.
    private func showManualSync(_ event: AgentLoop.ManualSyncEvent) {
        guard isViewLoaded, statusTimer != nil else { return }
        switch event {
        case .started:
            finishSyncAnimation?.cancel()
            finishSyncAnimation = nil
            manualSyncStarted = CACurrentMediaTime()
            setReceiveBusy(true)
            updateCountLabel()
        case .finished(let result):
            guard let start = manualSyncStarted else { return }
            let remaining = ToolbarBusySpinner.turnDuration - (CACurrentMediaTime() - start)
            let hold = Double(ProcessInfo.processInfo.environment["MEA_SYNC_HOLD"] ?? "") ?? 0
            finishSyncAnimation = Task { @MainActor [weak self] in
                let delay = result.stopped ? 0 : max(remaining, hold)
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard let self, !Task.isCancelled else { return }
                manualSyncStarted = nil
                refreshAll()
                updateCountLabel()
                if !result.failures.isEmpty { countLabel.stringValue = "sync failed" }
                updateStatus()
                finishSyncAnimation = nil
            }
        }
    }

    /// Menu and keyboard commands retain their confirmation.
    @objc func stopAction() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Stop all activity?"
        alert.informativeText = "Interrupt mail, sorting, learning, reports and chat. The timer turns off. Run or enable the timer to resume Telegram commands."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Stop Everything")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        forceStop()
    }

    private func forceStop() {
        guardedStop?.disarm()
        finishMoves = true
        readingTask?.cancel()
        webView.stopLoading()
        for task in moveTasks.values { task.cancel() }
        ctx.loop.requestStop(immediate: true)
        syncTimerUI(false)
        updateStatus()
    }
    /// Menu action — graceful stop: finishes the current task first.
    @objc func finishStopAction() { finishMoves = true; ctx.loop.requestStop(immediate: false); syncTimerUI(false) }
    @objc private func timerSwitchAction(_ on: Bool) {
        ctx.loop.setAutoRun(on)
        syncTimerUI(ctx.settings.settings.llm.autoRun)
    }

    /// The toolbar item carries the whole state as a drawn glyph (switch +
    /// on/off label): a custom view inside a toolbar item never receives
    /// clicks — the item's bordered backing swallows them — while a plain
    /// image item with target/action clicks like any standard button.
    private func syncTimerUI(_ on: Bool) {
        timerItem?.image = MainViewController.tumblerImage(on: on)
    }

    @objc private func timerToolbarAction() {
        timerSwitchAction(!ctx.settings.settings.llm.autoRun)
    }

    /// The idle Sync glyph (v0.25.5): a plain template image. A standard
    /// bordered item tints templates with the label colour exactly like the
    /// Chat/Log/Settings glyphs — the pre-coloured non-template workaround
    /// belonged to the old borderless custom view, where the toolbar dimmed
    /// everything it considered inactive.
    static func receiveGlyph() -> NSImage {
        NSImage(systemSymbolName: "arrow.triangle.2.circlepath",
                accessibilityDescription: "Sync") ?? NSImage()
    }

    /// The idle Run glyph (v0.25.5): plain template, label tint like every
    /// other button.
    static func runGlyph() -> NSImage {
        NSImage(systemSymbolName: "play.fill",
                accessibilityDescription: "Run agent now") ?? NSImage()
    }

    /// Draws the tumbler: rounded track with the knob right (on, accent) or
    /// left (off, grey), plus a semibold "on"/"off" label beside it.
    static func tumblerImage(on: Bool) -> NSImage {
        let text = on ? "on" : "off"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9, weight: .semibold),
            .foregroundColor: on ? NSColor.controlAccentColor : NSColor.secondaryLabelColor,
        ]
        let tw = (text as NSString).size(withAttributes: attrs).width
        let w = 26 + 4 + ceil(tw) + 2
        let h: CGFloat = 20
        let img = NSImage(size: NSSize(width: w, height: h))
        img.lockFocus()
        let track = NSRect(x: 0, y: (h - 15) / 2, width: 26, height: 15)
        let path = NSBezierPath(roundedRect: track, xRadius: 7.5, yRadius: 7.5)
        (on ? NSColor.controlAccentColor : NSColor(white: 0.55, alpha: 1)).setFill()
        path.fill()
        let kx = on ? track.maxX - 13 : track.minX + 2
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: kx, y: track.minY + 2, width: 11, height: 11)).fill()
        (text as NSString).draw(at: NSPoint(x: 30, y: (h - 11) / 2), withAttributes: attrs)
        img.unlockFocus()
        return img
    }
    /// Harness hook (v0.14.6): flip the tumbler without a synthetic click.
    func harnessSetTimer(_ on: Bool) { timerSwitchAction(on) }
    /// Harness hook: wake the loop once, like the ↻ button.
    func harnessRunNow() { ctx.loop.runNow() }
    /// Harness hook: trigger a sync, exactly the ⇩ "Receive mail" button
    /// (v0.25.5: the toolbar buttons are standard items now, and shell
    /// launches can't click them — this drives the same action so cases can
    /// watch the shared spin animation run).
    func harnessReceiveNow() { receiveNowAction() }
    /// Harness hook: drive the Run button's shared spin for `seconds`
    /// (MEA_RUNSPIN), deterministically, without depending on the loop's
    /// pass timing.
    func harnessRunSpinHold(_ seconds: Double) {
        setRunBusy(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            self?.setRunBusy(false)
        }
    }
    @objc private func openChatAction() { toggleChatPanel() }
    /// Menu / status-item entry point (AppDelegate shows the chat from there).
    func toggleChatPanelFromMenu() { toggleChatPanel() }
    @objc private func openLogAction() { toggleLogPanel() }
    func toggleLogPanelFromMenu() { toggleLogPanel() }
    @objc private func openSettingsAction() { showSettingsPane() }

    // MARK: Chat + log panels (stacked at the bottom of the message column,
    // UI rework 2026-12-14; the log is always the bottom panel)

    private func ensureChatPanel() -> ChatPanelView {
        if chatPanel == nil {
            let panel = ChatPanelView(ctx: ctx)
            panel.onClose = { [weak self] in
                self?.chatVisible = false
                self?.relayoutMiddlePanels()
            }
            panel.heightAnchor.constraint(greaterThanOrEqualToConstant: 140).isActive = true
            chatPanel = panel
        }
        return chatPanel!
    }

    private func ensureLogPanel() -> LogPanelView {
        if logPanel == nil {
            let panel = LogPanelView(ctx: ctx)
            panel.onClose = { [weak self] in
                self?.logVisible = false
                self?.relayoutMiddlePanels()
            }
            panel.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
            logPanel = panel
        }
        return logPanel!
    }

    func showNewestChatIfVisible() {
        if chatVisible { chatPanel?.showNewest() }
    }

    private func toggleChatPanel() {
        chatVisible.toggle()
        if chatVisible { _ = ensureChatPanel() }
        relayoutMiddlePanels()
        showNewestChatIfVisible()
        ctx.log.append(category: "chat", message: chatVisible ? "chat panel opened" : "chat panel closed")
    }

    private func toggleLogPanel() {
        logVisible.toggle()
        if logVisible { ensureLogPanel().refresh() }
        relayoutMiddlePanels()
        ctx.log.append(category: "ui", message: logVisible ? "log panel opened" : "log panel closed")
    }

    /// Stack optional panels below the message list, with Log last.
    private func relayoutMiddlePanels() {
        for v in middleStack.arrangedSubviews {
            middleStack.removeArrangedSubview(v)
            // removeArrangedSubview only detaches from the arranged list;
            // without removeFromSuperview the closed panel keeps painting
            // under the new layout (residual-elements bug, v0.13.1).
            v.removeFromSuperview()
        }
        chatHeightC?.isActive = false
        logHeightC?.isActive = false
        chatHeightC = nil
        logHeightC = nil
        chatWidthC?.isActive = false
        logWidthC?.isActive = false
        chatWidthC = nil
        logWidthC = nil
        middleStack.addArrangedSubview(messagesBox)
        if chatVisible, let p = chatPanel {
            let c = p.heightAnchor.constraint(
                equalToConstant: max(140, CGFloat(ctx.settings.settings.uiLayout.chatHeight)))
            c.priority = NSLayoutConstraint.Priority(200)
            c.isActive = true
            chatHeightC = c
            middleStack.addArrangedSubview(chatDivider)
            middleStack.addArrangedSubview(p)
            let wc = p.widthAnchor.constraint(equalTo: middleStack.widthAnchor)
            wc.isActive = true
            chatWidthC = wc
        }
        if logVisible, let p = logPanel {
            let c = p.heightAnchor.constraint(
                equalToConstant: max(120, CGFloat(ctx.settings.settings.uiLayout.logHeight)))
            c.priority = NSLayoutConstraint.Priority(200)
            c.isActive = true
            logHeightC = c
            middleStack.addArrangedSubview(logDivider)
            middleStack.addArrangedSubview(p)
            let wc = p.widthAnchor.constraint(equalTo: middleStack.widthAnchor)
            wc.isActive = true
            logWidthC = wc
        }
        chatPanel?.setPolling(chatVisible)
        logPanel?.setPolling(logVisible)
        if ProcessInfo.processInfo.environment["MEA_DUMP"] != nil, !middleDumped {
            middleDumped = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let s = self else { return }
                let lines = s.middleStack.arrangedSubviews.map {
                    "\(type(of: $0)) frame=\($0.frame)"
                }.joined(separator: " | ")
                fputs("MIDSTACK align=\(s.middleStack.alignment) stack=\(s.middleStack.frame) \(lines)\n", stderr)
            }
        }
    }

    /// Test hook (tests/): the visible message rows and the log column
    /// titles on stderr, so cases do not pay for AX round-trips. Fired once,
    /// and from the MEA_SEARCH handler too — at viewDidLoad time the store
    /// may not be readable yet and the dump would capture zero rows.
    private func dumpFramesOnce() {
        guard let hv = messageTable.headerView else { fputs("FRAMES|noheader\n", stderr); return }
        fputs("FRAMES|hv=\(hv.frame)\n", stderr)
        fputs("FRAMES|tbl=\(messageTable.frame)\n", stderr)
        if let sv = hv.superview { fputs("FRAMES|sv=\(sv.frame)\n", stderr) }
        fputs("FRAMES|hcell.target=\(messageTable.tableColumns.first?.headerCell.target != nil)\n", stderr)
        if let hv = messageTable.headerView {
            let r = hv.convert(hv.bounds, to: nil)
            fputs("FRAMES|hvWin=\(r)\n", stderr)
        }
    }

    private func dumpMsgLines() {
        for m in messages {
            fputs("MSG|\(String(m.shortID, radix: 16))|\(m.senderName)|\(m.subject)|\(m.flags.joined(separator: " "))|\(m.agentDone ? 1 : 0)|\(Self.shortDate(m.date))\n", stderr)
        }
        if let p = logPanel {
            fputs("LOGHDR|\(p.columnTitles.joined(separator: "|"))\n", stderr)
        }
    }

    private func dumpTextDumpOnce() {
        guard MailStoreSupportDirectory.isTest, ProcessInfo.processInfo.environment["MEA_TEXTDUMP"] != nil, !textDumped else { return }
        textDumped = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let s = self else { return }
            s.dumpMsgLines()
            s.dumpFramesOnce()
            // AXE lines: the harness's axent/axpos read these instead of an
            // AX round-trip (JXA entireContents costs ~0.4 s per node and
            // never finishes against the 1500-row table; the raw AX API needs
            // a TCC grant the shell-launched axwalk binary does not have).
            var ax: [String] = []
            s.axWalk(s.view, &ax)
            // The count label lives in a toolbar item view, outside the
            // content view — walk the toolbar's item views too.
            if let tb = s.view.window?.toolbar {
                for it in tb.items {
                    if let v = it.view {
                        if let row = s.axRow(v, NSScreen.screens.first?.frame.height ?? 0) { ax.append(row) }
                        s.axWalk(v, &ax)
                    }
                }
            }
            fputs(ax.joined(separator: "\n") + "\n", stderr)
            // Control states change while a case types or clicks (Save wakes
            // on dirty), so keep re-emitting the AXE block every second;
            // cases read the newest block.
            Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                guard let s = self else { return }
                var ax2: [String] = ["AXEREDUMP"]
                s.dumpMsgLines()
                s.axWalk(s.view, &ax2)
                if let tb = s.view.window?.toolbar {
                    if MailStoreSupportDirectory.isTest, ProcessInfo.processInfo.environment["MEA_TEXTDUMP"] != nil {
                        fputs("TBWALK|items=\(tb.items.count)|views="
                              + tb.items.map { it in it.view == nil ? "nil" : "\(type(of: it.view!))" }.joined(separator: ",") + "\n", stderr)
                    }
                    for it in tb.items {
                        if let v = it.view {
                            if let row = s.axRow(v, NSScreen.screens.first?.frame.height ?? 0) { ax2.append(row) }
                            s.axWalk(v, &ax2)
                        }
                    }
                }
                fputs(ax2.joined(separator: "\n") + "\n", stderr)
            }
        }
    }

    /// Recursive control dump for the harness: AXE|role|title|value|enabled|x|y|w|h
    /// in top-left-origin screen coordinates (the space CGEvent clicks use).
    private func axWalk(_ v: NSView, _ out: inout [String]) {
        let screenH = NSScreen.screens.first?.frame.height ?? 0
        for sub in v.subviews {
            if let row = axRow(sub, screenH) { out.append(row) }
            axWalk(sub, &out)
        }
    }

    /// One AXE dump row for a control (the harness reads these instead of
    /// paying for AX round-trips). Toolbar item views are the control itself,
    /// so the toolbar walk feeds them through here directly.
    private func axRow(_ sub: NSView, _ screenH: CGFloat) -> String? {
        if sub is NSSecureTextField { return nil }
        var role: String?
        if let b = sub as? NSButton {
            role = (b.cell?.image != nil) ? "AXCheckBox" : "AXButton"
        } else if let tf = sub as? NSTextField {
            // Editable fields are AXTextField; labels (the toolbar count
            // among them) dump as AXStaticText so cases can read them.
            role = tf.isEditable ? "AXTextField" : "AXStaticText"
        }
        guard let role = role, let win = sub.window, !sub.isHidden else { return nil }
        let p = sub.convert(sub.bounds, to: nil)   // window base coords
        let r = NSRect(x: win.frame.minX + p.minX, y: win.frame.minY + p.minY,
                       width: p.width, height: p.height)
        let title = (sub as? NSButton)?.title ?? (sub as? NSTextField)?.stringValue ?? ""
        let value: String
        if let b = sub as? NSButton, role == "AXCheckBox" {
            value = (b.state == .on) ? "1" : "0"
        } else if let tf = sub as? NSTextField {
            value = tf.stringValue
        } else { value = "" }
        return "AXE|\(role)|\(title)|\(value)|\((sub as? NSControl)?.isEnabled ?? true ? "true" : "false")|\(Int(r.minX.rounded()))|\(Int((screenH - r.maxY).rounded()))|\(Int(r.width.rounded()))|\(Int(r.height.rounded()))"
    }

    // MARK: Settings pane (replaces the whole window, UI rework 2026-12-14)

    private func displayPane(_ pane: NSView) {
        view.window?.makeFirstResponder(nil)
        view.subviews.forEach { $0.removeFromSuperview() }
        pane.frame = view.bounds
        pane.autoresizingMask = [.width, .height]
        view.addSubview(pane)
        view.needsLayout = true
    }

    func showSettingsPane() {
        guard settingsPane?.view.superview == nil else { return }
        let pane: SettingsPaneController
        if let existing = settingsPane {
            pane = existing
            pane.reloadDraft()
        } else {
            pane = SettingsPaneController(ctx: ctx)
            pane.onInspect = { [weak self] agent in self?.showInspector(agent: agent) }
            pane.onClose = { [weak self] in self?.closeSettingsPane() }
            settingsPane = pane
        }
        view.window?.toolbar?.isVisible = false
        displayPane(pane.view)
        ctx.log.append(category: "settings", message: "settings pane opened")
    }

    func canQuitWithSettings() -> Bool {
        guard let settingsPane, settingsPane.view.superview != nil else { return true }
        return settingsPane.confirmLeaving()
    }

    private func closeSettingsPane() {
        view.window?.toolbar?.isVisible = true
        displayPane(mailContent)
        refreshAll()
    }

    /// Base header titles; the sort arrow is appended by updateHeaderArrows.
    private static let columnTitles: [String: String] = [
        "id": "ID", "agent": "\u{2713}", "flag": "\u{2606}",  // narrow columns
        "mailbox": "Mailbox", "date": "Date", "from": "From", "to": "To", "subject": "Subject",
    ]

    private func updateHeaderArrows() {
        for c in messageTable.tableColumns {
            let id = c.identifier.rawValue
            let base = Self.columnTitles[id] ?? c.title
            c.title = base + (sortKey == id ? (sortAsc ? " \u{2191}" : " \u{2193}") : "")
        }
    }

    private func layoutAddressChecks() {
        guard let header = messageTable?.headerView else { return }
        for (index, column) in messageTable.tableColumns.enumerated() {
            guard let button = addressChecks[column.identifier.rawValue] else { continue }
            let rect = header.headerRect(ofColumn: index)
            button.isHidden = rect.width < 64 || rect.height < 12
            button.frame = NSRect(x: rect.maxX - 20, y: rect.midY - 7, width: 14, height: 14)
        }
    }

    @objc private func toggleAddress(_ sender: NSButton) {
        let on = sender.state == .on
        let from = sender === addressChecks["from"]
        do {
            try ctx.settings.update {
                if from { $0.fromEmailFirst = on } else { $0.toEmailOnly = on }
            }
            reloadMessages(preserveSelection: true)
        } catch {
            sender.state = on ? .off : .on
            showMailError("Couldn’t save column preference", detail: error.localizedDescription)
        }
    }

    @objc private func viewModeChanged(_ sender: NSPopUpButton) {
        let idx = sender.indexOfSelectedItem
        guard idx >= 0, idx < ReadingViewMode.allCases.count else { return }
        let mode = ReadingViewMode.allCases[idx]
        do {
            try ctx.settings.update { $0.readingViewMode = mode.rawValue }
        } catch {
            sender.selectItem(withTitle: ReadingViewMode.parse(ctx.settings.settings.readingViewMode).title)
            showMailError("Couldn’t save the reading mode", detail: error.localizedDescription)
            return
        }
        sender.toolTip = mode.explanation
        readingTask?.cancel()
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
        ctx.log.append(category: "ui", message: "view mode: \(mode.rawValue)")
        let row = messageTable.selectedRow
        if row >= 0, row < messages.count {
            loadReading(messages[row])
        }
    }

    /// Right-click inside the Done column: bulk re-process switches
    /// (v0.20.0 request). Any other column keeps the message menu.
    private func doneColumnMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, tag: Int) {
            let it = NSMenuItem(title: title, action: #selector(markAllAgentDone(_:)),
                                keyEquivalent: "")
            it.target = self
            it.tag = tag
            it.isEnabled = !messages.isEmpty
            menu.addItem(it)
        }
        add("Mark all as done", tag: 1)
        add("Mark all as not done", tag: 0)
        return menu
    }

    @objc private func markAllAgentDone(_ sender: NSMenuItem) {
        let done = sender.tag == 1
        var n = 0
        for m in messages {
            _ = try? ctx.store.setAgentDone(accountID: m.accountID, uid: m.uid,
                                            done: done, by: "user", mailbox: m.mailbox)
            if let i = messages.firstIndex(where: { $0.shortID == m.shortID }) {
                messages[i].agentDone = done
            }
            n += 1
            if !done {
                _ = try? ctx.tasks.enqueueClassify(accountID: m.accountID, uid: m.uid,
                                                  mailbox: m.mailbox)
            }
        }
        reloadMessages(preserveSelection: true)
        let verb = done ? "marked done" : "re-opened"
        ctx.log.append(category: "agent", message: "done column: \(n) message(s) \(verb)")
    }

    /// The message column under a right-click position.
    private func columnAtEvent(_ ev: NSEvent) -> NSTableColumn? {
        guard let tv: NSTableView = messageTable else { return nil }
        let loc = tv.convert(ev.locationInWindow, from: nil)
        var x: CGFloat = 0
        for c in tv.tableColumns {
            x += c.width
            if loc.x <= x { return c }
        }
        return nil
    }

    @objc private func headerGesture(_ g: NSClickGestureRecognizer) {
        guard let hv = messageTable.headerView else { return }
        let p = g.location(in: hv)
        for button in addressChecks.values where !button.isHidden && button.frame.insetBy(dx: -3, dy: -3).contains(p) {
            button.state = button.state == .on ? .off : .on
            toggleAddress(button)
            return
        }
        let index = hv.column(at: p)
        guard messageTable.tableColumns.indices.contains(index) else { return }
        applySort(messageTable.tableColumns[index].identifier.rawValue)
    }

    struct FolderPosition: Codable {
        let changed: Date
        let selected: Int?
        let anchor: Int
        let offset: CGFloat
        func valid(at date: Date) -> Bool { (0..<3600).contains(date.timeIntervalSince(changed)) }
    }

    private var restoringFolder = false
    private var positionKey: String {
        "position.\(currentAccount.utf8.count).\(currentAccount).\(currentFolder)"
    }

    @objc private func mailScrollEnded(_ notification: Notification) { rememberPosition() }

    private func rememberPosition() {
        guard !updatingTables, !isSearchMode, !activePaths.isEmpty, !messages.isEmpty else { return }
        let visible = messageTable.visibleRect
        let top = messageTable.rows(in: visible).location
        let first = messages.indices.contains(top) ? top : 0
        let selected = messageTable.selectedRow
        let position = FolderPosition(changed: Date(),
            selected: messages.indices.contains(selected) ? messages[selected].shortID : nil,
            anchor: messages[first].shortID, offset: visible.minY - messageTable.rect(ofRow: first).minY)
        if let data = try? JSONEncoder().encode(position) {
            try? ctx.store.setMeta(positionKey, String(decoding: data, as: UTF8.self))
        }
    }

    private func savedPosition() -> FolderPosition? {
        guard let json = try? ctx.store.meta(positionKey),
              let saved = try? JSONDecoder().decode(FolderPosition.self, from: Data(json.utf8)),
              saved.valid(at: Date()) else { return nil }
        return saved
    }

    private func setFolder(account: String, mailbox: String) {
        restoringFolder = true
        currentAccount = account
        currentFolder = mailbox
        let layout = ctx.settings.settings.uiLayout
        let saved = unified ? layout.unifiedSorts[mailbox] : layout.folderSorts[account]?[mailbox]
        let sort = saved.flatMap { Self.columnTitles[$0.column] == nil ? nil : $0 } ?? defaultSort
        sortKey = sort.column
        sortAsc = sort.ascending
        updateHeaderArrows()
    }

    /// First click sorts (ascending for text columns, descending for
    /// date/id); a repeat on the same column toggles the direction.
    func applySort(_ id: String) {
        guard !activePaths.isEmpty, !currentFolder.isEmpty, Self.columnTitles[id] != nil else { return }
        if sortKey == id {
            sortAsc.toggle()
        } else {
            sortKey = id
            sortAsc = (id == "mailbox" || id == "from" || id == "to" || id == "subject")
        }
        do {
            try ctx.settings.update {
                let sort = FolderSort(column: sortKey, ascending: sortAsc)
                if unified { $0.uiLayout.unifiedSorts[currentFolder] = sort }
                else { $0.uiLayout.folderSorts[currentAccount, default: [:]][currentFolder] = sort }
            }
        } catch {
            ctx.log.append(category: "errors", level: .warn, message: "Could not save folder sort: \(error)")
        }
        updateHeaderArrows()
        reloadMessages()
        if !messages.isEmpty { messageTable.scrollRowToVisible(0) }
        rememberPosition()
    }

    /// Toolbar count label: messages in the open folder; while searching the
    /// filtered number of that folder (v0.17.0 request).
    private func updateCountLabel() {
        guard let label = countLabel else { return }
        if manualSyncStarted != nil { label.stringValue = "syncing…"; return }
        let total = isSearchMode ? activePaths.reduce(0) { $0 + ((try? ctx.store.count(accountID: $1.key, mailbox: $1.value)) ?? 0) } : messages.count
        label.stringValue = isSearchMode ? "\(messages.count) of \(total) filtered"
                                         : "\(total) messages"
    }

    @objc private func applySearchFilter(_ sender: NSMenuItem) {
        guard let token = sender.representedObject as? String else { return }
        var query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty { query = "" }
        else {
            let opposite = ["is:pending": "is:done", "is:done": "is:pending"][token]
            let tokens = MailStore.searchTokens(query)
            if let opposite, tokens.contains(where: { !$0.quoted && $0.literal.lowercased() == opposite }) {
                query = tokens.filter { $0.quoted || $0.literal.lowercased() != opposite }
                    .map { $0.quoted ? "\"\($0.literal)\"" : $0.literal }.joined(separator: " ")
            }
            if !tokens.contains(where: { !$0.quoted && $0.literal.lowercased() == token }) {
                query += (query.isEmpty ? "" : " ") + token
            }
        }
        searchField.stringValue = query
        searchChanged()
    }

    @objc private func searchChanged() {
        isSearchMode = !searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        reloadMessages()
    }

}

// MARK: - Table data & delegates

extension MainViewController: NSTableViewDataSource, NSTableViewDelegate {

    private static let dateFormatters: [DateFormatter] = {
        let formats = ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z",
                       "yyyy-MM-dd HH:mm:ss Z", "yyyy-MM-dd'T'HH:mm:ssZ",
                       "yyyy-MM-dd'T'HH:mm:ss.SSSZ"]
        return formats.map { f in
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = f
            return df
        }
    }()

    private static let shortDateFormatter: DateFormatter = {
        let df = DateFormatter()
        // Seconds matter for mail (v0.17.0): "28 Oct 21:00:05".
        df.dateFormat = "d MMM HH:mm:ss"
        return df
    }()

    static func shortDate(_ s: String) -> String {
        for df in dateFormatters where !s.isEmpty {
            if let d = df.date(from: s) { return shortDateFormatter.string(from: d) }
        }
        return String(s.prefix(16))
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === folderTable ? folderRows.count : messages.count
    }

    // MARK: - Table layout persistence (v0.15.0)

    private func applySavedTableLayout(_ table: NSTableView, key: String) {
        table.applyTableLayout(key: key, ctx.settings.settings.uiLayout.tables[key])
        // The restore itself fires columnDidResize for every width it sets;
        // saving those transient values is what polluted the settings file
        // (v0.15.1), so the save is muted briefly around a restore.
        layoutSaveSuppressedUntil = Date().addingTimeInterval(1.5)
    }

    /// Debounced: a reorder or a width drag fires many events per second.
    private func scheduleTableLayoutSave() {
        guard Date() >= layoutSaveSuppressedUntil else { return }
        tableLayoutSaveTimer?.invalidate()
        tableLayoutSaveTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.folderTable.tableLayoutSave(key: "folders", into: self.ctx.settings)
            self.messageTable.tableLayoutSave(key: self.messageLayoutKey, into: self.ctx.settings)
        }
    }

    func tableViewColumnDidMove(_ notification: Notification) {
        guard isViewLoaded else { return }
        scheduleTableLayoutSave()
        layoutAddressChecks()
    }
    func tableViewColumnDidResize(_ notification: Notification) {
        guard isViewLoaded else { return }
        if MailStoreSupportDirectory.isTest, ProcessInfo.processInfo.environment["MEA_TEXTDUMP"] != nil {
            fputs("RESIZE|\(notification.userInfo ?? [:])\n", stderr)
        }
        // v0.25.0: a width written during loadView re-entered this delegate
        // synchronously and the app never finished launching — one resize at
        // a time.
        guard !inColumnResize else { return }
        inColumnResize = true
        defer { inColumnResize = false }
        scheduleTableLayoutSave()
        layoutAddressChecks()
    }

    /// Mailbox list label; marks the account's spam folder so the user can
    /// see which one the agent moves spam into (v0.13.4 request).
    private func folderLabel(_ accountID: String, _ name: String) -> String {
        if unified { return catalog.first { $0.key == name }?.title ?? name }
        return name == ctx.sync.spamMailbox(accountID: accountID) ? "\(name)  (spam)" : name
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        if tableView === folderTable, !unified, folderRows.indices.contains(row) {
            let item = folderRows[row]
            guard item.isHeader, !item.isStatus, let color = mailboxTints[item.accountID] else { return nil }
            let header = NSTableRowView()
            header.backgroundColor = color
            return header
        }
        guard tableView === messageTable else { return nil }
        let id = NSUserInterfaceItemIdentifier("messageRow")
        let view = tableView.makeView(withIdentifier: id, owner: self) as? MessageRowView ?? MessageRowView()
        view.identifier = id
        updateWorkingRow(view, at: row)
        return view
    }


    @objc private func userScrolledMail(_ notification: Notification) {
        nextFollowTime = CACurrentMediaTime() + 8
    }

    // Leave most of the viewport ahead of the agent in either sort direction.
    static func followOffset(row: NSRect, visible: NSRect) -> CGFloat? {
        guard visible.height >= row.height, row.height > 0 else { return nil }
        let room = visible.height - row.height
        if row.maxY > visible.maxY { return row.minY - visible.minY - room * 0.22 }
        if row.minY < visible.minY { return row.minY - visible.minY - room * 0.78 }
        return nil
    }

    private func followWorkingMessage() {
        let now = CACurrentMediaTime()
        guard now >= nextFollowTime, !updatingTables, messageTable.window?.isVisible == true,
              !messageTable.isHiddenOrHasHiddenAncestor,
              let task = ctx.loop.workingMessage, activePaths[task.accountID] == task.mailbox,
              let index = messages.firstIndex(where: { ($0.accountID, $0.mailbox, $0.uid) == task }),
              index < messageTable.numberOfRows,
              let clip = messageTable.enclosingScrollView?.contentView,
              let offset = Self.followOffset(row: messageTable.rect(ofRow: index),
                                             visible: messageTable.visibleRect) else { return }
        var bounds = clip.bounds
        bounds.origin.y += offset.rounded()
        let target = clip.constrainBoundsRect(bounds).origin
        guard target != clip.bounds.origin else { return }
        nextFollowTime = now + 1.5
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            clip.scroll(to: target)
            rememberPosition()
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.38
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                clip.animator().setBoundsOrigin(target)
            } completionHandler: { [weak self] in
                guard let self, self.activePaths[task.accountID] == task.mailbox else { return }
                self.rememberPosition()
            }
        }
    }

    private func refreshWorkingRows() {
        messageTable.enumerateAvailableRowViews { view, index in
            self.updateWorkingRow(view, at: index)
        }
    }

    private func updateWorkingRow(_ view: NSTableRowView, at index: Int) {
        guard let row = view as? MessageRowView else { return }
        guard messages.indices.contains(index) else {
            row.isWorking = false
            return
        }
        let message = messages[index]
        let processing = ctx.loop.workingMessage.map { $0 == (message.accountID, message.mailbox, message.uid) } ?? false
        row.isWorking = processing || starBatches.values.contains {
            $0.ids.contains(message.shortID)
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let key = tableColumn?.identifier.rawValue ?? ""
        if tableView === folderTable {
            guard row >= 0, row < folderRows.count else { return nil }
            let r = folderRows[row]
            let id = NSUserInterfaceItemIdentifier("folderCell-\(key)")
            let cell = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? textCell(id)
            cell.textField?.textColor = .labelColor
            cell.toolTip = r.name
            if unified, !r.isHeader, let folder = catalog.first(where: { $0.key == r.name }) {
                cell.toolTip = folder.paths.map { "\(accountLabels[$0.key] ?? $0.key) · \($0.value)" }.sorted().joined(separator: "\n")
            }
            if key == "name" {
                if r.isStatus {
                    let d = NSFont.systemFont(ofSize: 10).fontDescriptor
                        .withSymbolicTraits(.italic)
                    cell.textField?.font = NSFont(descriptor: d, size: 10)
                    cell.textField?.textColor = .secondaryLabelColor
                    cell.textField?.stringValue = r.name
                } else if r.isHeader {
                    cell.textField?.font = .systemFont(ofSize: 12, weight: .semibold)
                    cell.textField?.textColor = unified ? .secondaryLabelColor : .labelColor
                    cell.textField?.stringValue = r.name
                } else {
                    let title = folderLabel(r.accountID, r.name)
                    let symbol: String
                    if unified ? r.name == "Spam" : title != r.name { symbol = "tray.full" }
                    else {
                        switch r.name.lowercased() {
                        case "inbox": symbol = "tray"
                        case "drafts": symbol = "doc"
                        case "sent", "sent items": symbol = "paperplane"
                        case "deleted items", "trash": symbol = "trash"
                        case "archive": symbol = "archivebox"
                        default: symbol = "folder"
                        }
                    }
                    let label = NSMutableAttributedString(string: " ")
                    if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
                        let attachment = NSTextAttachment()
                        attachment.image = image.withSymbolConfiguration(.init(hierarchicalColor: tableView.isRowSelected(row) ? .labelColor : .controlAccentColor))
                        attachment.bounds = NSRect(x: 0, y: -3, width: 17, height: 15)
                        label.append(NSAttributedString(attachment: attachment))
                    }
                    label.append(NSAttributedString(string: "  " + title, attributes: [.font: NSFont.systemFont(ofSize: 13)]))
                    cell.textField?.attributedStringValue = label
                    cell.textField?.setAccessibilityLabel(title)
                }
            } else {
                cell.textField?.textColor = .secondaryLabelColor
                cell.textField?.alignment = .right
                cell.textField?.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
                cell.textField?.stringValue = r.isHeader || r.isStatus ? "" : "\(r.count)"
            }
            return cell
        }
        guard row >= 0, row < messages.count else { return nil }
        let m = messages[row]
        switch key {
        case "id":
            let id = NSUserInterfaceItemIdentifier("idCell")
            let cell = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? textCell(id)
            cell.textField?.stringValue = m.shortHex
            cell.textField?.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            cell.textField?.textColor = .secondaryLabelColor
            return cell
        case "agent":
            let id = NSUserInterfaceItemIdentifier("agentCell")
            let wrapper = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? {
                let w = NSTableCellView()
                w.identifier = id
                let b = NSButton()
                b.isBordered = false
                b.imagePosition = .imageOnly
                b.imageScaling = .scaleProportionallyDown
                b.identifier = NSUserInterfaceItemIdentifier("agentBtn")
                b.translatesAutoresizingMaskIntoConstraints = false
                w.addSubview(b)
                NSLayoutConstraint.activate([
                    b.leadingAnchor.constraint(equalTo: w.leadingAnchor),
                    b.trailingAnchor.constraint(equalTo: w.trailingAnchor),
                    b.topAnchor.constraint(equalTo: w.topAnchor),
                    b.bottomAnchor.constraint(equalTo: w.bottomAnchor),
                ])
                return w
            }()
            guard let button = wrapper.subviews.compactMap({ $0 as? NSButton }).first else {
                return wrapper
            }
            if button.target == nil {
                button.target = self
                button.action = #selector(toggleAgentDone(_:))
            }
            // Checkmark icon in the same visual language as the star:
            // outline when the agent has not processed the message, filled
            // when it has (v0.15.3, replaces the checkbox). The button fills
            // the cell so the whole narrow column is clickable.
            let agentOn = m.agentDone
            let agentImg = (agentOn ? "checkmark.circle" : "circle.dotted")
            if let img = NSImage(systemSymbolName: agentImg,
                                 accessibilityDescription: "processed by agent") {
                button.image = img.withSymbolConfiguration(
                    NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)) ?? img
                button.contentTintColor = agentOn ? .secondaryLabelColor : .controlAccentColor
                button.toolTip = agentOn ? "Done · click to review on the next run" : "Pending · click to skip"
            }
            button.tag = row
            return wrapper
        case "flag":
            let id = NSUserInterfaceItemIdentifier("flagCell")
            let wrapper = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? {
                let w = NSTableCellView()
                w.identifier = id
                let b = NSButton()
                b.isBordered = false
                b.imagePosition = .imageOnly
                b.imageScaling = .scaleProportionallyDown
                b.identifier = NSUserInterfaceItemIdentifier("flagBtn")
                b.translatesAutoresizingMaskIntoConstraints = false
                w.addSubview(b)
                NSLayoutConstraint.activate([
                    b.leadingAnchor.constraint(equalTo: w.leadingAnchor),
                    b.trailingAnchor.constraint(equalTo: w.trailingAnchor),
                    b.topAnchor.constraint(equalTo: w.topAnchor),
                    b.bottomAnchor.constraint(equalTo: w.bottomAnchor),
                ])
                return w
            }()
            guard let button = wrapper.subviews.compactMap({ $0 as? NSButton }).first else {
                return wrapper
            }
            if button.target == nil {
                button.target = self
                button.action = #selector(toggleFlagStar(_:))
            }
            // The star is a control, not a label: clicking it toggles the
            // Attention star on that row (v0.15.3).
            let starOn = m.isFlagged
            if let img = NSImage(systemSymbolName: starOn ? "star.fill" : "star",
                                 accessibilityDescription: "Attention star") {
                button.image = img.withSymbolConfiguration(
                    NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)) ?? img
                button.contentTintColor = starOn ? .systemOrange : .tertiaryLabelColor
                button.toolTip = starOn ? "Remove Attention star" : "Set Attention star"
            }
            button.tag = row
            return wrapper
        default:
            let id = NSUserInterfaceItemIdentifier("textCell-\(key)")
            let cell = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? textCell(id)
            (cell as? ClipLineCellView)?.mailboxTint = unified && key == "mailbox" ? mailboxTints[m.accountID] : nil
            cell.textField?.stringValue = messageText(m, column: key)
            cell.textField?.textColor = key == "date" ? .secondaryLabelColor : .labelColor
            cell.textField?.font = .systemFont(ofSize: key == "date" ? 11 : 13, weight: key == "from" || (!m.agentDone && key == "subject") ? .medium : .regular)
            cell.toolTip = key == "mailbox" ? "\(accountLabels[m.accountID] ?? m.accountID) · \(m.mailbox)" : cell.textField?.stringValue
            return cell
        }
    }

    static func recipients(_ text: String, addresses: Bool) -> String {
        var quoted = false, escaped = false, angle = false
        var entries = [String]()
        var field = ""
        for char in text {
            defer { escaped = char == "\\" && !escaped }
            if !escaped {
                if char == "\"" { quoted.toggle() }
                if !quoted {
                    if char == "<" { angle = true }
                    if char == ">" { angle = false }
                    if !angle && (char == "," || char == ";") {
                        entries.append(field)
                        field = ""
                        continue
                    }
                }
            }
            field.append(char)
        }
        entries.append(field)
        return entries.compactMap { value -> String? in
            let part = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !part.isEmpty else { return nil }
            guard let l = part.lastIndex(of: "<"), let r = part.lastIndex(of: ">"), l < r else { return part }
            var name = String(part[..<l]).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
            var email = String(part[part.index(after: l)..<r]).trimmingCharacters(in: .whitespacesAndNewlines)
            if name.contains("@") && !email.contains("@") { swap(&name, &email) }
            return (addresses || name.isEmpty) && !email.isEmpty ? email : name
        }.joined(separator: ", ")
    }

    func messageText(_ m: MailMessage, column: String) -> String {
        switch column {
        case "mailbox": return accountLabels[m.accountID] ?? m.accountID
        case "id": return m.shortHex
        case "date": return Self.shortDate(m.date)
        case "from":
            if ctx.settings.settings.fromEmailFirst && !m.sender.isEmpty { return m.sender }
            return m.senderName.isEmpty ? m.sender : m.senderName
        case "to": return Self.recipients(m.to, addresses: ctx.settings.settings.toEmailOnly)
        case "subject":
            // The search is folder-scoped (v0.15.0), so a mailbox prefix
            // would repeat the same folder on every row.
            return m.subject.isEmpty ? "(no subject)" : m.subject
        case "snippet": return m.snippet
        default: return ""
        }
    }

    private func textCell(_ id: NSUserInterfaceItemIdentifier) -> NSTableCellView {
        let cell = ClipLineCellView()
        cell.identifier = id
        let tf = PassthroughLabel(labelWithString: "")
        tf.translatesAutoresizingMaskIntoConstraints = false
        // v0.20.0: plain cut instead of an ellipsis — the clip cell draws a
        // thin grey line at the border so the cut stays visible.
        tf.lineBreakMode = .byClipping
        tf.font = .systemFont(ofSize: 12)
        cell.addSubview(tf)
        NSLayoutConstraint.activate([
            tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        cell.textField = tf
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        tableView === folderTable ? (!folderRows[row].isHeader && !folderRows[row].isStatus) : true
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updatingTables, let tv = notification.object as? NSTableView else { return }
        if tv === folderTable {
            let row = tv.selectedRow
            if row >= 0, row < folderRows.count, !folderRows[row].isHeader {
                setFolder(account: folderRows[row].accountID, mailbox: folderRows[row].name)
                isSearchMode = false
                searchField.stringValue = ""
                reloadMessages()
            }
            return
        }
        guard tv === messageTable else { return }
        if unified { updateLearningButton() }
        rememberPosition()
        let row = tv.selectedRow
        self.ctx.log.append(category: "ui", message: "didSelectRow row=\(row) count=\(messages.count)")
        if row >= 0, row < messages.count { loadReading(messages[row]) }
        else { clearReading() }
    }

    func tableView(_ tableView: NSTableView, menuFor event: NSEvent?) -> NSMenu? {
        guard tableView === messageTable else { return nil }
        if let event, let c = columnAtEvent(event), c.identifier.rawValue == "agent" {
            return doneColumnMenu()
        }
        return messageMenu()
    }
}

// MARK: - Toolbar delegate

extension MainViewController: NSSplitViewDelegate {
    /// Column dividers dragged: keep the black seam lines on the seams and
    /// persist the new widths (debounced) so the next launch restores them.
    func splitViewDidResizeSubviews(_ notification: Notification) {
        placeColumnDividerLines()
        scheduleColumnDividerSave()
    }

    /// Clamp a dragged divider to the pane minimums (left 150 / middle 320 /
    /// right 280). Without this the min-width constraints fight the drag
    /// mid-move and re-solve on release: the other columns jump and the
    /// divider snaps back (v0.14.1 report).
    func splitView(_ splitView: NSSplitView, constrainAt x: CGFloat,
                   forDivider dividerIndex: Int) -> CGFloat {
        let panes = splitView.arrangedSubviews
        guard panes.count >= 3 else { return x }
        let mins: [CGFloat] = [150, 320, 280]
        let total = panes.prefix(3).reduce(0) { $0 + $1.frame.width }
        var lo: CGFloat = 0
        for i in 0...dividerIndex { lo += mins[i] }
        var hi = total
        for i in (dividerIndex + 1)...2 { hi -= mins[i] }
        return min(max(x, lo), hi)
    }
}

extension MainViewController: NSToolbarDelegate {
    private enum TI {
        static let count = NSToolbarItem.Identifier("count")
        static let search = NSToolbarItem.Identifier("search")
        static let receiveNow = NSToolbarItem.Identifier("receiveNow")
        static let runNow = NSToolbarItem.Identifier("runNow")
        static let stop = NSToolbarItem.Identifier("stop")
        static let timerSwitch = NSToolbarItem.Identifier("timerSwitch")
        static let chat = NSToolbarItem.Identifier("chat")
        static let log = NSToolbarItem.Identifier("log")
        static let settings = NSToolbarItem.Identifier("settings")
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [TI.count, TI.search, .flexibleSpace, TI.receiveNow, TI.runNow, TI.stop,
         TI.timerSwitch, .flexibleSpace, TI.chat, TI.log, TI.settings]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.space, .flexibleSpace] + toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        func make(_ id: NSToolbarItem.Identifier, symbol: String, label: String,
                  key: String, mods: NSEvent.ModifierFlags, action: Selector,
                  tint: NSColor? = nil) -> NSToolbarItem {
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = label
            item.paletteLabel = label
            item.toolTip = label
            if let tint,
               let img = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [tint])) {
                item.image = img
            } else {
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            }
            item.isBordered = true
            item.target = self
            item.action = action
            // Key equivalents live in the main menu (AppDelegate), not the toolbar.
            return item
        }
        switch id {
        case TI.count:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Messages"
            item.paletteLabel = "Messages"
            item.toolTip = "Messages in the open folder (filtered count while searching)"
            item.view = countLabel
            return item
        case TI.search:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Search"
            item.paletteLabel = "Search"
            item.toolTip = "Search mail"
            searchField.placeholderString = "Search or filter"
            searchField.target = self
            searchField.action = #selector(searchChanged)
            searchField.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([searchField.widthAnchor.constraint(equalToConstant: 240)])
            item.view = searchField
            return item
        case TI.receiveNow:
            // v0.25.5: a standard bordered item like Stop/Chat — the busy
            // state swaps item.image to pre-rendered spin frames
            // (ToolbarBusySpinner) instead of mounting a custom view.
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Sync"
            item.paletteLabel = "Sync"
            item.toolTip = "Sync (⇧⌘R)"
            item.isBordered = true
            item.image = MainViewController.receiveGlyph()
            item.target = self
            item.action = #selector(receiveNowAction)
            receiveItem = item
            receiveSpinner = ToolbarBusySpinner(item: item,
                                                restImage: MainViewController.receiveGlyph(),
                                                symbol: "arrow.triangle.2.circlepath",
                                                tag: "sync")
            if receiveBusy { receiveSpinner?.spinning = true }
            return item
        case TI.runNow:
            // v0.25.4: spinning gear while the agent loop works (timer,
            // wake or click alike). v0.25.5: standard bordered item +
            // ToolbarBusySpinner, same recipe as Sync.
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Run agent now"
            item.paletteLabel = "Run agent now"
            item.toolTip = "Run agent now (⌘R)"
            item.isBordered = true
            item.image = MainViewController.runGlyph()
            item.target = self
            item.action = #selector(runNowAction)
            runItem = item
            runSpinner = ToolbarBusySpinner(item: item,
                                            restImage: MainViewController.runGlyph(),
                                            symbol: "gearshape.2.fill",
                                            tag: "run")
            if runBusy { runSpinner?.spinning = true }
            return item
        case TI.stop:
            let item = NSToolbarItem(itemIdentifier: id)
            let button = GuardedStopButton()
            button.onStop = { [weak self] in self?.forceStop() }
            item.label = "Emergency stop"
            item.paletteLabel = item.label
            item.isBordered = false
            item.view = button
            if flag { guardedStop = button }
            return item
        case TI.timerSwitch:
            let item = NSToolbarItem(itemIdentifier: id)
            item.label = "Timer"
            item.paletteLabel = "Timer"
            item.toolTip = "Run the agent on a timer (off = manual iterations only)"
            item.isBordered = true
            item.image = MainViewController.tumblerImage(on: ctx.settings.settings.llm.autoRun)
            item.target = self
            item.action = #selector(timerToolbarAction)
            timerItem = item
            return item
        case TI.chat:
            return make(id, symbol: "bubble.left", label: "Agent chat panel", key: "l", mods: .command, action: #selector(openChatAction))
        case TI.log:
            return make(id, symbol: "text.rectangle", label: "Log", key: "", mods: [], action: #selector(openLogAction))
        case TI.settings:
            return make(id, symbol: "gearshape", label: "Settings", key: ",", mods: .command, action: #selector(openSettingsAction))
        default:
            return nil
        }
    }
}

// MARK: - WKWebView navigation (links open in the default app)

extension MainViewController: WKNavigationDelegate {
    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url,
           url.scheme == "http" || url.scheme == "https" || url.scheme == "mailto" {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(navigationAction.request.url?.scheme == "about" ? .allow : .cancel)
    }
}

// MARK: - Hairline divider (middle column stack)

/// Compact toolbar tumbler (SPEC §6.1): a 26×15 track with a sliding knob —
/// accent-filled and knob-right when on, grey and knob-left when off. Smaller
/// than NSSwitch; the paired label next to it spells the state out.

/// 6 pt grab strip over a window border edge: shows the horizontal resize
/// cursor and drives the frame drag itself, because the panes' own cursor
/// rects swallow the border zone (v0.14.2).
final class EdgeGrabView: NSView {
    var isLeftEdge = false
    var onDrag: ((EdgeGrabView, NSEvent) -> Void)?

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) { }
    override func mouseDragged(with event: NSEvent) { onDrag?(self, event) }
}

/// Keep the visible rule thin while offering an eleven-point hit area.
final class SeamView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height).fill()
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var onDrag: ((SeamView, NSEvent) -> Void)?
    var onDragEnd: (() -> Void)?

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) { }
    override func mouseDragged(with event: NSEvent) { onDrag?(self, event) }
    override func mouseUp(with event: NSEvent) { onDragEnd?() }
}

/// 9 pt grab band showing a bold black line; dragging resizes the pane above
/// through the controller's height constraints. `onDragEnd` fires on mouse-up
/// so the controller can persist the new size (v0.13.0).
final class HairDivider: NSView {
    var onDrag: ((CGFloat) -> Void)?
    var onDragEnd: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        heightAnchor.constraint(equalToConstant: 9).isActive = true
        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = NSColor.separatorColor.cgColor
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.heightAnchor.constraint(equalToConstant: 3),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeUpDown)
    }

    override func mouseDragged(with event: NSEvent) {
        onDrag?(event.deltaY)
    }

    override func mouseUp(with event: NSEvent) {
        onDragEnd?()
    }
}
