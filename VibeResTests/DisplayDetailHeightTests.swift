import AppKit
import SwiftUI
import Testing
@testable import VibeRes

/// The popover window takes its height from the detail view's first layout.
/// macOS 15 keeps that height when the display is opened through accessibility
/// (what VoiceOver does), so a first guess taller than the content left the
/// window 565 points tall around 367 points of content.
@Suite("Display detail height", .serialized)
@MainActor
struct DisplayDetailHeightTests {
    @Test("The first layout is already as tall as the content")
    func firstLayoutMatchesSettled() {
        let store = DisplayStore.forTesting()
        store.showForDemo([DisplayInfo(id: 101, name: "Display", isMain: true,
                                       modes: [], currentMode: nil, groups: [])])
        let hosting = NSHostingView(rootView: DisplayDetailView(displayID: 101)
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

        #expect(first == hosting.fittingSize.height)
    }
}
