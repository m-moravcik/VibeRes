// Runs only inside the check's virtual machine: it drives the app through the
// accessibility API and posts real clicks, which must never happen on a
// person's Mac.
//
//   ax <bundle id> menu                  click the status item
//   ax <bundle id> press <label> [role]  AXPress the first match
//   ax <bundle id> frames                "icon=x,y,WxH window=x,y,WxH keep=yes"
import AppKit
import ApplicationServices

func attr(_ e: AXUIElement, _ n: String) -> AnyObject? {
    var v: AnyObject?
    return AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success ? v : nil
}
func kids(_ e: AXUIElement) -> [AXUIElement] { (attr(e, "AXChildren") as? [AXUIElement]) ?? [] }
func role(_ e: AXUIElement) -> String { attr(e, "AXRole") as? String ?? "?" }
// nil when the position or size cannot be read: zeros would pass for a popover
// under its icon.
func frame(_ e: AXUIElement) -> CGRect? {
    var p = CGPoint.zero, s = CGSize.zero
    guard let position = attr(e, "AXPosition"), let size = attr(e, "AXSize"),
          AXValueGetValue(position as! AXValue, .cgPoint, &p),
          AXValueGetValue(size as! AXValue, .cgSize, &s) else { return nil }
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
func text(_ r: CGRect?) -> String {
    guard let r else { return "none" }
    return "\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width))x\(Int(r.height))"
}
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

var isVirtual: Int32 = 0
var isVirtualSize = MemoryLayout<Int32>.size
sysctlbyname("kern.hv_vmm_present", &isVirtual, &isVirtualSize, nil, 0)
guard isVirtual == 1 else { stop("refusing to run outside a virtual machine", 6) }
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
    guard let icon, let f = frame(icon) else { stop("no status item", 4) }
    click(CGPoint(x: f.midX, y: f.midY))
case "press":
    let wanted = args.count > 4 ? args[4] : nil
    guard args.count > 3, let e = windows.lazy.compactMap({ find($0, args[3], wanted) }).first else {
        stop("not found: \(args.dropFirst(3).joined(separator: " "))", 4)
    }
    if AXUIElementPerformAction(e, "AXPress" as CFString) != .success {
        stop("press failed: \(label(e))", 5)
    }
case "frames":
    let keep = windows.contains { find($0, "Keep", "AXButton") != nil }
    let window = text(windows.first.flatMap(frame))
    print("icon=\(text(icon.flatMap(frame))) window=\(window) keep=\(keep ? "yes" : "no")")
default:
    exit(2)
}
