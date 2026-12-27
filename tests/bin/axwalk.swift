import ApplicationServices
import Foundation

// axwalk — native AX walker for the test harness (JXA's entireContents costs
// ~0.4 s per node and dies on the 1500-row table; this walks in-process).
//
//   axwalk dump <pid>                          ROLE|title|value|enabled lines
//                                              (buttons, fields, static text,
//                                              checkboxes — axent's format)
//   axwalk pos <pid> ROLE TITLE [needValue]    screen x y of the first match
//                                              ("none none" when absent);
//                                              TITLE "" = any; needValue 1 =
//                                              value must be non-empty.
let a = CommandLine.arguments
guard a.count >= 3, let pid = Int32(a[2]) else {
    fputs("usage: axwalk dump|pos PID ...\n", stderr)
    exit(2)
}
let app = AXUIElementCreateApplication(pid)

func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
    var v: CFTypeRef?
    if AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success { return v }
    return nil
}

func str(_ el: AXUIElement, _ name: String) -> String {
    guard let v = attr(el, name) else { return "" }
    if CFGetTypeID(v) == CFStringGetTypeID() { return (v as! CFString) as String }
    return ""
}

func children(_ el: AXUIElement) -> [AXUIElement] {
    guard let v = attr(el, kAXChildrenAttribute as String),
          CFGetTypeID(v) == CFArrayGetTypeID() else { return [] }
    return (v as! [AXUIElement])
}

func enabled(_ el: AXUIElement) -> String {
    guard let v = attr(el, kAXEnabledAttribute as String) else { return "true" }
    if CFGetTypeID(v) == CFBooleanGetTypeID() {
        return CFBooleanGetValue((v as! CFBoolean)) ? "true" : "false"
    }
    return "true"
}

let mode = a[1]
let wantedRoles: Set<String> = ["AXButton", "AXTextField", "AXStaticText", "AXCheckBox"]

func dump(_ el: AXUIElement, _ out: inout [String]) {
    let role = str(el, kAXRoleAttribute as String)
    if wantedRoles.contains(role) {
        // v0.25.7: help (tooltip) is the identity of the standard toolbar
        // buttons — their AXTitle is empty.
        out.append("\(role)|\(str(el, kAXTitleAttribute as String))|\(str(el, kAXValueAttribute as String))|\(enabled(el))|help=\(str(el, kAXHelpAttribute as String))")
    }
    for c in children(el) { dump(c, &out) }
}

func find(_ el: AXUIElement, role: String, title: String, needValue: Bool) -> AXUIElement? {
    if str(el, kAXRoleAttribute as String) == role {
        let t = str(el, kAXTitleAttribute as String)
        let v = str(el, kAXValueAttribute as String)
        if (title.isEmpty || t == title) && (!needValue || !v.isEmpty) { return el }
    }
    for c in children(el) {
        if let hit = find(c, role: role, title: title, needValue: needValue) { return hit }
    }
    return nil
}

// v0.25.4 batch 9: every match in document order — `pos` takes an optional
// nth so cases can reach the third "INBOX" without
// hardcoding screen coordinates.
func findAll(_ el: AXUIElement, role: String, title: String, needValue: Bool,
             into out: inout [AXUIElement]) {
    if str(el, kAXRoleAttribute as String) == role {
        let t = str(el, kAXTitleAttribute as String)
        let v = str(el, kAXValueAttribute as String)
        if (title.isEmpty || t == title || v == title) && (!needValue || !v.isEmpty) { out.append(el) }
    }
    for c in children(el) {
        findAll(c, role: role, title: title, needValue: needValue, into: &out)
    }
}

func role(_ el: AXUIElement) -> String { str(el, kAXRoleAttribute as String) }
// The main WINDOW only: when the cursor hovers a button macOS shows a
// tooltip as its own AXHelpTag window (often windows[0] — it stole the
// walk and the toolbar vanished from it).
guard let wins = attr(app, kAXWindowsAttribute as String),
      CFGetTypeID(wins) == CFArrayGetTypeID(),
      let w0 = (wins as! [AXUIElement]).first(where: { role($0) == "AXWindow" })
else {
    print(mode == "pos" ? "none none" : "")
    exit(0)
}

// v0.25.7: the standard toolbar buttons expose an EMPTY AXTitle (the item
// label renders below the icon and is not the button's AX title) — their
// identity is the AXHelp tooltip. `posh` matches an AXButton whose help
// CONTAINS the text (e.g. "Run agent now" or "Sync").
func findHelp(_ el: AXUIElement, contains: String) -> AXUIElement? {
    if str(el, kAXRoleAttribute as String) == "AXButton" {
        let h = str(el, kAXHelpAttribute as String)
        if h.contains(contains) { return el }
    }
    for c in children(el) {
        if let hit = findHelp(c, contains: contains) { return hit }
    }
    return nil
}

if mode == "dump" {
    var out: [String] = []
    dump(w0, &out)
    print(out.joined(separator: "\n"))
} else if mode == "posh" {
    guard a.count >= 4 else { fputs("usage: axwalk posh PID HELP_TEXT\n", stderr); exit(2) }
    if let hit = findHelp(w0, contains: a[3]),
       let posV = attr(hit, kAXPositionAttribute as String),
       let sizeV = attr(hit, kAXSizeAttribute as String),
       CFGetTypeID(posV) == AXValueGetTypeID(), CFGetTypeID(sizeV) == AXValueGetTypeID() {
        var p = CGPoint.zero
        var s = CGSize.zero
        AXValueGetValue((posV as! AXValue), .cgPoint, &p)
        AXValueGetValue((sizeV as! AXValue), .cgSize, &s)
        print("\(Int((p.x + s.width / 2).rounded())) \(Int((p.y + s.height / 2).rounded()))")
    } else {
        print("none none")
    }
} else if mode == "pos" {
    guard a.count >= 5 else { fputs("usage: axwalk pos PID ROLE TITLE [needValue] [nth]\n", stderr); exit(2) }
    let role = a[3]
    let title = a[4]
    let needValue = a.count >= 6 && a[5] == "1"
    let nth = a.count >= 7 ? (Int(a[6]) ?? 1) : 1
    var hits: [AXUIElement] = []
    findAll(w0, role: role, title: title, needValue: needValue, into: &hits)
    let hit = hits.count >= nth ? hits[nth - 1] : nil
    if let hit = hit,
       let posV = attr(hit, kAXPositionAttribute as String),
       let sizeV = attr(hit, kAXSizeAttribute as String),
       CFGetTypeID(posV) == AXValueGetTypeID(), CFGetTypeID(sizeV) == AXValueGetTypeID() {
        var p = CGPoint.zero
        var s = CGSize.zero
        AXValueGetValue((posV as! AXValue), .cgPoint, &p)
        AXValueGetValue((sizeV as! AXValue), .cgSize, &s)
        print("\(Int((p.x + s.width / 2).rounded())) \(Int((p.y + s.height / 2).rounded()))")
    } else {
        print("none none")
    }
} else {
    fputs("usage: axwalk dump|pos PID ...\n", stderr)
    exit(2)
}