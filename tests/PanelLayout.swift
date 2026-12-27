import AppKit

@main struct PanelLayout {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let ctx = try AppContext.make()
        let main = MainViewController(ctx: ctx)
        let root = main.view
        let window = NSWindow(contentRect: root.frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentViewController = main
        let split = root.subviews.compactMap { $0 as? NSSplitView }.first!
        let middle = split.arrangedSubviews[1] as! NSStackView
        for size in [NSSize(width: 1250, height: 780), NSSize(width: 1080, height: 540)] {
            window.setContentSize(size)
            root.layoutSubtreeIfNeeded()
            let heights = split.arrangedSubviews.map { $0.frame.height }
            for (chat, log) in [(true,false),(true,true),(false,true),(false,false)] {
                if chat != log { main.toggleChatPanelFromMenu() }
                else { main.toggleLogPanelFromMenu() }
                root.layoutSubtreeIfNeeded()
                let handles = root.subviews.compactMap { $0 as? SeamView }
                for (i, handle) in handles.enumerated() {
                    let before = handle.frame.midX
                    let delta: CGFloat = chat ? -14 : 14
                    let point = NSPoint(x: before + 4, y: handle.frame.midY)
                    precondition(root.hitTest(point) === handle)
                    let event = NSEvent.mouseEvent(with: .leftMouseDragged, location: root.convert(NSPoint(x: before + delta, y: point.y), to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                    handle.mouseDragged(with: event)
                    handle.mouseUp(with: event)
                    root.layoutSubtreeIfNeeded()
                    fputs("divider \(i) moved \(before) -> \(handle.frame.midX)\n",stderr)
                    precondition(abs(handle.frame.midX - before - delta) <= 2)
                }
                let views = middle.arrangedSubviews
                let panels = views.filter { $0 is LogPanelView || $0 is ChatPanelView }
                precondition(panels.contains { $0 is ChatPanelView } == chat)
                precondition(panels.contains { $0 is LogPanelView } == log)
                precondition(!log || views.last is LogPanelView)
                precondition(heights == split.arrangedSubviews.map { $0.frame.height })
                precondition(views.first!.frame.height >= 119)
                precondition(panels.allSatisfy { abs($0.frame.width - middle.bounds.width) < 1 && $0.frame.height >= 120 })
                print("PASS", size, chat, log, middle.bounds.size)
            }
        }
    }
}
