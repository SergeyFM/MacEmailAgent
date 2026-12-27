import CoreGraphics
import Foundation

// clickbin X Y [right] [shift] — a single click (down + up) at one point;
// "right" for a right-click (v0.20.0 Done-column menu), "shift" adds the
// shift modifier (v0.25.4 range selection: click a row, shift+click another).
let a = CommandLine.arguments
guard a.count >= 3, let x = Double(a[1]), let y = Double(a[2]) else {
    fputs("usage: clickbin X Y [right] [shift]\n", stderr)
    exit(2)
}
let right = a.contains { $0 == "right" }
let shift = a.contains { $0 == "shift" }
let p = CGPoint(x: x, y: y)
let src = CGEventSource(stateID: .hidSystemState)
let downType: CGEventType = right ? .rightMouseDown : .leftMouseDown
let upType: CGEventType = right ? .rightMouseUp : .leftMouseUp
let button: CGMouseButton = right ? .right : .left
if let down = CGEvent(mouseEventSource: src, mouseType: downType, mouseCursorPosition: p, mouseButton: button),
   let up = CGEvent(mouseEventSource: src, mouseType: upType, mouseCursorPosition: p, mouseButton: button) {
    if shift {
        down.flags = [.maskShift]
        up.flags = [.maskShift]
    }
    down.post(tap: .cghidEventTap)
    usleep(60_000)
    up.post(tap: .cghidEventTap)
}