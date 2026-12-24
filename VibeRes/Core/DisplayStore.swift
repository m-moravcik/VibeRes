import AppKit
import CoreGraphics
import Observation
import SwiftUI

/// Observable view-model the UI binds to. Refreshes the display list when the menu opens
/// and whenever macOS posts a reconfiguration event (display added, removed, mode changed
/// from System Settings while we're running).
@Observable
@MainActor
final class DisplayStore {
    private(set) var displays: [DisplayInfo] = []
    /// The last thing that went wrong, as a value the UI localises. See
    /// `UserFacingProblem` for why this is not a `String`.
    private(set) var lastError: UserFacingProblem?

    /// Clears the error row. Nothing else did: only the *next successful*
    /// apply reset it, so a failed revert left a red line in the popover with
    /// no way to acknowledge it.
    func dismissLastError() {
        lastError = nil
    }

    /// Single-step revert history. Populated by `apply(...)` on user clicks
    /// and by ProfileStore on profile apply.
    let revert = RevertHistory()

    /// Called after a resolution switch went through: a mode applied from the
    /// menu, or a revert that restored at least one display's mode. Never on
    /// a refresh, a failed apply, a click on the mode already in use, a revert
    /// that only moved the menu bar back or a hover preview. The menu bar icon
    /// plays its switch animation from here.
    @ObservationIgnored
    var onModeSwitch: (() -> Void)?

    /// Bumps once each time the active display *set* (not just modes) changes —
    /// i.e. a monitor was added or removed. Profile re-evaluation goes through
    /// `autoApplyToken` and `onAutoApplyNeeded`.
    private(set) var setChangeToken: Int = 0

    /// Bumps when saved profiles should be re-evaluated: display set changes,
    /// and settled wake refreshes where macOS may have reset modes even though
    /// the same physical monitors are still attached.
    private(set) var autoApplyToken: Int = 0

    /// Called each time `autoApplyToken` goes up, from the store itself. The
    /// app wires it to `ProfileStore.autoApply`. Auto-apply used to hang off a
    /// view's `onChange` of the token, and a MenuBarExtra's views do not
    /// update while the popover is closed: a monitor connected at 23:19 was
    /// auto-applied at 23:20, when the popover was next opened, so the
    /// resolution changed on a click of the menu bar icon.
    @ObservationIgnored
    var onAutoApplyNeeded: (() -> Void)?

    /// Bumps the token and asks for auto-apply. Internal for the wiring test.
    func bumpAutoApplyToken() {
        autoApplyToken &+= 1
        onAutoApplyNeeded?()
    }

    private var registered = false
    private var pendingRefresh: Task<Void, Never>?
    private var pendingWakeRefresh: Task<Void, Never>?
    private var wakeRefreshGeneration = 0
    /// Set of display IDs currently considered "active". Mutated only on the
    /// main actor inside `applyRefresh`; compared against the next snapshot to
    /// detect add/remove events.
    private var lastDisplayIDs: Set<CGDirectDisplayID> = []

    struct RefreshTransition: Equatable {
        let setChanged: Bool
        let mainSwapped: Bool

        var shouldBumpSetChangeToken: Bool { setChanged }
        var shouldDismissMenuBarPopover: Bool { setChanged || mainSwapped }

        /// What a reconfiguration refresh does with an open popover.
        ///
        /// A swap made in System Settings strands the popover's window on the
        /// old primary, so it closes and re-anchors at once. A swap VibeRes
        /// made itself, from a profile's main pin while the popover was open,
        /// keeps it open: the refresh that sees the swap is the one that rolls
        /// the cards' numbers, moves the MAIN badge and turns the pill active,
        /// and closing ~200 ms later used to throw all of that away. Its window
        /// is re-anchored when the user closes it instead.
        func popoverAction(ownMainChangeExpected: Bool) -> PopoverAction {
            if setChanged { return .dismiss }
            guard mainSwapped else { return .keepOpen }
            return ownMainChangeExpected ? .reanchorOnClose : .dismiss
        }
    }

    enum PopoverAction: Equatable {
        case keepOpen
        case reanchorOnClose
        case dismiss
    }

    struct CallbackRefreshDecision: Equatable {
        let shouldCancelPendingRefresh: Bool
        let shouldScheduleDebouncedRefresh: Bool
    }

    struct CurrentModeSignature: Equatable {
        let displayID: CGDirectDisplayID
        let modeID: Int32?
    }

    struct WakeRefreshEffect: Equatable {
        let shouldClearRevertHistory: Bool
        let shouldBumpAutoApplyToken: Bool
    }

    nonisolated static func refreshTransition(
        previousIDs: Set<CGDirectDisplayID>,
        previousMainID: CGDirectDisplayID?,
        nowIDs: Set<CGDirectDisplayID>,
        nowMainID: CGDirectDisplayID?
    ) -> RefreshTransition {
        let setChanged = nowIDs != previousIDs
        let mainSwapped = previousMainID != nil
            && nowMainID != nil
            && previousMainID != nowMainID
        return RefreshTransition(setChanged: setChanged, mainSwapped: mainSwapped)
    }

    nonisolated static func callbackRefreshDecision(wakeRefreshActive: Bool) -> CallbackRefreshDecision {
        CallbackRefreshDecision(
            shouldCancelPendingRefresh: wakeRefreshActive,
            shouldScheduleDebouncedRefresh: !wakeRefreshActive
        )
    }

    nonisolated static func currentModeSignatures(_ displays: [DisplayInfo]) -> [CurrentModeSignature] {
        displays
            .map { CurrentModeSignature(displayID: $0.id, modeID: $0.currentMode?.ioDisplayModeID) }
            .sorted { $0.displayID < $1.displayID }
    }

    nonisolated static func currentModesChanged(
        previous: [CurrentModeSignature],
        now: [CurrentModeSignature]
    ) -> Bool {
        previous != now
    }

    /// Backoff for the post-wake settle loop. The full run is 3.75 s, which is
    /// the *ceiling*, not the price: `wakeSettled` stops as soon as two
    /// consecutive samples agree.
    nonisolated static let wakeSettleDelaysMs = [250, 500, 1000, 2000]

    /// True when the display list has stopped moving and the settle loop can
    /// commit early.
    ///
    /// Compared on `CurrentModeSignature`, which carries both the display id
    /// and its current mode, so "settled" means the same monitors at the same
    /// modes twice running — not merely the same count. An empty list is never
    /// settled: that is the transient window this loop exists to ride out.
    nonisolated static func wakeSettled(
        previous: [CurrentModeSignature]?,
        now: [CurrentModeSignature]
    ) -> Bool {
        guard let previous, !now.isEmpty else { return false }
        return previous == now
    }

    nonisolated static func wakeRefreshEffect(
        transition: RefreshTransition,
        modesChanged: Bool
    ) -> WakeRefreshEffect {
        let sameDisplaySetModeChanged = !transition.setChanged && modesChanged
        return WakeRefreshEffect(
            shouldClearRevertHistory: sameDisplaySetModeChanged,
            shouldBumpAutoApplyToken: sameDisplaySetModeChanged
        )
    }

    init() {
        refresh()
        lastDisplayIDs = Set(displays.map(\.id))
        registerReconfigurationCallback()
        // Launch race: when the app starts via Launch-at-Login (or wakes
        // alongside the login session), WindowServer may not yet answer
        // CGGetActiveDisplayList, so the initial snapshot is empty and no
        // reconfiguration callback ever fires (nothing *changed*, displays
        // were always there from the user's POV). Retry a few times with
        // backoff to recover without requiring a manual Refresh click.
        if displays.isEmpty {
            scheduleInitialRetries()
        }
        // Belt-and-braces safety net: CGDisplayRegisterReconfigurationCallback
        // occasionally misses certain System Settings changes (notably "move
        // menu bar to other display"). NSApplication.didChangeScreenParameters
        // fires reliably for those, so we observe both and reuse the same
        // scheduleRefresh path.
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Hop onto the MainActor even though `.main` queue already runs
            // here — Swift 6 strict concurrency requires the explicit boundary
            // because the observer closure itself isn't actor-isolated.
            Task { @MainActor in self?.scheduleRefresh() }
        }
        // Wake-from-sleep doesn't always fire a CG reconfiguration callback
        // (the display set is unchanged), but the same launch-race window
        // can recur — WindowServer briefly returns an empty or incomplete
        // list before settling. Re-run the retry loop in callback mode so
        // the final settled set still triggers auto-apply.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                Log.display.info("didWakeNotification: scheduling settled refresh, displaysBefore=\(self.displays.count)")
                self.scheduleWakeRefresh()
            }
        }
    }

    /// Re-runs `refresh()` a handful of times after a moment, in case the
    /// caller hit a transient empty-list window (launch race, wake-from-sleep).
    /// Stops as soon as any display appears.
    private func scheduleInitialRetries(
        triggeredByCallback: Bool = false,
        stopWhenDisplayAppears: Bool = true
    ) {
        Task { @MainActor [weak self] in
            for delayMs in [250, 500, 1000, 2000] {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard let self else { return }
                let transition = self.applyRefresh(triggeredByCallback: triggeredByCallback)
                if triggeredByCallback && transition.shouldDismissMenuBarPopover {
                    self.dismissStaleMenuBarPopover()
                }
                if stopWhenDisplayAppears && !self.displays.isEmpty { return }
            }
        }
    }

    /// Wake can expose transient empty or partial display lists. Sample for a
    /// short settle window, then commit only the last snapshot so auto-apply
    /// does not run against a known-transient setup.
    private func scheduleWakeRefresh() {
        pendingRefresh?.cancel()
        pendingRefresh = nil
        pendingWakeRefresh?.cancel()
        wakeRefreshGeneration &+= 1
        let generation = wakeRefreshGeneration
        let preWakeModes = Self.currentModeSignatures(displays)
        pendingWakeRefresh = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.wakeRefreshGeneration == generation {
                    self.pendingWakeRefresh = nil
                }
            }

            var settledDisplays: [DisplayInfo] = []
            var previousSample: [CurrentModeSignature]?
            for (index, delayMs) in Self.wakeSettleDelaysMs.enumerated() {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard !Task.isCancelled else { return }
                settledDisplays = self.liveSnapshot()
                let sample = Self.currentModeSignatures(settledDisplays)
                Log.display.debug("wakeRefresh sample \(index + 1): displaysNow=\(settledDisplays.count) previouslyCommitted=\(self.displays.count)")
                // Two consecutive identical samples mean the window server has
                // settled. Sitting out the rest of the window costs the user
                // 3 more seconds of a stale display list and an equally
                // delayed auto-apply, for no extra certainty.
                if Self.wakeSettled(previous: previousSample, now: sample) {
                    Log.display.info("wakeRefresh settled early at sample \(index + 1)")
                    break
                }
                previousSample = sample
            }

            guard !Task.isCancelled else { return }
            let transition = self.commitSettledWake(settledDisplays, preWake: preWakeModes)
            self.dismissStaleMenuBarPopover()
            Log.display.info("wakeRefresh committed: setChanged=\(transition.setChanged) mainSwapped=\(transition.mainSwapped) displaysNow=\(self.displays.count) token=\(self.setChangeToken)")

            if self.displays.isEmpty {
                self.scheduleInitialRetries(triggeredByCallback: true, stopWhenDisplayAppears: false)
            }
        }
    }

    func refresh() {
        applyRefresh(triggeredByCallback: false)
    }

    #if DEBUG
    /// Demo seam for the README motion harness (`MotionDemo`): shows `snapshot`
    /// as if macOS had reported it, so the popover can be drawn in the state a
    /// switch would leave it in without switching anything. Debug builds only.
    func showForDemo(_ snapshot: [DisplayInfo]) {
        displays = snapshot
        lastDisplayIDs = Set(snapshot.map(\.id))
        demoSnapshot = { snapshot }
    }

    /// Demo seam for the profile harness (`ProfileDemo`): what every refresh
    /// reads instead of asking macOS, so the real refresh paths (the debounced
    /// reconfiguration refresh above all) run on a demo display list. Nil
    /// reads the live list. Debug builds only.
    @ObservationIgnored
    var demoSnapshot: (() -> [DisplayInfo])?
    #endif

    /// The display list as macOS reports it, or the demo's in a harness.
    func liveSnapshot() -> [DisplayInfo] {
        #if DEBUG
        if let demoSnapshot { return demoSnapshot() }
        #endif
        return DisplayManager.snapshot()
    }

    /// Coalesces bursts of reconfiguration callbacks (macOS often fires several in rapid
    /// succession during a single mode change) into one refresh ~200ms after the last event.
    /// This also avoids briefly seeing transient/ghost displays during the change.
    /// Internal rather than fileprivate so tests can drive the debounced
    /// reconfiguration path directly instead of posting a global notification.
    func scheduleRefresh() {
        let decision = Self.callbackRefreshDecision(wakeRefreshActive: pendingWakeRefresh != nil)
        if decision.shouldCancelPendingRefresh {
            pendingRefresh?.cancel()
            pendingRefresh = nil
        }
        guard decision.shouldScheduleDebouncedRefresh else {
            Log.display.debug("scheduleRefresh deferred: wake refresh active")
            return
        }

        pendingRefresh?.cancel()
        pendingRefresh = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, let self else { return }
            // Act on `RefreshTransition.popoverAction`. Dismissing
            // unconditionally closed the popover ~200ms after every mode change,
            // because a resolution change also fires a reconfiguration
            // callback — taking the outcome note and the Revert row with it.
            self.handlePopover(after: self.applyRefresh(triggeredByCallback: true))
            // After the dismissal above, so a popover that just closed is
            // left alone.
            self.reanchorOpenPopover()
        }
    }

    /// How long after VibeRes moved the main display a swap seen by a
    /// reconfiguration refresh counts as its own. The refresh comes ~200 ms
    /// after the last callback; this only has to outlast that, and stays
    /// short so a swap made in System Settings soon after still closes the
    /// popover.
    static let ownMainChangeWindow: TimeInterval = 3

    private var ownMainChangeDeadline: Date?

    /// Set when the popover stayed open across a main-display swap VibeRes
    /// made; its window is re-anchored once it closes (`popoverDidClose`).
    private(set) var popoverNeedsReanchor = false

    /// Called right after VibeRes itself moved the main display while the
    /// popover is open (a profile's main pin), so the refresh that follows
    /// keeps the popover open. See `RefreshTransition.popoverAction`.
    func expectOwnMainChange(now: Date = Date()) {
        ownMainChangeDeadline = now.addingTimeInterval(Self.ownMainChangeWindow)
    }

    /// Acts on a reconfiguration refresh's transition. Internal so the wiring
    /// can be tested with a synthetic transition.
    func handlePopover(after transition: RefreshTransition, now: Date = Date()) {
        let ownExpected = ownMainChangeDeadline.map { now < $0 } ?? false
        switch transition.popoverAction(ownMainChangeExpected: ownExpected) {
        case .keepOpen:
            break
        case .reanchorOnClose:
            ownMainChangeDeadline = nil
            reanchorAfterOwnMainChange()
        case .dismiss:
            dismissStaleMenuBarPopover()
        }
    }

    /// Re-anchors the popover's window after VibeRes moved the main display:
    /// at once when the popover is closed, otherwise once it closes.
    private func reanchorAfterOwnMainChange() {
        if popoverIsOpen {
            popoverNeedsReanchor = true
        } else {
            dismissStaleMenuBarPopover()
        }
    }

    /// The popover closed. If it stayed open across a main-display swap, its
    /// window gets the re-anchoring a swap in System Settings gets at once,
    /// now that closing it cannot take anything off screen.
    func popoverDidClose() {
        guard popoverNeedsReanchor else { return }
        popoverNeedsReanchor = false
        dismissStaleMenuBarPopover()
    }

    /// Re-snapshots the display list and bumps `setChangeToken` if a display
    /// was added or removed since the last snapshot. Mode-only changes don't
    /// bump the token — we don't want auto-apply to fight the user when they
    /// manually pick a different resolution.
    ///
    /// Also detects "main display swap" — when the same monitors stay
    /// attached but the user moves the menu bar from one to the other via
    /// System Settings → Displays → Arrange. The MenuBarExtra panel's
    /// cached coordinates point at the old primary; without the swap
    /// trigger the popover appears off-screen on the new primary's edge.
    @discardableResult
    private func applyRefresh(triggeredByCallback: Bool) -> RefreshTransition {
        applySnapshot(liveSnapshot(), triggeredByCallback: triggeredByCallback)
    }

    @discardableResult
    func applySnapshot(
        _ snapshot: [DisplayInfo],
        triggeredByCallback: Bool
    ) -> RefreshTransition {
        let previousMainID = displays.first(where: { $0.isMain })?.id
        displays = snapshot
        let nowIDs = Set(displays.map(\.id))
        let nowMainID = displays.first(where: { $0.isMain })?.id

        let transition = Self.refreshTransition(
            previousIDs: lastDisplayIDs,
            previousMainID: previousMainID,
            nowIDs: nowIDs,
            nowMainID: nowMainID
        )

        // The refresh right after a write of our own can see a list that
        // transiently leaves out the display just switched. That must not
        // drop its Revert entry or trial membership: only a disconnect seen by
        // a later refresh does, and `lastDisplayIDs` is left alone so that
        // refresh still sees the set change.
        let transientAfterOwnWrite = refreshingAfterOwnWrite
        if transition.setChanged, transientAfterOwnWrite {
            // keep trial and history as they are
        } else if transition.setChanged, !pendingConfirmations.isEmpty {
            // A trial on a display that is gone has nothing left to keep or
            // undo; the displays still here keep their countdown.
            pendingConfirmations.removeAll { !nowIDs.contains($0.display) }
            revert.forget(displaysOtherThan: nowIDs)
            if pendingConfirmations.isEmpty {
                endPendingConfirmation()
            }
        } else if transition.setChanged,
           revert.entries.contains(where: { !nowIDs.contains($0.displayID) })
            || revert.beforeMainID.map({ !nowIDs.contains($0) }) == true {
            revert.clear()
        }

        if triggeredByCallback {
            Log.display.debug("reconfiguration: \(Self.describe(displays))", detail: displays.map(\.name).joined(separator: "; "))
            if transition.shouldBumpSetChangeToken {
                setChangeToken &+= 1
                bumpAutoApplyToken()
                Log.display.info("applyRefresh bump: setChanged=\(transition.setChanged) mainSwapped=\(transition.mainSwapped) setToken=\(self.setChangeToken) autoApplyToken=\(self.autoApplyToken) ids=\(nowIDs.map { String($0) }.joined(separator: ","))")
            } else if transition.shouldDismissMenuBarPopover {
                Log.display.info("applyRefresh UI-only invalidation: setChanged=\(transition.setChanged) mainSwapped=\(transition.mainSwapped) ids=\(nowIDs.map { String($0) }.joined(separator: ","))")
            }
        }
        if !(transition.setChanged && transientAfterOwnWrite) { lastDisplayIDs = nowIDs }
        return transition
    }

    /// One line per refresh worth reading in a bug report: the display's label
    /// (type plus EDID codes, see `DisplayLabel`), size and rate, never its name.
    /// No serial numbers; `DisplayInfo` does not carry any.
    nonisolated static func describe(_ displays: [DisplayInfo]) -> String {
        displays.map { d in
            let mode = d.currentMode.map { "\($0.width)x\($0.height)@\($0.refreshHz ?? 0)Hz" } ?? "no mode"
            return "\(DisplayLabel.label(for: d.id)) \(mode)\(d.isMain ? " main" : "")"
        }.joined(separator: "; ")
    }

    /// MenuBarExtra(.window) caches its NSPanel frame from when it was first shown.
    /// After a display reconfiguration the cached origin no longer aligns with the
    /// status item, so the popover appears offset by ~50–200pt — or, worse, on
    /// the wrong monitor entirely when the user has multiple displays.
    ///
    /// Force-close every status-bar / popover window (visible or hidden) AND
    /// reset its cached frame origin so the next click rebuilds the panel
    /// with fresh coordinates derived from the updated screen geometry.
    /// Test seam. Applying a mode is the one thing a unit test must not really
    /// do — it would change the machine's display — but failure handling on the
    /// revert path is exactly what needs covering, so the call is injectable.
    var applyMode: (CGDisplayMode, CGDirectDisplayID, CGConfigureOption) throws -> Void = {
        try ResolutionSwitcher.apply($0, to: $1, scope: $2)
    }

    /// Injected for the same reason as `applyMode`: reverting a main-display
    /// change must be assertable without rearranging the machine.
    var applyOrigins: ([CGDirectDisplayID: CGPoint], CGConfigureOption) throws -> Void =
        { try ResolutionSwitcher.applyOrigins($0, scope: $1) }

    var liveArrangement: () -> (main: CGDirectDisplayID, bounds: [CGDirectDisplayID: CGRect]) = {
        ResolutionSwitcher.currentArrangement()
    }

    /// Test seam, same rationale as `ProfileStore.isInMirrorSet`: arrangement
    /// combined with mirroring is unmeasured territory, so `makeMain` refuses
    /// to touch it rather than find out on a user's machine.
    var isInMirrorSet: (CGDirectDisplayID) -> Bool = { CGDisplayIsInMirrorSet($0) != 0 }

    /// Test seam. The real implementation hunts down an AppKit window, which a
    /// unit test has no business doing; overriding it lets a test observe
    /// *whether* a refresh decided to dismiss.
    var dismissStalePopoverOverride: (() -> Void)?

    /// Test seam, same rationale as `dismissStalePopoverOverride`: lets a test
    /// say whether the popover is open.
    var popoverIsOpenOverride: (() -> Bool)?

    // MenuBarExtra panels are not standard NSWindows — they're internal
    // _NSPopoverWindow / NSStatusBarWindow subclasses. Match by class
    // name fragment so we don't depend on private types.
    private static func isMenuBarWindow(_ className: String) -> Bool {
        className.contains("MenuBarExtra")
            || className.contains("StatusBar")
            || className.contains("Popover")
    }

    private var popoverIsOpen: Bool {
        if let popoverIsOpenOverride { return popoverIsOpenOverride() }
        return NSApp.windows.contains { window in
            let className = String(describing: type(of: window))
            // The status item's own window is visible whenever the menu bar
            // icon is, so it says nothing about the popover.
            return window.isVisible
                && className != "NSStatusBarWindow"
                && Self.isMenuBarWindow(className)
        }
    }

    private func dismissStaleMenuBarPopover() {
        if let dismissStalePopoverOverride {
            dismissStalePopoverOverride()
            return
        }
        for window in NSApp.windows {
            guard Self.isMenuBarWindow(String(describing: type(of: window))) else { continue }
            if window.isVisible {
                window.orderOut(nil)
            }
            // Reset origin to (0, 0). SwiftUI recomputes the proper anchor
            // location on the next `orderFront(...)` from the live status-item
            // position — but only if the cached origin doesn't match the old
            // primary-display geometry. Forcing it to zero guarantees the
            // recomputation runs.
            window.setFrameOrigin(.zero)
        }
    }

    /// The gap the system leaves between the menu bar icon and the popover it
    /// opens, measured on macOS 15 and 27.
    nonisolated static let popoverGap: CGFloat = 2

    /// Where the system itself puts the popover: left edges aligned with the
    /// menu bar icon, or right edges where that would not fit the screen.
    nonisolated static func popoverOrigin(popover: CGSize, statusItem: CGRect, screen: CGRect) -> CGPoint {
        let fits = statusItem.minX + popover.width <= screen.maxX
        return CGPoint(
            x: fits ? statusItem.minX : statusItem.maxX - popover.width,
            y: statusItem.minY - popoverGap - popover.height
        )
    }

    /// The menu bar icon a popover belongs to. macOS 15 keeps one per display,
    /// so it is the one on the popover's screen, else the first. A popover the
    /// system has thrown to the corner counts as on the screen it landed on.
    nonisolated static func statusItem(
        for popoverScreen: CGRect?, among items: [(frame: CGRect, screen: CGRect)]
    ) -> (frame: CGRect, screen: CGRect)? {
        items.first { $0.screen == popoverScreen } ?? items.first
    }

    /// macOS 15 leaves an open popover in the bottom left corner (or where the
    /// old screen size had it) after any display change, made here or outside.
    /// Puts it back under its icon. Later systems are left to place it
    /// themselves.
    private func reanchorOpenPopover() {
        if let reanchorPopoverOverride {
            reanchorPopoverOverride()
            return
        }
        if #available(macOS 26, *) { return }
        // The status item can have further windows that are on no screen.
        let items = NSApp.windows.compactMap { window -> (frame: CGRect, screen: CGRect)? in
            guard window.isVisible, String(describing: type(of: window)) == "NSStatusBarWindow",
                  let screen = window.screen else { return nil }
            return (window.frame, screen.frame)
        }
        for window in NSApp.windows
            where window.isVisible && String(describing: type(of: window)).contains("MenuBarExtra") {
            guard let item = Self.statusItem(for: window.screen?.frame, among: items) else { return }
            window.setFrameOrigin(Self.popoverOrigin(
                popover: window.frame.size, statusItem: item.frame, screen: item.screen
            ))
        }
    }

    /// Test seam, same rationale as `dismissStalePopoverOverride`.
    var reanchorPopoverOverride: (() -> Void)?

    /// True while `apply` refreshes right after its own successful write.
    private var refreshingAfterOwnWrite = false

    func apply(_ mode: CGDisplayMode, to display: CGDirectDisplayID, confirmFirst: Bool = false) {
        var info = displays.first(where: { $0.id == display })
        // A click on the mode already in use changes nothing, so it arms no
        // countdown and leaves every older safety net as it was: a countdown
        // over nothing would time out into an older action's Revert, and
        // Keep would throw that Revert away.
        guard info?.currentMode?.ioDisplayModeID != mode.ioDisplayModeID else {
            Log.apply.info("apply: \(DisplayLabel.label(for: display)) already at \(mode.width)x\(mode.height), nothing to do", detail: info?.name)
            return
        }
        // The mode to go back to must be known before anything is switched.
        // Without it the change would be applied but never recorded, leaving
        // the previous action's Revert and countdown in charge of a display
        // they know nothing about, and "undo" would land on an older mode.
        // A snapshot can lose the current mode, so read it once more; if it
        // is still unknown, refuse and leave the history exactly as it was.
        // Only this display's entry is read, never committed as a refresh: a
        // transient empty or partial list would otherwise drop the older
        // Revert and countdown through `applySnapshot` before the refusal.
        var before = info?.currentMode
        if before == nil {
            // The whole record may be missing from the snapshot, not just its
            // mode, so the found display is taken whole: the history below is
            // written only for a display that is present.
            info = liveSnapshot().first(where: { $0.id == display })
            before = info?.currentMode
        }
        guard let before, info != nil else {
            Log.apply.error("apply: \(DisplayLabel.label(for: display)) refused, current mode unknown", detail: info?.name)
            lastError = .previousModeUnknown
            return
        }
        guard before.ioDisplayModeID != mode.ioDisplayModeID else { return }
        // Sizes tried while a countdown runs are one trial: Keep keeps all of
        // them, and the timeout or Revert takes each display back to the mode
        // it had before the trial, never to a size nobody kept.
        let joinsTrial = confirmFirst && !pendingConfirmations.isEmpty
        do {
            // `.forSession` while awaiting confirmation: if the screen turns out
            // to be unreadable *and* the app is somehow unable to revert, a
            // reboot still recovers. Made permanent by `confirmDisplayChange()`.
            try applyMode(mode, display, confirmFirst ? .forSession : .permanently)
            Log.apply.info("apply: \(DisplayLabel.label(for: display)) -> \(mode.width)x\(mode.height) @ \(mode.refreshHz ?? 0)Hz hidpi=\(mode.isHiDPI) confirmFirst=\(confirmFirst) joinsTrial=\(joinsTrial)", detail: info?.name)
            // Recorded only once the switch went through: a refused switch
            // changed nothing and must not replace the Revert already armed.
            if let info {
                let current = before
                if joinsTrial {
                    if !revert.entries.contains(where: { $0.displayID == display }) {
                        revert.record(displayID: display, displayName: info.name, before: current)
                    }
                } else {
                    // A new action: Revert undoes this pick alone, never an
                    // older profile's other displays or its main display.
                    endPendingConfirmation()
                    revert.recordBatch([(id: display, name: info.name, before: current)])
                }
            }
            lastError = nil
            // A display found only by the live re-read is a member of the set
            // now, so a later refresh that no longer lists it is a real
            // disconnect and ends its trial.
            lastDisplayIDs.insert(display)
            refreshingAfterOwnWrite = true
            refresh()
            refreshingAfterOwnWrite = false
            onModeSwitch?()
            if confirmFirst {
                armConfirmation(mode: mode, display: display)
            }
        } catch {
            Log.apply.error("apply: display \(display) -> \(mode.width)x\(mode.height) failed: \(error)")
            lastError = error.asUserFacingProblem
        }
    }

    /// Makes `id` the main display right now — the one-off sibling of the
    /// profile path (`ProfileStore.applyMainDisplay`), same rules: a
    /// full-coverage translation of the live arrangement, all-or-nothing,
    /// read back after commit (spike F5), and Revert armed with the
    /// previous main. No-ops when `id` is already main or not active;
    /// refuses to touch a mirrored arrangement (unmeasured territory).
    func makeMain(_ id: CGDirectDisplayID) {
        let live = liveArrangement()
        guard live.main != id, live.bounds[id] != nil else { return }
        guard !live.bounds.keys.contains(where: isInMirrorSet) else {
            Log.apply.info("makeMain: refused, the arrangement is mirrored")
            lastError = .mirroredArrangement
            return
        }
        guard let plan = MainDisplayPlanner.plan(bounds: live.bounds, target: id) else { return }
        do {
            try applyOrigins(plan, .permanently)
        } catch {
            Log.apply.error("makeMain: transaction failed: \(error)")
            lastError = error.asUserFacingProblem
            return
        }
        Log.apply.info("makeMain: display \(live.main) -> \(id)")
        // A newer action: the countdown of an earlier pick must not time out
        // into this one, and Revert undoes this one alone.
        endPendingConfirmation()
        revert.recordBatch([], beforeMain: live.main)
        let after = liveArrangement()
        if after.main != id || !MainDisplayPlanner.verified(plan: plan, actualBounds: after.bounds) {
            lastError = .mainDisplayAdjusted
        } else {
            lastError = nil
        }
        refresh()
        // The synchronous refresh takes the swap before any reconfiguration
        // refresh can see it, so nothing re-anchored the popover's window
        // after a Make main display.
        reanchorAfterOwnMainChange()
    }

    // MARK: - Confirmation countdown

    /// Seconds left before an unconfirmed change is undone, or nil when nothing
    /// is pending. Drives the Keep/Revert row.
    private(set) var confirmationSecondsRemaining: Int?

    private var countdown = RevertCountdown()

    /// The pending confirmation window, or nil. The bar that drains under the
    /// Keep row reads its share every frame; the seconds above stay the
    /// authority on when it reverts.
    var confirmationWindow: RevertCountdown.Window? {
        countdown.window
    }
    /// The hand-picked modes waiting for Keep, one per display, in the order
    /// they were picked. Their modes before the trial are the Revert entries.
    private var pendingConfirmations: [(mode: CGDisplayMode, display: CGDirectDisplayID)] = []
    private var countdownTask: Task<Void, Never>?

    /// How long the user gets. Long enough to notice an unreadable screen and
    /// react, short enough that walking away recovers quickly.
    static let confirmationWindowSeconds = 12

    private func armConfirmation(mode: CGDisplayMode, display: CGDirectDisplayID) {
        pendingConfirmations.removeAll { $0.display == display }
        pendingConfirmations.append((mode, display))
        countdown.arm(at: Date(), seconds: Self.confirmationWindowSeconds)
        confirmationSecondsRemaining = Self.confirmationWindowSeconds

        countdownTask?.cancel()
        countdownTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled else { return }
                self.updateConfirmation(at: Date())
            }
        }
    }

    /// What a wake does with the list once it has settled: commit it, drop
    /// whatever history it made stale, and ask auto-apply to look again.
    /// `preWake` is the mode signatures taken when the wake began.
    @discardableResult
    func commitSettledWake(_ settled: [DisplayInfo], preWake: [CurrentModeSignature]) -> RefreshTransition {
        let postWake = Self.currentModeSignatures(settled)
        let transition = applySnapshot(settled, triggeredByCallback: true)
        let modesChanged = Self.currentModesChanged(previous: preWake, now: postWake)
        let wakeEffect = Self.wakeRefreshEffect(transition: transition, modesChanged: modesChanged)
        dropStaleHistoryAfterWake(wakeEffect, postWake: postWake)
        if wakeEffect.shouldBumpAutoApplyToken {
            bumpAutoApplyToken()
            Log.display.info("wakeRefresh auto-apply bump: token=\(autoApplyToken) displaysNow=\(displays.count)")
        } else if !transition.setChanged {
            Log.display.info("wakeRefresh no-op: display set and current modes unchanged")
        }
        return transition
    }

    /// A wake that changed modes without changing the display set makes the
    /// recorded "before" modes stale; outside a trial that clears the history.
    ///
    /// During a trial each connected trial display is compared with the mode
    /// the trial set on it, not with a snapshot taken before the wake started:
    /// a trial begun during the settle window is still valid, and one whose
    /// display changed mode while another was unplugged is still caught. A
    /// display whose mode cannot be read is no proof of a change. A display
    /// that left the trial takes its Revert entry with it, so Keep never
    /// re-applies a size over a mode the user has not seen, while a display
    /// wake left alone keeps its way back.
    func dropStaleHistoryAfterWake(
        _ effect: WakeRefreshEffect,
        postWake: [CurrentModeSignature]
    ) {
        guard !pendingConfirmations.isEmpty else {
            if effect.shouldClearRevertHistory { revert.clear() }
            return
        }
        // Looked up per display: the signature list comes from a pre-sized
        // buffer and may repeat an ID, which a dictionary would trap on.
        let changed = Set(pendingConfirmations.compactMap { pending -> CGDirectDisplayID? in
            guard let modeID = postWake.first(where: { $0.displayID == pending.display })?.modeID
            else { return nil }
            return modeID == pending.mode.ioDisplayModeID ? nil : pending.display
        })
        pendingConfirmations.removeAll { changed.contains($0.display) }
        revert.forget(displays: changed)
        if pendingConfirmations.isEmpty {
            endPendingConfirmation()
            revert.clear()
        }
    }

    func updateConfirmation(at now: Date) {
        switch countdown.state(at: now) {
        case .waiting(let seconds):
            confirmationSecondsRemaining = seconds
        case .expired:
            Log.apply.info("confirm: window expired, reverting")
            performRevert()
        case .inactive:
            return
        }
    }

    func endPendingConfirmation() {
        countdownTask?.cancel()
        countdownTask = nil
        countdown.confirm()
        confirmationSecondsRemaining = nil
        pendingConfirmations = []
    }

    /// The user can see the screen and wants to keep it. Re-applies every mode
    /// of the trial permanently so the choice survives a reboot, the first
    /// display's as much as the last one's.
    func confirmDisplayChange() {
        guard !pendingConfirmations.isEmpty else { return }
        do {
            for pending in pendingConfirmations {
                try applyMode(pending.mode, pending.display, .permanently)
            }
        } catch {
            // The mode is still session-scoped and the screen may be
            // unreadable. Tearing down the countdown here would remove the
            // only automatic way back, so leave the safety net armed and
            // say what went wrong.
            lastError = error.asUserFacingProblem
            return
        }
        Log.apply.info("confirm: change kept")
        endPendingConfirmation()
        // Keeping the change means there is nothing left to undo by accident.
        revert.clear()
    }

    /// Arms the confirmation window directly. Test-only: the production path
    /// goes through `apply(_:to:confirmFirst:)`, which really changes a display.
    func armConfirmationForTesting(mode: CGDisplayMode, display: CGDirectDisplayID) {
        armConfirmation(mode: mode, display: display)
    }

    /// Re-apply each display's `before` mode, then — if the recorded batch
    /// also moved the menu bar — translate the live arrangement back so the
    /// previous main hosts it again. Returns the count of restorations so the
    /// caller can surface a toast.
    @discardableResult
    func performRevert() -> Int {
        endPendingConfirmation()
        let snapshot = revert.consume()
        var failed: [(id: CGDirectDisplayID, name: String, before: CGDisplayMode)] = []
        var restoredModes = 0

        for entry in snapshot.entries {
            do {
                try applyMode(entry.before, entry.displayID, .permanently)
                restoredModes += 1
            } catch {
                // Keep the entry: this display is still in the mode the user
                // wanted undone, so the way back must survive the attempt.
                failed.append((entry.displayID, entry.displayName, entry.before))
                lastError = error.asUserFacingProblem
            }
        }

        // Origins go after modes for the same reason profile apply orders
        // them this way: only the post-mode live arrangement is guaranteed to
        // be a consistent layout to translate (F2), never a stale one (F1).
        var restored = restoredModes
        var failedMain: CGDirectDisplayID?
        var mainRestored = false
        if let beforeMain = snapshot.beforeMain {
            let live = liveArrangement()
            if live.main != beforeMain {
                if let plan = MainDisplayPlanner.plan(bounds: live.bounds, target: beforeMain) {
                    do {
                        try applyOrigins(plan, .permanently)
                        // F5 symmetry: a non-throwing commit is not evidence —
                        // read the arrangement back and confirm the old main
                        // actually landed before counting it as restored.
                        let after = liveArrangement()
                        if after.main == beforeMain {
                            restored += 1
                            mainRestored = true
                        } else {
                            failedMain = beforeMain
                            lastError = .previousMainNotRestored
                        }
                    } catch {
                        failedMain = beforeMain
                        lastError = error.asUserFacingProblem
                    }
                }
                // No plan means the old main is no longer active — there is
                // nothing to restore onto, and keeping it armed would promise
                // a revert that can never run.
            }
        }

        if !failed.isEmpty || failedMain != nil {
            revert.recordBatch(failed, beforeMain: failedMain)
        }
        if restored > 0 {
            refresh()
        }
        if mainRestored {
            // The synchronous refresh takes the swap before any reconfiguration
            // refresh can see it, so nothing re-anchored the popover's window
            // after a Revert of the main display.
            reanchorAfterOwnMainChange()
        }
        if restoredModes > 0 {
            onModeSwitch?()
        }
        Log.apply.info("revert: restored \(restored) of \(snapshot.entries.count + (snapshot.beforeMain == nil ? 0 : 1)), \(failed.count + (failedMain == nil ? 0 : 1)) failed")
        // Only what actually came back, so a caller cannot report a success
        // that did not happen.
        return restored
    }

    private func registerReconfigurationCallback() {
        guard !registered else { return }
        registered = true
        let unmanaged = Unmanaged.passUnretained(self)
        CGDisplayRegisterReconfigurationCallback(displayReconfigCallback, unmanaged.toOpaque())
    }
}

private func displayReconfigCallback(
    _: CGDirectDisplayID,
    _ flags: CGDisplayChangeSummaryFlags,
    _ userInfo: UnsafeMutableRawPointer?
) {
    guard let userInfo else { return }
    let store = Unmanaged<DisplayStore>.fromOpaque(userInfo).takeUnretainedValue()
    // The "after" notification is the safe one to act on — "begin" fires before the change lands.
    guard !flags.contains(.beginConfigurationFlag) else { return }
    Log.display.debug("reconfiguration callback, flags=\(flags.rawValue)")
    Task { @MainActor in store.scheduleRefresh() }
}
