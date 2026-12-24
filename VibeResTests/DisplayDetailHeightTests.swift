import AppKit
import SwiftUI
import Testing
@testable import VibeRes

/// The popover window takes its height from the detail view's first layout.
/// macOS 15 keeps that height when the display is opened through accessibility
/// (what VoiceOver does), so a first guess taller than the content stays: the
/// list guessed at its 480-point cap made 527 points with the header, around
/// 367 points of content.
@Suite("Display detail height", .serialized)
@MainActor
struct DisplayDetailHeightTests {
    @Test("The first layout is already as tall as the content")
    func firstLayoutMatchesSettled() throws {
        let store = DisplayStore.forTesting()
        // This machine's own modes, cut to a list shorter than the cap: rows
        // are what the first layout has to measure.
        let real = try #require(store.displays.first)
        store.showForDemo([DisplayInfo(id: real.id, name: real.name, isMain: true,
                                       modes: real.modes, currentMode: real.currentMode,
                                       groups: Array(real.groups.prefix(5)))])
        let hosting = NSHostingView(rootView: DisplayDetailView(displayID: real.id)
            .environment(store)
            .environment(Preferences())
            .frame(width: Design.Layout.popoverWidth)
            .fixedSize(horizontal: false, vertical: true))

        let first = hosting.fittingSize.height

        let window = NSWindow(
            contentRect: NSRect(x: -20_000, y: -20_000, width: Design.Layout.popoverWidth, height: 600),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        for _ in 0..<3 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            hosting.layoutSubtreeIfNeeded()
        }

        // Within a point: with screens of different scale attached, the measure
        // without a window and the one in it round to different pixel grids.
        let settled = hosting.fittingSize.height
        #expect(abs(first - settled) <= 1, "first \(first), settled \(settled)")
    }
}
