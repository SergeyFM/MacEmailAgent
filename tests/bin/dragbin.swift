import CoreGraphics
import Foundation

// dragbin X1 Y1 X2 Y2 — press, move, release (divider and column drags).
let a = CommandLine.arguments
guard a.count >= 5,
      let x1 = Double(a[1]), let y1 = Double(a[2]),
      let x2 = Double(a[3]), let y2 = Double(a[4]) else {
    fputs("usage: dragbin X1 Y1 X2 Y2\n", stderr)
    exit(2)
}
let src = CGEventSource(stateID: .hidSystemState)
let p1 = CGPoint(x: x1, y: y1)
let p2 = CGPoint(x: x2, y: y2)
if let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p1, mouseButton: .left) {
    down.post(tap: .cghidEventTap)
}
usleep(120_000)
// Intermediate moves so AppKit sees a drag, not a click.
for t in stride(from: 0.25, through: 1.0, by: 0.25) {
    let p = CGPoint(x: x1 + (x2 - x1) * CGFloat(t), y: y1 + (y2 - y1) * CGFloat(t))
    if let move = CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left) {
        move.post(tap: .cghidEventTap)
    }
    usleep(40_000)
}
if let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p2, mouseButton: .left) {
    up.post(tap: .cghidEventTap)
}