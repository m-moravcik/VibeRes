// Live Revert check for one display on the test Mac. It applies one mode through
// DisplayStore, runs DisplayStore.performRevert, and reads the mode back from
// the system. The display's original mode is restored at the end in every case.
// Debug harness only: scripts/revert-live.sh compiles it with the Core sources.
import AppKit
import CoreGraphics
import Foundation

func say(_ s: String) { print(s) }

func describe(_ m: CGDisplayMode?) -> String {
    guard let m else { return "unknown" }
    return "\(m.width)x\(m.height) @\(Int(m.refreshRate))Hz [id=\(m.ioDisplayModeID)]"
}

func currentMode(of id: CGDirectDisplayID) -> CGDisplayMode? {
    DisplayManager.snapshot().first(where: { $0.id == id })?.currentMode
}

// usage: revert-live <displayID> <WxH@Hz>
let args = CommandLine.arguments
guard args.count == 3, let displayID = UInt32(args[1]) else {
    say("usage: revert-live <displayID> <WxH@Hz>")
    exit(2)
}
let spec = args[2].split(separator: "@")
let dims = spec.first?.split(separator: "x") ?? []
guard spec.count == 2, dims.count == 2, let width = Int(dims[0]), let height = Int(dims[1]),
      let hz = Int(spec[1]) else {
    say("error: target must look like 1280x720@60")
    exit(2)
}

MainActor.assumeIsolated {
    let store = DisplayStore()
    say("store sees \(store.displays.count) displays; system sees \(DisplayManager.snapshot().map { $0.id })")
    guard let display = store.displays.first(where: { $0.id == displayID }),
          let original = display.currentMode else {
        say("error: display \(displayID) not found or its current mode is unreadable")
        exit(1)
    }
    guard let target = display.modes.first(where: {
        $0.width == width && $0.height == height && Int($0.refreshRate) == hz
            && $0.ioDisplayModeID != original.ioDisplayModeID
    }) else {
        say("error: no other mode \(width)x\(height)@\(hz) on display \(displayID); original is \(describe(original))")
        exit(1)
    }
    say("original: \(describe(original))")

    store.apply(target, to: displayID)
    let afterApply = currentMode(of: displayID)
    say("after apply: \(describe(afterApply))")
    let applied = afterApply?.ioDisplayModeID == target.ioDisplayModeID

    let restored = store.performRevert()
    let afterRevert = currentMode(of: displayID)
    say("after revert: \(describe(afterRevert)) restored=\(restored)")
    let back = afterRevert?.ioDisplayModeID == original.ioDisplayModeID

    if !back {
        // Safety net: put the original mode back directly, so the display is not left changed.
        var config: CGDisplayConfigRef?
        if CGBeginDisplayConfiguration(&config) == .success, let config {
            CGConfigureDisplayWithDisplayMode(config, displayID, original, nil)
            CGCompleteDisplayConfiguration(config, .permanently)
        }
        say("safety restore to original: \(describe(currentMode(of: displayID)))")
    }
    say("result: applied=\(applied) reverted=\(back)")
    exit(applied && back ? 0 : 1)
}
