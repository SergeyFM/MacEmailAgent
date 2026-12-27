import AppKit
import CoreGraphics
import Foundation

let pid = Int32(CommandLine.arguments[1])!
let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
if CommandLine.arguments.count == 4 {
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
          let x = Double(CommandLine.arguments[2]), let y = Double(CommandLine.arguments[3]) else { exit(2) }
    for window in info {
        guard let bounds = window[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: bounds),
              rect.contains(CGPoint(x: x, y: y)),
              window[kCGWindowLayer as String] as? Int == 0 else { continue }
        exit(window[kCGWindowOwnerPID as String] as? Int32 == pid ? 0 : 2)
    }
    exit(2)
}
for w in info {
    guard let opid = w[kCGWindowOwnerPID as String] as? Int32, opid == pid else { continue }
    let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
    let name = w[kCGWindowName as String] as? String ?? ""
    let layer = w[kCGWindowLayer as String] as? Int ?? -999
    print("WIN layer=\(layer) name='\(name)' x=\(b["X"] ?? "?") y=\(b["Y"] ?? "?") w=\(b["Width"] ?? "?") h=\(b["Height"] ?? "?")")
}