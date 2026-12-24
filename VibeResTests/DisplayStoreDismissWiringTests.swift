import CoreGraphics
import Foundation
import Testing
@testable import VibeRes

/// `RefreshTransition.shouldDismissMenuBarPopover` says the popover should only
/// close when the display *set* changed or the main display was swapped — a
/// mode-only change leaves it open so the user can see the outcome note and the
/// Revert row.
///
/// The wake path honours that. The debounced reconfiguration path discarded the
/// transition and dismissed unconditionally, which closed the popover roughly
/// 200 ms after every resolution change and made the 0.8.0 fallback warning
/// effectively invisible on the happy path.
///
/// These tests drive the wiring rather than the rule: `refreshTransition` is
/// already covered in DisplayStoreRefreshTests, and a test of the rule alone
/// would have passed before the fix.
@Suite("Popover dismissal wiring")
@MainActor
struct DisplayStoreDismissWiringTests {
    @Test("A refresh that changes no displays must not close the popover")
    func modeOnlyRefreshKeepsPopoverOpen() async {
        let store = DisplayStore.forTesting()
        var dismissals = 0
        store.dismissStalePopoverOverride = { dismissals += 1 }

        // Nothing about the attached displays changes during the test, so the
        // transition is neither setChanged nor mainSwapped.
        store.scheduleRefresh()
        try? await Task.sleep(for: .milliseconds(400))

        #expect(dismissals == 0, "the popover was dismissed for a refresh that changed nothing")
    }

    // MARK: A main-display swap VibeRes made itself
    //
    // A profile that moves the main display used to close the popover about
    // 200 ms after the apply: the reconfiguration refresh saw the swap and
    // dismissed, and that refresh was the very one that rolls the cards'
    // numbers, moves the MAIN badge and turns the pill active.

    private static let swap = DisplayStore.RefreshTransition(setChanged: false, mainSwapped: true)

    @Test("A swap VibeRes made keeps the popover open and re-anchors it on close")
    func ownSwapKeepsPopoverOpen() {
        let store = DisplayStore.forTesting()
        var dismissals = 0
        store.dismissStalePopoverOverride = { dismissals += 1 }
        store.popoverIsOpenOverride = { true }
        let now = Date()

        store.expectOwnMainChange(now: now)
        store.handlePopover(after: Self.swap, now: now.addingTimeInterval(0.4))

        #expect(dismissals == 0)
        #expect(store.popoverNeedsReanchor)

        store.popoverDidClose()
        #expect(dismissals == 1, "closing the popover did not re-anchor its window")
        #expect(!store.popoverNeedsReanchor)

        store.popoverDidClose()
        #expect(dismissals == 1, "a later close re-anchored again")
    }

    @Test("A swap VibeRes made after the popover already closed re-anchors at once")
    func ownSwapWithPopoverClosedReanchorsAtOnce() {
        let store = DisplayStore.forTesting()
        var dismissals = 0
        store.dismissStalePopoverOverride = { dismissals += 1 }
        store.popoverIsOpenOverride = { false }
        let now = Date()

        store.expectOwnMainChange(now: now)
        store.handlePopover(after: Self.swap, now: now.addingTimeInterval(0.4))

        #expect(dismissals == 1, "a popover closed before the refresh kept its stale anchor")
        #expect(!store.popoverNeedsReanchor)
    }

    @Test("A swap made in System Settings still closes the popover at once")
    func foreignSwapDismisses() {
        let store = DisplayStore.forTesting()
        var dismissals = 0
        store.dismissStalePopoverOverride = { dismissals += 1 }

        store.handlePopover(after: Self.swap)

        #expect(dismissals == 1)
        #expect(!store.popoverNeedsReanchor)
    }

    @Test("An expectation that has run out does not hide a later swap")
    func staleExpectationExpires() {
        let store = DisplayStore.forTesting()
        var dismissals = 0
        store.dismissStalePopoverOverride = { dismissals += 1 }
        let now = Date()

        store.expectOwnMainChange(now: now)
        store.handlePopover(
            after: Self.swap,
            now: now.addingTimeInterval(DisplayStore.ownMainChangeWindow + 1)
        )

        #expect(dismissals == 1)
    }

    @Test("Each expectation covers one swap")
    func expectationIsConsumed() {
        let store = DisplayStore.forTesting()
        var dismissals = 0
        store.dismissStalePopoverOverride = { dismissals += 1 }
        store.popoverIsOpenOverride = { true }
        let now = Date()

        store.expectOwnMainChange(now: now)
        store.handlePopover(after: Self.swap, now: now)
        store.handlePopover(after: Self.swap, now: now.addingTimeInterval(0.1))

        #expect(dismissals == 1, "a second swap rode on the first one's expectation")
    }

    @Test("A display set change still closes the popover, even after our own swap")
    func setChangeAlwaysDismisses() {
        let store = DisplayStore.forTesting()
        var dismissals = 0
        store.dismissStalePopoverOverride = { dismissals += 1 }

        store.expectOwnMainChange()
        store.handlePopover(after: .init(setChanged: true, mainSwapped: true))

        #expect(dismissals == 1)
    }

    // MARK: Where the popover goes after a display change (macOS 15)

    @Test("A refresh after a display change puts the open popover back")
    func refreshReanchors() async {
        let store = DisplayStore.forTesting()
        var reanchors = 0
        store.reanchorPopoverOverride = { reanchors += 1 }

        store.scheduleRefresh()
        try? await Task.sleep(for: .milliseconds(400))

        #expect(reanchors == 1)
    }

    /// Frames read in a macOS 15.7 virtual machine, in AppKit coordinates:
    /// the menu bar icon, and where the system had opened the popover under it
    /// before the resolution changed.
    @Test("The popover goes where the system opens it", arguments: [
        // 1 920 × 1 200, the list of sizes open.
        (CGRect(x: 1663, y: 1176, width: 38, height: 24), CGSize(width: 298, height: 565), 1920.0, CGPoint(x: 1403, y: 609)),
        // 1 600 × 1 200, the display list.
        (CGRect(x: 1343, y: 1176, width: 38, height: 24), CGSize(width: 298, height: 207), 1600.0, CGPoint(x: 1083, y: 967)),
    ])
    func popoverOrigin(item: CGRect, size: CGSize, screenWidth: Double, expected: CGPoint) {
        let screen = CGRect(x: 0, y: 0, width: screenWidth, height: 1200)
        #expect(DisplayStore.popoverOrigin(popover: size, statusItem: item, screen: screen) == expected)
    }

    /// Read on macOS 27, whose system places the popover itself: the case the
    /// macOS 15 readings lack, an icon with room to its right.
    @Test("Where there is room, the popover's left edge follows the icon's")
    func popoverOriginWithRoom() {
        let origin = DisplayStore.popoverOrigin(
            popover: CGSize(width: 298, height: 207),
            statusItem: CGRect(x: 1293, y: 1050, width: 38, height: 30),
            screen: CGRect(x: 0, y: 0, width: 1920, height: 1080)
        )
        #expect(origin == CGPoint(x: 1293, y: 841))
    }

    /// From the review of the macOS 15 change: with two displays the popover
    /// must not move under the other display's icon. The first icon is the
    /// macOS 15.7 reading above, the second the macOS 27 one, placed to its
    /// right.
    @Test("The popover keeps to the menu bar icon on its own screen")
    func statusItemOnPopoverScreen() {
        let left = (frame: CGRect(x: 1663, y: 1176, width: 38, height: 24),
                    screen: CGRect(x: 0, y: 0, width: 1920, height: 1200))
        let right = (frame: CGRect(x: 3213, y: 1050, width: 38, height: 30),
                     screen: CGRect(x: 1920, y: 0, width: 1920, height: 1080))

        #expect(DisplayStore.statusItem(for: right.screen, among: [left, right])?.frame == right.frame)
        #expect(DisplayStore.statusItem(for: left.screen, among: [right, left])?.frame == left.frame)
        #expect(DisplayStore.statusItem(for: nil, among: [right, left])?.frame == right.frame)
    }
}
