// Runs only inside the check's virtual machine: it drives the app through the
// accessibility API and posts real clicks, which must never happen on a
// person's Mac.
//
//   ax <bundle id> menu                  click the status item
//   ax <bundle id> press <label> [role]  AXPress the first match
//   ax <bundle id> click <label> [role]  mouse click on the first match
//   ax <bundle id> frames                "icon=x,y,WxH window=x,y,WxH keep=yes"
//   ax <bundle id> dump                  the accessibility tree
import AppKit
import ApplicationServices

func attr(_ e: AXUIElement, _ n: String) -> AnyObject? {
    var v: AnyObject?
    return AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success ? v : nil
}
func kids(_ e: AXUIElement) -> [AXUIElement] { (attr(e, "AXChildren") as? [AXUIElement]) ?? [] }
func role(_ e: AXUIElement) -> String { attr(e, "AXRole") as? String ?? "?" }
func frame(_ e: AXUIElement) -> CGRect {
    var p = CGPoint.zero, s = CGSize.zero
    if let v = attr(e, "AXPosition") { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
    if let v = attr(e, "AXSize") { AXValueGetValue(v as! AXValue, .cgSize, &s) }
    return CGRect(origin: p, size: s)
}
func label(_ e: AXUIElement) -> String {
    ["AXTitle", "AXDescription", "AXValue", "AXIdentifier"]
        .compactMap { n in attr(e, n).map { "\($0)" } }
        .filter { !$0.isEmpty }
        .joined(separator: " | ")
}
func find(_ e: AXUIElement, _ query: String, _ wanted: String?, _ depth: Int = 0) -> AXUIElement? {
    if depth > 14 { return nil }
    if label(e).contains(query), wanted == nil || role(e) == wanted { return e }
    for k in kids(e) { if let hit = find(k, query, wanted, depth + 1) { return hit } }
    return nil
}
func dump(_ e: AXUIElement, _ depth: Int) {
    if depth > 14 { return }
    print(String(repeating: "  ", count: depth) + "\(role(e)) [\(label(e))] \(text(frame(e)))")
    kids(e).forEach { dump($0, depth + 1) }
}
func text(_ r: CGRect) -> String { "\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width))x\(Int(r.height))" }
func click(_ p: CGPoint) {
    for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        usleep(80_000)
    }
}
func stop(_ message: String, _ code: Int32) -> Never {
    print(message)
    exit(code)
}

let args = CommandLine.arguments
guard args.count >= 3 else { stop("usage: ax <bundle id> <command>", 2) }
guard AXIsProcessTrusted() else { stop("no accessibility permission in the guest", 3) }
guard let running = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == args[1] }) else {
    stop("\(args[1]) is not running", 4)
}
let app = AXUIElementCreateApplication(running.processIdentifier)
AXUIElementSetMessagingTimeout(app, 5)
let windows = (attr(app, "AXWindows") as? [AXUIElement]) ?? []
let icon = attr(app, "AXExtrasMenuBar").flatMap { kids($0 as! AXUIElement).first }

switch args[2] {
case "menu":
    guard let icon else { stop("no status item", 4) }
    let f = frame(icon)
    click(CGPoint(x: f.midX, y: f.midY))
case "press", "click":
    let wanted = args.count > 4 ? args[4] : nil
    guard args.count > 3, let e = windows.lazy.compactMap({ find($0, args[3], wanted) }).first else {
        stop("not found: \(args.dropFirst(3).joined(separator: " "))", 4)
    }
    if args[2] == "click" {
        click(CGPoint(x: frame(e).midX, y: frame(e).midY))
    } else if AXUIElementPerformAction(e, "AXPress" as CFString) != .success {
        stop("press failed: \(label(e))", 5)
    }
case "frames":
    let keep = windows.contains { find($0, "Keep", "AXButton") != nil }
    let window = windows.first.map { text(frame($0)) } ?? "none"
    print("icon=\(icon.map { text(frame($0)) } ?? "none") window=\(window) keep=\(keep ? "yes" : "no")")
case "dump":
    windows.forEach { dump($0, 0) }
default:
    exit(2)
}
