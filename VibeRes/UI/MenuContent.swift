import SwiftUI

struct MenuContent: View {
    @Environment(DisplayStore.self) private var store
    @Environment(Preferences.self) private var preferences
    /// The displays opened from the list, at most one.
    @State private var path: [DisplayInfo.ID] = []
    @State private var menuTracking = false
    /// Counts closes, for the views that drop what belonged to the last open.
    @State private var popoverSession = 0

    var body: some View {
        Group {
            // First-launch onboarding takes over the popover entirely until
            // the user finishes or skips. Drawing it as a peer of the
            // navigation stack (instead of a SwiftUI sheet) keeps it inside
            // the menu-bar window — sheets pop out into a separate panel
            // that breaks the "dropdown" mental model.
            if !preferences.onboardingShown {
                OnboardingView()
            } else {
                pages.environment(\.popoverSession, popoverSession)
            }
        }
        .frame(width: Design.Layout.popoverWidth)
        .frame(maxHeight: Design.Layout.popoverMaxHeight)
        // Lock vertical size to intrinsic content. Without this, NavigationStack
        // remembers the largest height any pushed view ever requested and the
        // popover keeps that height even after popping back to the smaller root.
        .fixedSize(horizontal: false, vertical: true)
        .background(.ultraThinMaterial)
        // Reset to root whenever the popover closes. Matches Apple's own menubar
        // patterns (Control Center, Bluetooth, Wi-Fi): each open is a fresh task,
        // not a continuation of an abandoned one. Avoids the "where am I?" moment
        // when reopening hours later mid-detail.
        //
        // Caveat: opening any NSMenu (e.g. a SwiftUI `.contextMenu` from a profile
        // pill) makes the popover briefly resign key — without filtering, that
        // would reset path AND dismiss the popover. We skip resign events that
        // fire while a menu is being tracked.
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            menuTracking = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            // Defer slightly — resign-key may fire just after end-tracking.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                menuTracking = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            guard !menuTracking else { return }
            guard let window = note.object as? NSWindow else { return }
            let className = String(describing: type(of: window))
            if className.contains("MenuBarExtra") || className.contains("StatusBar") || className.contains("Popover") {
                path = []
                popoverSession += 1
                store.popoverDidClose()
            }
        }
    }

    /// macOS 15 makes the window of a `NavigationStack` 38 points taller than
    /// the pushed view when no pointer event follows the push (VoiceOver, the
    /// keyboard), and hiding the window toolbar does not take them back. So
    /// there the two pages are stacked without one.
    @ViewBuilder
    private var pages: some View {
        if #available(macOS 26.0, *) {
            NavigationStack(path: $path) {
                RootView(path: $path)
                    .navigationDestination(for: DisplayInfo.ID.self) { displayID in
                        DisplayDetailView(displayID: displayID)
                    }
            }
        } else {
            let displayID = path.last
            VStack(spacing: 0) {
                // Stays in the tree under a display, as under a stack: its view
                // state (a half-typed profile form, the note under the pills)
                // has to be there after Back. Disabled, so its keyboard
                // shortcuts stay quiet meanwhile.
                RootView(path: $path)
                    .frame(height: displayID == nil ? nil : 0, alignment: .top)
                    .opacity(displayID == nil ? 1 : 0)
                    .disabled(displayID != nil)
                    .allowsHitTesting(displayID == nil)
                    .accessibilityHidden(displayID != nil)
                if let displayID {
                    DisplayDetailView(displayID: displayID, onBack: { path = [] })
                }
            }
        }
    }
}

// MARK: - Root: list of displays

struct RootView: View {
    @Environment(DisplayStore.self) private var store
    @Environment(ProfileStore.self) private var profiles
    @Environment(UpdateStatus.self) private var updateStatus
    @Environment(\.updater) private var updater
    @Environment(HotkeyCenter.self) private var hotkeys: HotkeyCenter?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var path: [DisplayInfo.ID]
    /// The MAIN badge is one element that moves between cards.
    @Namespace private var mainBadge
    /// Opens the inline save form on appear. Only the screenshot harness sets
    /// it; the popover always starts on the pills.
    private let opensSaveForm: Bool

    init(path: Binding<[DisplayInfo.ID]>, opensSaveForm: Bool = false) {
        _path = path
        self.opensSaveForm = opensSaveForm
    }

    var body: some View {
        VStack(spacing: 0) {
            // Display problems first — they are about what is on screen right
            // now. A profile that could not be read or written is also worth
            // saying: `ProfileStore` recorded it and nothing ever showed it.
            if let problem = store.lastError {
                ProblemRow(problem: problem) { store.dismissLastError() }
                    .transition(.row(reduceMotion: reduceMotion))
            }
            if let problem = profiles.lastError {
                ProblemRow(problem: problem) { profiles.dismissLastError() }
                    .transition(.row(reduceMotion: reduceMotion))
            }

            // A saved shortcut that could not be registered is otherwise
            // reported only in Settings and the profile's Edit form. Quiet,
            // dismissable, and gone once nothing is wrong (VISION.md:
            // "reported, never hidden").
            if hotkeys?.showsShortcutNote == true {
                NoteRow(
                    tone: .fallback,
                    text: Text(LocalizedStringResource(
                        "note.shortcutsNotWorking",
                        defaultValue: "A saved shortcut is not working. See Settings, Shortcuts.",
                        comment: "Popover note when a saved global shortcut could not be registered at launch; Settings, Shortcuts is the tab that says which and why"
                    )),
                    dismiss: { hotkeys?.dismissShortcutNote() }
                )
                .padding(.top, Design.Spacing.xs)
                .transition(.row(reduceMotion: reduceMotion))
            }

            if updateStatus.isUpdateReady {
                UpdateReadyBanner { updater?.installUpdate() }
                    .transition(.row(reduceMotion: reduceMotion))
            }

            // Tight against the popover top — MenuBarExtra(.window) wraps us
            // in an NSPanel that already has ~8pt internal inset. Adding any
            // .padding(.top) on top of that yields the visible whitespace
            // gap users have called out.
            VStack(spacing: 0) {
                ProfilesSection(opensSaveForm: opensSaveForm)

                Divider()
                    .padding(.horizontal, Design.Spacing.m)
                    .padding(.vertical, Design.Spacing.xs)

                VStack(spacing: Design.Spacing.xs) {
                    if store.displays.isEmpty {
                        Text("No displays detected.")
                            .foregroundStyle(.secondary)
                            .padding(Design.Spacing.l)
                            // Safety net for the launch-race / wake-race case
                            // where the initial snapshot was empty AND the
                            // retry loop in DisplayStore also missed. Opening
                            // the menu is the user's "try again" signal — run
                            // one extra refresh on appear so they don't have
                            // to find the Refresh button.
                            .onAppear { store.refresh() }
                    } else {
                        ForEach(store.displays.inCardOrder()) { display in
                            DisplayCard(display: display, mainBadge: mainBadge) {
                                path.append(display.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, Design.Spacing.m)
            }

            if let seconds = store.confirmationSecondsRemaining,
               let window = store.confirmationWindow {
                ConfirmationRow(seconds: seconds, window: window, keep: store.confirmDisplayChange)
                // Rises a touch from the footer it belongs to once the rows
                // have made room, and fades before the footer closes up over
                // it.
                .transition(reduceMotion ? .row(reduceMotion: true) : .asymmetric(
                    insertion: .offset(y: Design.Motion.noteDrop).combined(with: .opacity)
                        .animation(Design.Motion.rowIn),
                    removal: .opacity.animation(Design.Motion.rowOut)
                ))
            }

            FooterBar()
        }
        // The rows around these make room before they fade in, and close up
        // only after they have faded out. On values seen here rather than
        // where they change, so it reaches every row of the popover.
        .animation(Design.Motion.rows(arriving: store.lastError != nil, reduceMotion: reduceMotion),
                   value: store.lastError)
        .animation(Design.Motion.rows(arriving: profiles.lastError != nil, reduceMotion: reduceMotion),
                   value: profiles.lastError)
        .animation(Design.Motion.rows(arriving: hotkeys?.showsShortcutNote == true, reduceMotion: reduceMotion),
                   value: hotkeys?.showsShortcutNote == true)
        .animation(Design.Motion.rows(arriving: updateStatus.isUpdateReady, reduceMotion: reduceMotion),
                   value: updateStatus.isUpdateReady)
        .animation(Design.Motion.rows(arriving: store.confirmationSecondsRemaining != nil, reduceMotion: reduceMotion),
                   value: store.confirmationSecondsRemaining == nil)
        .animation(Design.Motion.rows(arriving: store.revert.canRevert, reduceMotion: reduceMotion),
                   value: store.revert.canRevert)
        // The MAIN badge travels to the display that became main; under
        // Reduce Motion it fades out on one card and in on the other.
        .animation(reduceMotion ? Design.Motion.quick : Design.Motion.badge,
                   value: store.displays.first(where: \.isMain)?.id)
    }
}

/// "Keep this resolution? Reverting in 12s" over the footer while a change
/// waits to be confirmed. The countdown is the safety net; this row is for
/// people who can see the screen and do not want to wait it out.
struct ConfirmationRow: View {
    let seconds: Int
    /// The pending window. A value rather than a read of the store: once
    /// Keep, a revert or the deadline ends the countdown, the row fading out
    /// keeps this one, so its bar goes on showing the time that was left.
    let window: RevertCountdown.Window
    let keep: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: Design.Spacing.s) {
            Image(systemName: "clock.arrow.circlepath")
                .font(Design.Typography.note)
                .foregroundStyle(Design.Palette.warningTint)
            // The seconds count down rather than flick, so the row reads as a
            // clock that is running.
            Text("Keep this resolution? Reverting in \(seconds)s")
                .font(Design.Typography.note.monospacedDigit())
                .contentTransition(reduceMotion ? .opacity : .numericText(countsDown: true))
                .animation(reduceMotion ? Design.Motion.quick : Design.Motion.number, value: seconds)
            Spacer(minLength: Design.Spacing.s)
            Button("Keep", action: keep)
                .font(Design.Typography.note)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
        .padding(.horizontal, Design.Spacing.l)
        .padding(.vertical, Design.Spacing.xs)
        .background(Design.Palette.warningFill)
        .overlay(alignment: .bottom) { drainingBar }
    }

    /// Progress at a glance: the screen this sits on may be barely legible,
    /// and the seconds need reading. It slides, linear over the window;
    /// under Reduce Motion it steps once a second with the digits. Hidden
    /// from VoiceOver, which reads the seconds.
    @ViewBuilder private var drainingBar: some View {
        if reduceMotion {
            bar(Double(seconds) / window.length)
        } else {
            // Redrawn every frame only while the row exists, the 12 s of a
            // pending change.
            TimelineView(.animation) { context in
                bar(window.fractionRemaining(at: context.date))
            }
        }
    }

    private func bar(_ fraction: Double) -> some View {
        GeometryReader { proxy in
            Rectangle()
                .fill(Design.Palette.warningTint)
                .frame(width: proxy.size.width * min(max(fraction, 0), 1))
        }
        .frame(height: Design.Layout.countdownBarHeight)
        .accessibilityHidden(true)
    }
}

/// The error row in the popover, with the acknowledgement it used to lack.
///
/// The copy is resolved through `UserFacingProblem.localizedDescription`, so a
/// Slovak or German interface no longer carries an English sentence about a
/// CoreGraphics failure. Drawn as a `NoteRow`, like the outcome under the
/// pills: it used to be red text, which read badly on the popover's material.
private struct ProblemRow: View {
    let problem: UserFacingProblem
    let dismiss: () -> Void

    var body: some View {
        NoteRow(tone: .problem, text: Text(verbatim: problem.localizedDescription), dismiss: dismiss)
            .padding(.top, Design.Spacing.xs)
    }
}

/// One display on the root list.
///
/// Motion: the card gives under the pointer and its chevron leans the way the
/// click goes; when its mode changes, from a profile or anywhere else, the
/// size rolls to the new numbers and the card glows once, so after a profile
/// touches several displays the eye finds the ones that changed. The MAIN
/// badge is matched across cards, so it travels when the main display moves.
private struct DisplayCard: View {
    let display: DisplayInfo
    let mainBadge: Namespace.ID
    let action: () -> Void
    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: Design.Spacing.m) {
                // The kind of display, not whether it is main: the laptop used
                // to move to whichever display had the menu bar.
                Image(systemName: CGDisplayIsBuiltin(display.id) != 0 ? "laptopcomputer" : "display")
                    .font(.system(size: 18))
                    .foregroundStyle(.secondary)
                    .frame(width: 26)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: Design.Spacing.s) {
                        // Shrinks a little before it truncates: next to its
                        // MAIN badge, "Vstavaný Retina displej" (Slovak) and
                        // "Integriertes Retina-Display" (German) were cut. A
                        // second line was tried and left the badge floating
                        // after the first word.
                        Text(display.name)
                            .font(Design.Typography.cardTitle)
                            .lineLimit(1)
                            .minimumScaleFactor(Design.Layout.cardTitleMinimumScale)
                        if display.isMain {
                            Text("MAIN")
                                .font(Design.Typography.badge)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.secondary.opacity(0.22), in: Capsule())
                                .foregroundStyle(.secondary)
                                .matchedGeometryEffect(id: reduceMotion ? AnyHashable(display.id) : "main",
                                                       in: mainBadge)
                        }
                    }
                    if let cur = display.currentMode {
                        Text(currentModeSubtitle(cur, isVRRTwin: display.isVRRTwin(cur)))
                            .font(Design.Typography.cardSubtitle)
                            .foregroundStyle(Design.Palette.rollingSecondary)
                            .lineLimit(1)
                            .rollingNumbers(on: cur.ioDisplayModeID, reduceMotion: reduceMotion)
                    }
                }

                Spacer(minLength: Design.Spacing.s)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .offset(x: isHovering && !reduceMotion ? Design.Motion.chevronLean : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Design.Spacing.l)
            .padding(.vertical, Design.Spacing.m)
            .background(
                RoundedRectangle(cornerRadius: Design.Radius.card)
                    .fill(isHovering ? Design.Palette.cardFillHover : Design.Palette.cardFill)
            )
            .changedGlow(on: display.currentMode?.ioDisplayModeID, cornerRadius: Design.Radius.card)
            .contentShape(RoundedRectangle(cornerRadius: Design.Radius.card))
            .animation(Design.Motion.press, value: isHovering)
        }
        .buttonStyle(PressableButtonStyle(scale: Design.Motion.cardPressScale))
        .onHover { isHovering = $0 }
    }

    /// "2 560 × 1 440 · 160 Hz VRR · HiDPI". VRR is named only where the
    /// display also offers a fixed 160 Hz, the one case it is ambiguous.
    private func currentModeSubtitle(_ m: CGDisplayMode, isVRRTwin: Bool) -> String {
        ModeFormat.mode(width: m.width, height: m.height, hz: m.refreshHz,
                        vrr: isVRRTwin, hiDPI: m.isHiDPI)
    }
}

// MARK: - Detail: one display's modes


struct DisplayDetailView: View {
    let displayID: CGDirectDisplayID
    /// Set where no `NavigationStack` holds this view, so `dismiss` has
    /// nothing to pop.
    private let onBack: (() -> Void)?
    @Environment(DisplayStore.self) private var store
    @Environment(Preferences.self) private var preferences
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The tab the user picked, or nil until they pick one. Until then the
    /// detail follows the display's current mode, so an external running a
    /// native mode opens on Native with its current mode in the list.
    @State private var chosenFilter: ModeFilter?
    /// Single desktop snapshot, fetched once per detail-view appearance
    /// when the user has Live Preview enabled. Reused by every hover row.
    @State private var desktopSnapshot: NSImage?
    /// Which row the cursor is currently over. Drives the side popover
    /// preview anchored vertically to that row.
    @State private var hoveredGroupID: String?
    /// Collapsed by default: the tail of the size list is rarely what someone
    /// came for. Resets per detail-view appearance, like the hover state.
    @State private var showSmallerSizes = false
    private static let listMaxHeight: CGFloat = 480
    /// Y-coordinate of the hovered row inside this detail view's coordinate
    /// space, used by the side popover anchor.
    /// Per-row Y midpoints, keyed by ResolutionGroup.id. Updated each
    /// render via PreferenceKey so onHoverChange can read the right Y

    enum ModeFilter: Hashable {
        case hiDPIIfAvailable
        case allNative

        /// The tab that shows a display's current mode. Scaled when the mode
        /// is unknown, which was the only default before.
        init(currentIsHiDPI: Bool?) {
            self = currentIsHiDPI == false ? .allNative : .hiDPIIfAvailable
        }
    }

    private func filter(for display: DisplayInfo) -> ModeFilter {
        chosenFilter ?? ModeFilter(currentIsHiDPI: display.currentMode?.isHiDPI)
    }

    /// `hoveredGroupID` starts the view with that row under the cursor, so the
    /// screenshot harness can show the preview. The popover passes nothing.
    init(displayID: CGDirectDisplayID, hoveredGroupID: String? = nil, onBack: (() -> Void)? = nil) {
        self.displayID = displayID
        self.onBack = onBack
        _hoveredGroupID = State(initialValue: hoveredGroupID)
    }

    private var display: DisplayInfo? {
        store.displays.first(where: { $0.id == displayID })
    }

    var body: some View {
        VStack(spacing: 0) {
            navHeader

            // A failed apply used to be completely silent here: the error row
            // lived only on the root view, and applying a mode does not pop
            // the navigation stack — so the user clicked a resolution, nothing
            // changed, and nothing said why.
            if let problem = store.lastError {
                ProblemRow(problem: problem) { store.dismissLastError() }
            }

            if let display {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        currentModeCard(for: display)
                        controlsRow(for: display)
                        livePreviewHint
                        sizeList(for: display)
                    }
                    .padding(.vertical, 8)
                }
                // As tall as the rows, up to the cap, in the very first
                // layout: the popover window takes that height, and macOS 15
                // keeps it when the display is opened through accessibility.
                // So no measured state with a guess before the measurement.
                .frame(maxHeight: Self.listMaxHeight)
                .fixedSize(horizontal: false, vertical: true)
                // Floating preview pinned to the top-right of the list.
                // After several attempts at "popover next to the hovered
                // row" (each tripped on SwiftUI popover dismiss/recreate
                // behaviour or coordinate-space lag), this fixed overlay
                // wins on stability: no flicker, no lag, no first-click-
                // eaten bug. The trade-off — preview is in the corner
                // rather than next to the row — is small in a popover this
                // narrow, and it's at least always in the same place so
                // users find it predictably.
                .overlay(alignment: .topTrailing) {
                    if let resolved = previewTarget(for: display) {
                        PreviewBox(
                            currentWidth: resolved.cur.width,
                            currentHeight: resolved.cur.height,
                            proposedWidth: resolved.group.pointWidth,
                            proposedHeight: resolved.group.pointHeight,
                            maxSize: 90,
                            desktopImage: preferences.livePreviewEnabled ? desktopSnapshot : nil
                        )
                        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                        .padding(.top, 12)
                        .padding(.trailing, 12)
                        .allowsHitTesting(false)
                        // Grows a touch out of its corner as it appears, and
                        // fades faster as it goes. Reduce Motion: fades only.
                        .transition(.asymmetric(
                            insertion: (reduceMotion
                                ? AnyTransition.opacity
                                : .opacity.combined(with: .scale(scale: Design.Motion.previewScaleIn, anchor: .topTrailing)))
                                .animation(Design.Motion.quick),
                            removal: .opacity.animation(Design.Motion.rowOut)
                        ))
                    }
                }
            } else {
                Text("Display unavailable.")
                    .foregroundStyle(.secondary)
                    .padding()
            }
        }
        .navigationBarBackButtonHidden(true)
    }

    // MARK: Header

    private func goBack() {
        if let onBack { onBack() } else { dismiss() }
    }

    private var navTitle: some View {
        Text(display?.name ?? "Display")
            .font(Design.Typography.navTitle)
            .lineLimit(1)
    }

    private var navHeader: some View {
        VStack(spacing: 0) {
            // Centred while the title fits between the back button and an
            // invisible copy of it on the other side; otherwise it follows
            // the button, leading-aligned, and truncates. Centring across the
            // full width in a ZStack drew a long title under "Zurück".
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Design.Spacing.s) {
                    BackButton { goBack() }
                    navTitle.frame(maxWidth: .infinity)
                    // A label, not a second button: BackButton carries the
                    // cancel shortcut, which must have one owner.
                    BackButtonLabel(isHovering: false)
                        .hidden()
                        .accessibilityHidden(true)
                }
                HStack(spacing: Design.Spacing.s) {
                    BackButton { goBack() }
                    navTitle.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, Design.Spacing.m)
            .padding(.top, 10)
            .padding(.bottom, 8)

            // Native NSMenu metrics, measured on macOS 26: a separator item is
            // 11pt (5 + 1 + 5) and the menu keeps 5pt at its bottom edge.
            // Without the top inset the line sat flush on the last card.
            Rectangle()
                .fill(Design.Palette.separator)
                .frame(height: 1)
                .padding(.top, Design.Layout.menuInset)
        }
    }

    // MARK: Current mode card

    @ViewBuilder
    private func currentModeCard(for display: DisplayInfo) -> some View {
        if let cur = display.currentMode {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "rectangle.inset.filled")
                    .font(.system(size: 14))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 18)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    // Rolls to the size just picked: the click is answered
                    // here, at the top, while the displays come back.
                    Text(verbatim: ModeFormat.size(width: cur.width, height: cur.height))
                        .font(.system(size: 15, weight: .semibold).monospacedDigit())
                        .rollingNumbers(on: cur.ioDisplayModeID, reduceMotion: reduceMotion)
                    HStack(spacing: 4) {
                        if let hz = cur.refreshHz {
                            Text(verbatim: ModeFormat.rate(hz))
                                .foregroundStyle(Design.Palette.rollingSecondary)
                                .rollingNumbers(on: cur.ioDisplayModeID, reduceMotion: reduceMotion)
                            if display.isVRRTwin(cur) {
                                Text("VRR")
                            }
                        }
                        if cur.isHiDPI {
                            Text("·").foregroundStyle(.tertiary)
                            Text("HiDPI")
                        }
                    }
                    .font(Design.Typography.footer)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                Text("CURRENT")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .tracking(0.6)
                    .foregroundStyle(Design.Palette.accentText)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(
                        Capsule().fill(Color.accentColor.opacity(0.15))
                    )
            }
            .padding(.horizontal, Design.Spacing.l)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.accentColor.opacity(0.08))
                    .padding(.horizontal, Design.Spacing.m)
            )
            .padding(.bottom, 6)
        }
    }

    // MARK: Scaled / Native and Make main display

    /// The detail's two controls on one line under the current mode: the
    /// Scaled / Native switch on the left, Make main display on the right as
    /// a pill in the profile pills' style.
    ///
    /// They used to be stacked, a bordered button with its own height over a
    /// smaller segmented control, two shapes that did not read as one row. A
    /// translation too long for one line puts the pill under the switch rather
    /// than truncate either.
    @ViewBuilder
    private func controlsRow(for display: DisplayInfo) -> some View {
        let showsFilter = hasBothKinds(for: display)
        // Only when there is somewhere else the menu bar could go, and when it
        // isn't already here: the one-off sibling of a profile's main pin.
        let showsMakeMain = !display.isMain && store.displays.count > 1
        if showsFilter || showsMakeMain {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Design.Spacing.m) {
                    if showsFilter {
                        filterPicker(for: display)
                        Spacer(minLength: 0)
                    }
                    if showsMakeMain { makeMainButton(for: display) }
                    if !showsFilter { Spacer(minLength: 0) }
                }
                VStack(alignment: .leading, spacing: Design.Spacing.s) {
                    if showsFilter { filterPicker(for: display) }
                    if showsMakeMain { makeMainButton(for: display) }
                }
            }
            .padding(.horizontal, Design.Spacing.l)
            .padding(.bottom, 6)
        }
    }

    private func filterPicker(for display: DisplayInfo) -> some View {
        Picker("", selection: Binding(
            get: { filter(for: display) },
            set: { chosenFilter = $0 }
        )) {
            Text("Scaled").tag(ModeFilter.hiDPIIfAvailable)
            Text("Native").tag(ModeFilter.allNative)
        }
        .pickerStyle(.segmented)
        .controlSize(.small)
        .labelsHidden()
        .fixedSize()
        .help("'Scaled' uses HiDPI rendering so text stays sharp on Retina (the default for built-in displays). 'Native' is 1:1 pixel mapping. Typical for non-Retina external monitors.")
    }

    private func makeMainButton(for display: DisplayInfo) -> some View {
        Button {
            store.makeMain(display.id)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "menubar.rectangle")
                    .font(.system(size: 9))
                    .accessibilityHidden(true)
                Text("Make main display")
                    .font(PillButtonStyle.font)
                    .lineLimit(1)
            }
        }
        .buttonStyle(PillButtonStyle())
        .fixedSize()
        .help("Moves the menu bar and Dock to this display. The arrangement only shifts. Relative positions are preserved.")
    }

    // MARK: Live preview hint

    /// Offers live preview once, where it would be used.
    ///
    /// The feature that separates VibeRes from the alternatives shipped off by
    /// default with its only mention in a Settings tab, so most people never
    /// found out it exists. The hint sits directly above the rows it applies
    /// to, turns the feature on in place rather than sending the user to
    /// Settings, and never comes back once it has been answered.
    @ViewBuilder
    private var livePreviewHint: some View {
        if !preferences.livePreviewEnabled, !preferences.livePreviewHintDismissed {
            HStack(alignment: .center, spacing: Design.Spacing.s) {
                Image(systemName: "sparkles")
                    .font(Design.Typography.note)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)

                Text("See your desktop in the preview?")
                    .font(Design.Typography.note)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: Design.Spacing.s)

                Button("Turn on") {
                    preferences.livePreviewEnabled = true
                    // Same reset the Settings toggle does: re-enabling is the
                    // user's signal to try the permission again.
                    DesktopCapture.resetPermissionCache()
                    preferences.livePreviewHintDismissed = true
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.mini)
                .help("Shows a screenshot of your desktop scaled into the proposed mode. Asks for Screen Recording the first time.")

                Button {
                    preferences.livePreviewHintDismissed = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
                .help("Dismiss")
            }
            .padding(.horizontal, Design.Spacing.l)
            .padding(.bottom, 6)
        }
    }

    // MARK: Resolution list

    @ViewBuilder
    private func sizeList(for display: DisplayInfo) -> some View {
        let groups = visibleGroups(for: display)
        let split = ResolutionListPartition.split(
            sizes: groups.map { (width: $0.pointWidth, height: $0.pointHeight) },
            currentIndex: groups.firstIndex { group in
                group.modesByRefresh.contains {
                    $0.mode.ioDisplayModeID == display.currentMode?.ioDisplayModeID
                }
            }
        )

        VStack(spacing: 0) {
            ForEach(split.primary, id: \.self) { index in
                row(for: groups[index], on: display)
            }

            if !split.collapsed.isEmpty {
                // The small end of the list is available but not in the way.
                // Collapsed rather than dropped: someone occasionally does want
                // 1280×720 for a screen share.
                DisclosureGroup(isExpanded: $showSmallerSizes) {
                    ForEach(split.collapsed, id: \.self) { index in
                        row(for: groups[index], on: display)
                    }
                } label: {
                    Text("\(split.collapsed.count) smaller sizes")
                        .font(Design.Typography.cardSubtitle)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, Design.Spacing.l)
                .padding(.top, Design.Spacing.xs)
            }
        }
        // One snapshot per detail-view appearance, taken on the *first hover*
        // rather than on appearance.
        //
        // It used to fire on appearance, which meant someone who turned on
        // "Live preview on hover" was asked for Screen Recording the moment
        // they opened a display — before they had hovered anything, and with
        // nothing on screen connecting the prompt to the feature. Apple's
        // guidance is to ask at the point of use, and this is that point.
        // Failures still fall back silently to the geometric preview.
        .task(id: hoveredGroupID) {
            guard preferences.livePreviewEnabled,
                  hoveredGroupID != nil,
                  desktopSnapshot == nil
            else { return }
            desktopSnapshot = await DesktopCapture.snapshot(of: displayID)
        }
        .onChange(of: displayID) { _, _ in
            // Belt and braces: a detail view is rebuilt per display, but a
            // reused instance must not paint one display's desktop into
            // another's preview.
            desktopSnapshot = nil
        }
    }

    @ViewBuilder
    private func row(for group: ResolutionGroup, on display: DisplayInfo) -> some View {
        let isCurrent = group.modesByRefresh.contains {
            $0.mode.ioDisplayModeID == display.currentMode?.ioDisplayModeID
        }
        CompactResolutionRow(
            group: group,
            currentMode: display.currentMode,
            currentIsVariable: display.currentMode.map(display.isVariable) ?? false,
            isHovered: hoveredGroupID == group.id,
            simpleMode: preferences.simpleMode,
            onHoverChange: { hovering in
                guard !isCurrent else { return }
                hoveredGroupID = hovering ? group.id : (hoveredGroupID == group.id ? nil : hoveredGroupID)
            },
            apply: { mode in store.apply(mode, to: display.id, confirmFirst: preferences.confirmDisplayChanges) }
        )
    }

    /// Returns the (current mode, hovered group) pair we should preview,
    /// or nil if there's nothing to show. Encapsulates the "is the cursor
    /// over a real previewable row?" check so the preview slot and its
    /// height stay in lockstep — no slot reserved when nothing is hovered.
    private func previewTarget(for display: DisplayInfo) -> (cur: CGDisplayMode, group: ResolutionGroup)? {
        guard let cur = display.currentMode,
              let id = hoveredGroupID,
              let group = visibleGroups(for: display).first(where: { $0.id == id }),
              !group.modesByRefresh.contains(where: { $0.mode.ioDisplayModeID == cur.ioDisplayModeID })
        else { return nil }
        return (cur, group)
    }

    // MARK: Filtering helpers

    private func allGroups(for display: DisplayInfo) -> [ResolutionGroup] {
        // DisplayInfo.groups is pre-computed during snapshot — no rebuild on render.
        display.groups
    }

    private func hasBothKinds(for display: DisplayInfo) -> Bool {
        let kinds = Set(allGroups(for: display).map(\.isHiDPI))
        return kinds.count > 1
    }

    private func visibleGroups(for display: DisplayInfo) -> [ResolutionGroup] {
        let all = allGroups(for: display)
        switch filter(for: display) {
        case .hiDPIIfAvailable:
            let hidpi = all.filter(\.isHiDPI)
            return hidpi.isEmpty ? all : hidpi
        case .allNative:
            let native = all.filter { !$0.isHiDPI }
            return native.isEmpty ? all : native
        }
    }
}

// MARK: - Footer

/// Footer rendered as a native-looking vertical menu list directly in the popover.
/// Each row mimics NSMenuItem chrome: SF symbol on the left, label in the middle,
/// keyboard shortcut on the right, accent-color highlight on hover. Real ⌘-shortcuts
/// are wired via `.keyboardShortcut` modifiers on the underlying buttons, except
/// Revert, which names the global Revert shortcut instead.
private struct FooterBar: View {
    @Environment(DisplayStore.self) private var store
    @Environment(Preferences.self) private var preferences
    /// Optional: the offscreen demos render the footer without shortcuts.
    @Environment(HotkeyCenter.self) private var hotkeys: HotkeyCenter?
    @Environment(UpdateStatus.self) private var updateStatus
    @Environment(\.updater) private var updater
    @Environment(\.openSettings) private var openSettings
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            // Native NSMenu metrics, measured on macOS 26: a separator item is
            // 11pt (5 + 1 + 5) and the menu keeps 5pt at its bottom edge.
            // Without the top inset the line sat flush on the last card.
            Rectangle()
                .fill(Design.Palette.separator)
                .frame(height: 1)
                .padding(.top, Design.Layout.menuInset)

            VStack(spacing: 0) {
                if store.revert.canRevert {
                    MenuRow(
                        icon: "arrow.uturn.backward.circle",
                        label: revertLabel,
                        detail: revertDetail,
                        // One Revert shortcut: the global one the user sets in
                        // Settings, which works with the popover open too. A
                        // second, popover-only ⌘Z next to it read as two
                        // different actions.
                        shortcut: RevertRowShortcut.label(
                            saved: preferences.revertHotkey,
                            inactive: hotkeys?.inactive[.revert]
                        ),
                        shortcutIsGlobal: true,
                        action: {
                            store.performRevert()
                            // No toast — displays jump back, the row
                            // disappears, that's the feedback.
                        }
                    )
                    // Waits for Refresh and Settings to make room.
                    .transition(.row(reduceMotion: reduceMotion))
                }

                MenuRow(
                    icon: "arrow.clockwise",
                    label: "Refresh",
                    shortcut: "⌘R",
                    action: {
                        // Refresh both data sources the popover surfaces:
                        // the display list (sync, fast) and the update
                        // banner (async — fires off but doesn't block the UI).
                        store.refresh()
                        updater?.checkForUpdates()
                    }
                )
                .keyboardShortcut("r")

                MenuRow(
                    icon: "gearshape",
                    label: "Settings…",
                    shortcut: "⌘,",
                    action: {
                        // Open the standard Settings scene. Activate the app
                        // first because MenuBarExtra(.window) doesn't bring
                        // the new window forward by itself.
                        NSApp.activate(ignoringOtherApps: true)
                        openSettings()
                    }
                )
                .keyboardShortcut(",")

                MenuRow(
                    icon: "info.circle",
                    label: "About VibeRes",
                    shortcut: nil,
                    action: { showAbout() }
                )

                MenuRow(
                    icon: "power",
                    label: "Quit",
                    shortcut: "⌘Q",
                    action: { NSApp.terminate(nil) }
                )
                .keyboardShortcut("q")
            }
            .padding(.vertical, Design.Layout.menuInset)
        }
    }

    /// The revert row's label: what the screen goes back to, short enough
    /// for one line in every language. The display's name made it wrap
    /// ("Revert Built-in Retina Display → 1512×982"), so it moved to
    /// `revertDetail`, the tooltip and what VoiceOver reads.
    ///
    /// Built from the history's values rather than `RevertHistory.summary`,
    /// which is a finished English sentence a catalog cannot translate.
    private var revertLabel: LocalizedStringKey {
        let revert = store.revert
        let alsoMain = revert.beforeMainID != nil
        switch revert.entries.count {
        case 0:
            // A main-only revert has no entries; name it rather than falling
            // back to the generic label.
            return alsoMain ? "Revert main display" : "Revert last change"
        case 1:
            // With the main display too there is no room for the size in
            // every language; the tooltip carries it.
            return alsoMain
                ? "Revert size and main display"
                : "Revert to \(revert.entries[0].beforeSize)"
        case let n:
            return "Revert \(n) displays"
        }
    }

    /// The whole sentence behind `revertLabel`, naming every display it
    /// touches.
    private var revertDetail: LocalizedStringKey {
        let revert = store.revert
        let alsoMain = revert.beforeMainID != nil
        switch revert.entries.count {
        case 0:
            return alsoMain ? "Revert main display" : "Revert last change"
        case 1:
            let entry = revert.entries[0]
            let size = entry.beforeSize
            return alsoMain
                ? "Revert \(entry.displayName) → \(size) and main display"
                : "Revert \(entry.displayName) → \(size)"
        default:
            let names = revert.entries.map(\.displayName).formatted(.list(type: .and).locale(locale))
            return alsoMain ? "Revert \(names) and main display" : "Revert \(names)"
        }
    }

    private func showAbout() {
        let credits = NSAttributedString(
            string: "Modern menubar resolution switcher for macOS.\nMIT licensed · github.com/m-moravcik/VibeRes",
            attributes: [.font: NSFont.systemFont(ofSize: 11)]
        )
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: credits,
            .applicationName: "VibeRes",
            .applicationVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1",
        ])
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// What the popover's Revert row shows as its shortcut.
@MainActor
enum RevertRowShortcut {
    /// The user's global Revert shortcut, once one is set and actually
    /// registered; nothing otherwise. A combination another app holds does
    /// not work, so naming it would promise something that does nothing.
    static func label(saved: KeyCombo?, inactive: HotkeyProblem?) -> String? {
        guard let saved, inactive == nil else { return nil }
        return saved.localizedDisplayString()
    }
}

private struct MenuRow: View {
    let icon: String
    /// A key, not a `String`: `Text(String)` is verbatim, which is how the
    /// footer stayed English in every language while its translations sat
    /// unused in the catalog.
    let label: LocalizedStringKey
    /// The full sentence when `label` is a short form of it: shown as the
    /// tooltip and read by VoiceOver instead of the label.
    var detail: LocalizedStringKey? = nil
    let shortcut: String?
    /// True when `shortcut` is a global hotkey rather than a
    /// `.keyboardShortcut` on this button, so VoiceOver has to be told it.
    var shortcutIsGlobal = false
    let action: () -> Void
    var isEnabled: Bool = true

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Design.Spacing.m) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .frame(width: 16, alignment: .center)
                    .accessibilityHidden(true)

                // A menu item is one line. Labels are written to fit; this
                // keeps a longer translation from wrapping the row.
                Text(label)
                    .font(.system(size: 13))
                    .lineLimit(1)

                Spacer()

                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(isHovering && isEnabled ? AnyShapeStyle(Color.white) : AnyShapeStyle(.secondary))
                        .accessibilityHidden(true) // Announced by the keyboardShortcut or the value below
                }
            }
            .foregroundStyle(isHovering && isEnabled ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
            .padding(.horizontal, Design.Spacing.l)
            .padding(.vertical, Design.Layout.footerRowVerticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(isHovering && isEnabled ? Color.accentColor : Color.clear)
                    .padding(.horizontal, 4)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { isHovering = $0 }
        .help(ifPresent: detail)
        .accessibilityLabel(detail ?? label)
        .accessibilityValue(Text(verbatim: shortcutIsGlobal ? shortcut ?? "" : ""))
    }
}

// MARK: - Resolution row

// MARK: - Update banner

/// Subtle banner shown at the top of the root popover when GitHub has a newer
/// release than the running app. Click → opens the release page in Safari.
private struct UpdateReadyBanner: View {
    let install: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: install) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Update ready")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Click to restart into the new version")
                        .font(Design.Typography.note)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "arrow.clockwise")
                    .font(Design.Typography.footer)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: Design.Radius.card)
                    .fill(Color.green.opacity(isHovering ? 0.18 : 0.10))
            )
            .padding(.horizontal, Design.Spacing.m)
            .padding(.top, Design.Spacing.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("Installs the downloaded update and relaunches VibeRes")
    }
}

// MARK: - Back button

/// The back button's capsule, on its own so the detail header can reserve
/// the same width on the other side of the title without a second button.
private struct BackButtonLabel: View {
    let isHovering: Bool

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "chevron.left")
                .font(.system(size: 11, weight: .bold))
                .accessibilityHidden(true)
            Text("Back")
                .font(Design.Typography.control)
        }
        .foregroundStyle(isHovering ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.primary))
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(isHovering ? Color.accentColor : Color.secondary.opacity(0.18))
        )
    }
}

private struct BackButton: View {
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            BackButtonLabel(isHovering: isHovering)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .keyboardShortcut(.cancelAction)
        .accessibilityLabel("Back")
        .accessibilityHint("Return to display list")
        .help("Return to display list")
    }
}

// MARK: - Compact resolution row (new design)

/// One row per point size.
///
/// The inline real-estate badge is deliberately absent: it competed visually
/// with the refresh chips and crowded the row. The percentage still reaches the
/// user through `tooltipText`. Keep it that way unless the row layout changes.
/// Refresh rates render as a native segmented Picker for accessibility and
/// consistency with other macOS controls.
private struct CompactResolutionRow: View {
    let group: ResolutionGroup
    let currentMode: CGDisplayMode?
    /// The display runs a variable refresh mode right now, which a one-click
    /// apply keeps (see `VariableRefresh.preferredIndex`).
    let currentIsVariable: Bool
    /// Whether the cursor is currently over this row. Hover state lives in
    /// the parent view so it can render a single shared preview banner
    /// rather than a per-row popover (which would steal the first click).
    let isHovered: Bool
    /// When true, the per-rate chip group is hidden and a click on the row
    /// applies `preferredOption`: the highest rate, or the variable one when
    /// the display is on VRR already. Driven by `Preferences.simpleMode`.
    let simpleMode: Bool
    let onHoverChange: (Bool) -> Void
    let apply: (CGDisplayMode) -> Void
    /// The highlighted rate is one capsule that slides between chips.
    @Namespace private var rateHighlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var currentModeID: Int32? { currentMode?.ioDisplayModeID }

    /// What Simple Mode applies on a row click, and Advanced Mode on a click
    /// on the size label. It used to be "the highest rate", which turned a
    /// display on Adaptive Sync into a fixed 160 Hz one (issue #7).
    private var preferredOption: RefreshOption<CGDisplayMode>? {
        group.preferredOption(currentIsVariable: currentIsVariable)
    }

    /// The row is a `Button`, not an `HStack` with an `.onTapGesture`.
    ///
    /// It used to be the latter, which made the app's primary action
    /// mouse-only: a tap gesture is not an accessibility element with an
    /// action, so VoiceOver announced a static group and keyboard focus never
    /// landed on the row. Simple Mode — the default for fresh installs — hides
    /// the per-rate chips, so that gesture was the *only* way to apply a mode.
    ///
    /// The two modes build different button shapes rather than nesting
    /// buttons, because a button inside a button is where SwiftUI's hit
    /// testing on macOS gets unpredictable:
    ///  - Simple Mode: the whole row is one button.
    ///  - Advanced Mode: the size label is a button that applies the highest
    ///    rate, and each chip is its own button beside it — so clicking the
    ///    label or the gap still means "I don't care, give me the best rate"
    ///    instead of being a dead zone.
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            if simpleMode {
                rowButton {
                    HStack(alignment: .center, spacing: 10) {
                        sizeLabel
                        Spacer(minLength: 6)
                        simpleHzLabel
                    }
                }
            } else {
                rowButton {
                    HStack(alignment: .center, spacing: 0) {
                        sizeLabel
                        Spacer(minLength: 6)
                    }
                }
                refreshSegment
                    .fixedSize()
            }
        }
        .padding(.horizontal, Design.Spacing.l)
        .padding(.vertical, 6)
        .background(
            isHovered && !isCurrentSize
                ? Color.secondary.opacity(0.08)
                : Color.clear
        )
        .contentShape(Rectangle())
        .onHover { onHoverChange($0) }
    }

    /// Wraps a row label in the apply button, with the accessibility and
    /// tooltip surface both modes share.
    @ViewBuilder
    private func rowButton<Label: View>(@ViewBuilder label: () -> Label) -> some View {
        Button {
            if let option = preferredOption {
                apply(option.mode)
            }
        } label: {
            label()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityValue(tooltipText)
        .help(tooltipText)
    }

    /// What VoiceOver reads for the row's action. In Simple Mode it has to
    /// carry the refresh rate too, because the Hz label beside it is decorative.
    private var accessibilityLabelText: String {
        var text = "\(group.pointWidth) by \(group.pointHeight)"
        if simpleMode, let preferred = preferredOption, let hz = preferred.mode.refreshHz {
            text += preferred.isVariable ? ", variable refresh rate up to \(hz) hertz" : ", \(hz) hertz"
        }
        if isCurrentSize { text += ", current" }
        return text
    }

    private var sizeLabel: some View {
        Text(verbatim: ModeFormat.size(width: group.pointWidth, height: group.pointHeight))
            .font(.system(size: 13, weight: isCurrentSize ? .semibold : .regular).monospacedDigit())
            .foregroundStyle(isCurrentSize ? AnyShapeStyle(Design.Palette.accentText) : AnyShapeStyle(.primary))
            .frame(minWidth: 100, alignment: .leading)
            // Fades to the accent rather than cutting to it when this becomes
            // the current size; nothing moves.
            .animation(Design.Motion.quick, value: isCurrentSize)
            .accessibilityHidden(true)
    }

    /// Subtle Hz hint shown in Simple Mode — communicates the preferred
    /// refresh rate without the chip group's chrome. Hidden from VoiceOver
    /// because `accessibilityLabelText` already says it. "VRR" when the click
    /// would apply a variable mode that has a fixed twin, matching its chip.
    @ViewBuilder
    private var simpleHzLabel: some View {
        if let preferred = preferredOption {
            Group {
                if preferred.isVRRTwin {
                    Text("VRR")
                } else {
                    Text(verbatim: preferred.mode.refreshHz.map { ModeFormat.rate($0) } ?? "")
                }
            }
            .font(Design.Typography.cardSubtitle)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var refreshSegment: some View {
        let entries = group.modesByRefresh
        if entries.count == 1, let only = entries.first {
            Button {
                apply(only.mode)
            } label: {
                Text(verbatim: only.hz > 0 ? ModeFormat.rate(only.hz) : "-")
                    .font(.system(size: 11, weight: only.mode.ioDisplayModeID == currentModeID ? .semibold : .regular).monospacedDigit())
                    .foregroundStyle(only.mode.ioDisplayModeID == currentModeID ? Color.white : .secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill(only.mode.ioDisplayModeID == currentModeID
                                  ? Color.accentColor
                                  : Color.secondary.opacity(0.16))
                    )
            }
            .buttonStyle(.plain)
            .modifier(VariableRateHint(option: only))
        } else {
            // Multi-rate: render as horizontally laid-out chips, but bigger and
            // grouped in a single capsule "track" so they read as one control.
            //
            // Five or more chips get tighter padding. An Adaptive Sync panel
            // offering 60 · 95 · 144 · 160 · VRR at the regular width pushed
            // the track past the 300 pt popover next to a 2 560 × 1 440 label.
            let compact = entries.count > 4
            HStack(spacing: 0) {
                ForEach(entries.indices, id: \.self) { index in
                    let entry = entries[index]
                    let isActive = entry.mode.ioDisplayModeID == currentModeID

                    Button {
                        apply(entry.mode)
                    } label: {
                        chipLabel(for: entry)
                            .font(.system(size: 11, weight: isActive ? .bold : .regular).monospacedDigit())
                            .foregroundStyle(isActive ? Color.white : .primary)
                            .frame(minWidth: compact ? 20 : 22)
                            .padding(.vertical, 3)
                            .padding(.horizontal, compact ? 4 : 6)
                            .background(chipBackground(active: isActive, modeID: entry.mode.ioDisplayModeID))
                    }
                    .buttonStyle(.plain)
                    .modifier(VariableRateHint(option: entry))

                    if index < entries.count - 1 {
                        Rectangle()
                            .fill(Color.secondary.opacity(0.18))
                            .frame(width: 1, height: 12)
                    }
                }
            }
            .background(
                Capsule().fill(Color.secondary.opacity(0.12))
            )
            .animation(reduceMotion ? Design.Motion.quick : Design.Motion.chip, value: currentModeID)
        }
    }

    /// A rate's number, or "VRR" for a variable option whose rate also has a
    /// fixed chip. A variable rate without one (ProMotion's 120) keeps its
    /// number: to the user it simply is the 120 Hz option.
    @ViewBuilder
    private func chipLabel(for option: RefreshOption<CGDisplayMode>) -> some View {
        if option.isVRRTwin {
            Text("VRR")
        } else {
            Text("\(option.hz)")
        }
    }

    /// Avoids `AnyView` type-erasure (which defeats SwiftUI's diffing) by using
    /// `@ViewBuilder` with both branches typed as concrete shapes.
    ///
    /// The highlight slides from chip to chip; under Reduce Motion each chip
    /// keeps its own, so the old one fades out and the new one fades in.
    @ViewBuilder
    private func chipBackground(active: Bool, modeID: Int32) -> some View {
        if active {
            Capsule().fill(Color.accentColor)
                .matchedGeometryEffect(id: reduceMotion ? AnyHashable(modeID) : "rate", in: rateHighlight)
        } else {
            Color.clear
        }
    }

    private var isCurrentSize: Bool {
        guard let id = currentModeID else { return false }
        return group.modesByRefresh.contains { $0.mode.ioDisplayModeID == id }
    }

    private var tooltipText: String {
        let kind = group.isHiDPI ? "Scaled (HiDPI)" : "Native (1:1)"
        let pixels = "\(ModeFormat.size(width: group.pixelWidth, height: group.pixelHeight)) pixels"
        let area = areaDelta
        return "\(kind) · \(pixels)\(area)"
    }

    private var areaDelta: String {
        guard let cur = currentMode,
              let pct = RealEstateBadge.percentChange(
                  currentWidth: cur.width, currentHeight: cur.height,
                  proposedWidth: group.pointWidth, proposedHeight: group.pointHeight
              ),
              pct != 0
        else { return "" }
        let sign = pct > 0 ? "+" : "−"
        return " · \(sign)\(abs(pct))% screen space"
    }
}



/// Tooltip and VoiceOver label of one refresh chip. A variable chip says so
/// whatever its label reads, so ProMotion's "120" also explains itself.
private struct VariableRateHint: ViewModifier {
    let option: RefreshOption<CGDisplayMode>

    func body(content: Content) -> some View {
        if option.hz == 0 {
            // The placeholder chip of a mode that reports no rate says nothing.
            content
        } else if option.isVariable {
            content
                .help("Variable refresh rate, up to \(option.hz) Hz")
                .accessibilityLabel("Variable refresh rate, up to \(option.hz) Hz")
        } else {
            content
                .help(Text(verbatim: ModeFormat.rate(option.hz)))
                .accessibilityLabel("\(option.hz) Hertz")
        }
    }
}

private extension View {
    /// A tooltip only when there is something to say. Fixed for a given row,
    /// so the branch never swaps the view's identity while it is on screen.
    @ViewBuilder
    func help(ifPresent text: LocalizedStringKey?) -> some View {
        if let text {
            help(text)
        } else {
            self
        }
    }
}
