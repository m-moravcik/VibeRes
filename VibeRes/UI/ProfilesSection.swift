import SwiftUI

/// Compact profiles strip shown above the displays list. Each saved profile is one
/// pill button; tap to apply, right-click for actions. "+" pill expands an inline
/// save form letting users include/exclude displays and mark externals as flexible.
struct ProfilesSection: View {
    @Environment(ProfileStore.self) private var profiles
    @Environment(DisplayStore.self) private var displays
    @Environment(Preferences.self) private var preferences
    @Environment(\.popoverSession) private var popoverSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shownMode: Mode = .idle
    @State private var note = PopoverNote<NoteBody>()
    @State private var autoApplyAnnouncement = AutoApplyAnnouncement()
    @FocusState private var nameFieldFocused: Bool
    /// Opens the save form on appear, for the screenshot harness. See `RootView`.
    private let opensSaveForm: Bool

    init(opensSaveForm: Bool = false) {
        self.opensSaveForm = opensSaveForm
    }

    /// What the section shows. Switching panels changes the popover's height,
    /// so it animates in one transaction that also reaches the cards and the
    /// footer below, which are `RootView`'s and out of reach of an
    /// `.animation` here. Typing into a panel does not animate.
    private var mode: Mode {
        get { shownMode }
        nonmutating set {
            guard newValue.kind != shownMode.kind else {
                shownMode = newValue
                return
            }
            withAnimation(reduceMotion ? Design.Motion.jump : Design.Motion.closeUp) {
                shownMode = newValue
            }
        }
    }

    /// What the note under the pills is currently showing.
    ///
    /// Apply results arrive as a structured `ApplyOutcomeNote` so they can be
    /// localised from values rather than from pre-formatted English. The ad-hoc
    /// confirmations ("Updated 'Desk'") are String Catalog keys.
    enum NoteBody: Equatable {
        case outcome(ApplyOutcomeNote)
        case message(LocalizedStringKey)

        var text: Text {
            switch self {
            // Already resolved through the String Catalog, so verbatim — a
            // second lookup would search for the translated sentence as a key.
            case let .outcome(note): return Text(verbatim: note.localizedDescription())
            case let .message(key): return Text(key)
            }
        }

        /// The displays an apply skipped, on the note's second line.
        var detail: Text? {
            guard case let .outcome(note) = self, let skipped = note.localizedSkipped() else { return nil }
            return Text(verbatim: skipped)
        }
    }

    /// What the section is currently showing.
    enum Mode: Equatable {
        case idle
        case saving(SaveFormState)
        case renaming(profileID: UUID, newName: String)
        case editing(EditFormState)
        /// Partial-match warning before a manual apply commits. Shows which
        /// entries will be skipped / which live displays go untouched, plus
        /// Apply Anyway / Cancel buttons. Kept inline (not NSAlert) so the
        /// popover doesn't dismiss while the user reads.
        case confirmingApply(ConfirmApplyState)
        /// Deleting a profile is the one irreversible action in the app —
        /// there is no undo, and Revert undoes display changes, not the
        /// profile store. Inline for the same reason as `confirmingApply`: an
        /// NSAlert dismisses the popover out from under the question.
        case confirmingDelete(profileID: UUID, name: String)

        /// Which panel is up, without what is typed into it, so switching
        /// panels animates and typing a name does not.
        var kind: Int {
            switch self {
            case .idle: return 0
            case .saving: return 1
            case .renaming: return 2
            case .editing: return 3
            case .confirmingApply: return 4
            case .confirmingDelete: return 5
            }
        }
    }

    struct ConfirmApplyState: Equatable {
        let profileID: UUID
        let profileName: String
        let preview: ProfileApplyPreview
        let classification: DisplaySetClassifier.Classification
    }

    /// State of the inline "Save profile" form.
    struct SaveFormState: Equatable {
        var name: String = ""
        /// Per-display: include? + how to bind (specific vs anyExternal)
        var perDisplay: [DisplayChoice] = []
        /// Which included display becomes main on apply; nil = don't change.
        var mainDisplayID: CGDirectDisplayID?
    }

    struct DisplayChoice: Equatable, Identifiable {
        let displayID: CGDirectDisplayID
        let displayName: String
        let isBuiltIn: Bool
        let currentModeDescription: String
        var isIncluded: Bool
        var matchAnyExternal: Bool   // only meaningful for non-built-in
        var id: CGDirectDisplayID { displayID }
    }

    /// State of the inline "Edit profile" form. Each row corresponds to one
    /// existing Profile.Entry; the user can flip its include flag, switch
    /// between specific/anyExternal matchers (externals only), and tweak
    /// the recorded mode (point size + Hz + HiDPI). When the matched live
    /// display is connected we offer real available modes; when it isn't,
    /// we let the user keep or hand-edit the snapshotted values.
    struct EditFormState: Equatable {
        let profileID: UUID
        var name: String
        var entries: [EntryEdit]
        /// Row whose display becomes main on apply; nil = don't change.
        var mainRowID: UUID?
        /// Global shortcut, saved with the rest of the form.
        var hotkey: KeyCombo?
    }

    struct EntryEdit: Equatable, Identifiable {
        let id: UUID  // synthesised per-row, stable across binding renders
        var matcherKind: MatcherKind     // specific (edid/builtIn) vs anyExternal
        var isBuiltIn: Bool              // immutable — derived from original matcher
        var vendor: UInt32               // remembered for restore on specific switch
        var model: UInt32
        var serial: UInt32
        var displayName: String
        var pointWidth: Int
        var pointHeight: Int
        var refreshHz: Int?
        var isHiDPI: Bool
        var isIncluded: Bool
        /// Live modes available right now for the bound display, if any. Empty
        /// when the matcher doesn't bind to a connected display — user keeps
        /// the snapshotted values without a picker.
        var availableModes: [LiveMode]
        /// The entry targets the variable refresh (VRR) mode at `refreshHz`.
        var isVariableRefresh = false
    }

    enum MatcherKind: Equatable {
        case specific
        case anyExternal
    }

    /// Trimmed CGDisplayMode info captured at form-build time so the picker
    /// menus don't keep CG references alive across re-renders.
    struct LiveMode: Equatable, Hashable {
        let pointWidth: Int
        let pointHeight: Int
        let refreshHz: Int?
        let isHiDPI: Bool
        var isVariable = false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("PROFILES")
                    .font(Design.Typography.sectionHeader)
                    // Secondary, not tertiary: measured in Eject Guard, which
                    // uses the same header, tertiary gives 2.74:1 on the dark
                    // popover against the 4.5:1 WCAG asks for; secondary 5.6:1.
                    .foregroundStyle(.secondary)
                    .tracking(0.5)
                    // Tooltip moved off the standalone info-circle icon (which read
                    // as "click me" but only reacted to hover) onto the label
                    // itself. Power users still get the explanation on hover; the
                    // header no longer mis-signals an interactive control.
                    .help("Profiles save the resolution and refresh rate of each chosen display so you can apply them with one click. Externals can be locked to a specific monitor or set to match any external (handy for presentations).")
                Spacer()
            }
            .padding(.horizontal, Design.Spacing.l)
            .padding(.top, Design.Spacing.s)

            // Each panel takes the pills' place by crossfading around the
            // rows under it making room, rather than cutting in. See `mode`.
            Group {
                switch mode {
                case .idle:
                    idlePillBar
                case .saving:
                    saveForm
                case .renaming:
                    renameForm
                case .editing:
                    editForm
                case .confirmingApply:
                    confirmApplyPanel
                case .confirmingDelete:
                    confirmDeletePanel
                }
            }
            .transition(.row(reduceMotion: reduceMotion))

            if let current = note.current {
                // A note that says a monitor fell back to 60 Hz is the only
                // explanation the user gets, so only the reassuring ones
                // expire on their own; the rest stay until dismissed or the
                // popover closes. See `PopoverNote`.
                NoteRow(tone: current.tone, text: current.body.text, detail: current.body.detail) {
                    changeNote { $0.dismiss() }
                }
                .padding(.top, 2)
                // A new note, even with the same words, arrives as a new one.
                .id(current.generation)
                .transition(.note(reduceMotion: reduceMotion))
            }
        }
        .padding(.bottom, Design.Spacing.xs)
        .onAppear {
            if opensSaveForm, mode == .idle {
                mode = .saving(buildInitialFormState())
            }
        }
        // Auto-apply itself runs in the stores when the displays change (see
        // DisplayStore.onAutoApplyNeeded); the popover only says it happened.
        .onChange(of: profiles.lastAutoApply) {
            announceFreshAutoApply()
        }
        .onChange(of: popoverSession) {
            changeNote { $0.dismiss() }
            // An auto-apply that arrived in this same update must still be
            // said, whichever of the two handlers runs first.
            autoApplyAnnouncement.reset()
            announceFreshAutoApply()
            // The confirmations answer a click from the last open; a reopen
            // hours later must not find "Apply 'Desk'?" still waiting. The
            // forms keep what was typed into them.
            switch mode {
            case .confirmingApply, .confirmingDelete: mode = .idle
            case .idle, .saving, .renaming, .editing: break
            }
        }
    }

    // MARK: - Idle pills

    @ViewBuilder
    private var idlePillBar: some View {
        if profiles.profiles.isEmpty {
            HStack {
                Text("Save a multi-display preset")
                    .font(Design.Typography.footer)
                    .foregroundStyle(.secondary)
                Spacer()
                saveButton
            }
            .padding(.horizontal, Design.Spacing.l)
        } else {
            // Resolved once per render rather than once per pill: the check
            // walks every entry against every live display, so asking it
            // inside the loop made the pill bar quadratic in the thing users
            // add most.
            let active = activeProfileIDs
            let waiting = waitingProfiles
            FlowLayout(spacing: 4, lineSpacing: 4) {
                ForEach(Array(profiles.profiles.enumerated()), id: \.element.id) { index, profile in
                    ProfilePill(
                        profile: profile,
                        isCurrentlyFlexible: isFlexible(profile),
                        isActive: active.contains(profile.id),
                        waitingFor: waiting[profile.id],
                        previewProvider: { profiles.previewApply(profile, against: displays.displays) }
                    ) {
                        // Classify before applying. Clean fit (.exactMatch)
                        // commits immediately. Anything else routes through
                        // the inline confirmation panel so the user sees
                        // what will be skipped or left alone before the
                        // apply mutates display state.
                        let live = displays.liveSnapshot()
                        let classification = DisplaySetClassifier.classify(
                            profiles.bindings(of: profile, to: live),
                            against: live
                        )
                        if DisplaySetClassifier.isCleanApply(classification) {
                            commitApply(profile)
                        } else {
                            let preview = profiles.previewApply(profile, against: live)
                            mode = .confirmingApply(ConfirmApplyState(
                                profileID: profile.id,
                                profileName: profile.name,
                                preview: preview,
                                classification: classification
                            ))
                        }
                    } onRename: {
                        mode = .renaming(profileID: profile.id, newName: profile.name)
                    } onUpdateCurrent: {
                        guard profiles.updateFromCurrent(profile, displays: displays.displays) != nil else { return }
                        announce("Updated '\(profile.name)' with current setup", tone: .info)
                    } onToggleFlexible: {
                        let result = profiles.toggleFlexible(profile, displays: displays.displays)
                        switch result {
                        case .madeFlexible:
                            announce("'\(profile.name)' now matches any external monitor", tone: .info)
                        case .madeSpecific:
                            announce("'\(profile.name)' is locked to current monitors", tone: .info)
                        case .failedToSave, .notFound:
                            // A failed save shows the store's error row; a
                            // profile another process deleted is already gone
                            // from the list.
                            return
                        case .blockedNoExternal:
                            announce("Connect the external monitor first to lock '\(profile.name)' to it.", tone: .problem)
                        case .blockedSeveralExternals:
                            announce("Only one monitor in '\(profile.name)' can be set to 'match any external monitor'. Choose which one in Edit…", tone: .problem)
                        }
                    } onEdit: {
                        mode = .editing(buildInitialEditState(for: profile))
                    } onDelete: {
                        mode = .confirmingDelete(profileID: profile.id, name: profile.name)
                    }
                    // ⌘1…⌘9 require popover key focus.
                    // Only the first nine get one; a tenth profile would need
                    // ⌘0, which reads as "zero" not "tenth".
                    .modifier(ProfileShortcut(index: index))
                }
                saveButton
            }
            .padding(.horizontal, Design.Spacing.l)
        }
    }

    /// Profiles none of whose displays is connected, with the displays they
    /// wait for. Their pills dim and say which monitor would bring them back.
    private var waitingProfiles: [UUID: [String]] {
        let live = displays.displays
        var result: [UUID: [String]] = [:]
        for profile in profiles.profiles {
            let classification = DisplaySetClassifier.classify(profiles.bindings(of: profile, to: live), against: live)
            result[profile.id] = ProfilePill.waitingFor(profile, classification: classification)
        }
        return result
    }

    /// The profiles whose saved setup is what the displays are doing right
    /// now — the pills that draw the checkmark and the accent border.
    private var activeProfileIDs: Set<UUID> {
        let live = displays.displays
        return Set(
            profiles.profiles
                .filter { profiles.isCurrentState($0, displays: live) }
                .map(\.id)
        )
    }

    /// Applies ⌘<n> to the first nine pills and nothing to the rest.
    private struct ProfileShortcut: ViewModifier {
        let index: Int

        func body(content: Content) -> some View {
            if index < 9, let key = KeyEquivalent(exactly: index + 1) {
                content.keyboardShortcut(key)
            } else {
                content
            }
        }
    }

    private var saveButton: some View {
        Button {
            mode = .saving(buildInitialFormState())
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "plus")
                    .font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
                Text("Save")
                    .font(Design.Typography.footer)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
            )
        }
        .buttonStyle(.plain)
        .help("Save displays into a profile")
        .accessibilityLabel("Save current displays into a profile")
    }

    // Removed: previously rendered an info.circle icon that only fired
    // on hover. Users read it as a clickable button (macOS convention)
    // and tried to click — nothing happened. Tooltip moved to the
    // PROFILES label above.

    private func buildInitialFormState() -> SaveFormState {
        var state = SaveFormState()
        state.name = suggestedName
        state.perDisplay = displays.displays.map { d in
            DisplayChoice(
                displayID: d.id,
                displayName: d.name,
                isBuiltIn: CGDisplayIsBuiltin(d.id) != 0,
                currentModeDescription: d.currentMode.map { currentModeDescription($0, on: d) } ?? "",
                isIncluded: true,
                matchAnyExternal: false
            )
        }
        return state
    }

    private var suggestedName: String {
        Profile.suggestedName(
            displayNames: displays.displays.map(\.name),
            existingNames: Set(profiles.profiles.map(\.name))
        )
    }

    /// Tells the user when two of the monitors they just saved report the same
    /// EDID, because the saved entries cannot tell those two apart: at apply
    /// time each entry binds to every display its matcher accepts, so one entry
    /// drives both screens.
    ///
    /// A warning rather than a rejection — the displays really are
    /// indistinguishable, so there is nothing the user could fix in the form.
    private func warnIfDisplaysAreIndistinguishable(selection: [CGDirectDisplayID: ProfileMatchKind]) {
        let specific = displays.displays.filter { selection[$0.id] == .specific }
        let ambiguous = DisplayIdentity.ambiguous(specific.map { DisplayIdentity.capture($0.id) })
        guard !ambiguous.isEmpty else { return }

        let names = specific
            .filter { ambiguous.contains(DisplayIdentity.capture($0.id)) }
            .map(\.name)
        let listed = Set(names).sorted().joined(separator: ", ")
        announce(
            "Saved, but \(listed) report the same identity. This profile cannot tell them apart and will set both the same way.",
            tone: .fallback
        )
    }

    /// Says "VRR" where the display also offers the fixed rate, so the save
    /// form shows which of the two the profile will remember.
    private func currentModeDescription(_ m: CGDisplayMode, on display: DisplayInfo) -> String {
        ModeSummary.text(width: m.width, height: m.height, refreshHz: m.refreshHz,
                         isVRR: display.isVRRTwin(m), isHiDPI: m.isHiDPI)
    }

    /// Performs the actual apply on a background task and announces the
    /// outcome. Extracted so both the clean-apply path and the
    /// "Apply anyway" confirmation button share the same code.
    /// Applies the profile and announces the outcome. Shared by the
    /// clean-apply path and the "Apply anyway" confirmation button.
    ///
    /// Deliberately on the main actor. This used to be wrapped in a
    /// `Task.detached` whose entire body was two `MainActor.run` calls, which
    /// moved no work off the UI actor and only made readers believe it had.
    /// The cost here is `CGCompleteDisplayConfiguration`, and moving that off
    /// the main actor buys nothing observable — the desktop is blanked for the
    /// duration either way — while needing `@unchecked Sendable` holes for
    /// `CGDisplayMode`. Measured in the 2026-08-01 audit: scoring three
    /// displays against a real 60-mode list takes 86 µs.
    private func commitApply(_ profile: Profile) {
        let live = displays.liveSnapshot()
        let result = profiles.applyDetailed(
            profile,
            displays: live,
            revert: displays.revert
        )
        if result.didChangeAnything {
            displays.endPendingConfirmation()
        }
        // A profile that moved the main display keeps the popover open, so the
        // refresh that follows can show what changed. See `DisplayStore`.
        if result.mainChange?.didChange == true {
            displays.expectOwnMainChange()
        }
        announceOutcome(result)
    }

    // MARK: - Confirmation panels
    //
    // The panels themselves live in ProfileConfirmationPanels.swift. What
    // stays here is the wiring: which profile, and what the buttons do.

    @ViewBuilder
    private var confirmApplyPanel: some View {
        if case .confirmingApply(let state) = mode {
            ProfileApplyConfirmation(
                profileName: state.profileName,
                preview: state.preview,
                classification: state.classification,
                apply: {
                    if let p = profiles.profiles.first(where: { $0.id == state.profileID }) {
                        commitApply(p)
                    }
                    mode = .idle
                },
                cancel: { mode = .idle }
            )
        }
    }

    @ViewBuilder
    private var confirmDeletePanel: some View {
        if case .confirmingDelete(let id, let name) = mode {
            ProfileDeleteConfirmation(
                profileName: name,
                delete: {
                    if let profile = profiles.profiles.first(where: { $0.id == id }) {
                        guard profiles.delete(profile) == .saved else { return }
                        announce("Deleted '\(name)'", tone: .info)
                    }
                    mode = .idle
                },
                cancel: { mode = .idle }
            )
        }
    }

    // MARK: - Save form
    //
    // The form lives in ProfileSaveForm.swift and owns its own state through
    // one binding; what stays here is where that state comes from and what
    // Save does with it.

    @ViewBuilder
    private var saveForm: some View {
        if case .saving = mode {
            ProfileSaveForm(
                state: saveFormState,
                save: commitSave,
                cancel: { mode = .idle }
            )
        }
    }

    /// A binding into the `Mode` enum's associated value. One of these
    /// replaced five per-field bindings that each re-found their display.
    private var saveFormState: Binding<SaveFormState> {
        Binding(
            get: {
                if case .saving(let s) = mode { return s }
                return SaveFormState()
            },
            set: { mode = .saving($0) }
        )
    }

    // MARK: - Rename form

    @ViewBuilder
    private var renameForm: some View {
        if case .renaming(let id, _) = mode {
            VStack(alignment: .leading, spacing: 4) {
                Text("Rename profile")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    TextField("Profile name", text: bindingForRenameText)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .focused($nameFieldFocused)
                        .onSubmit { commitRename(id: id) }
                    Button("Rename") { commitRename(id: id) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(currentRenameText.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Cancel") { mode = .idle }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .keyboardShortcut(.cancelAction)
                }
            }
            .padding(.horizontal, Design.Spacing.l)
            .onAppear { nameFieldFocused = true }
        }
    }

    private var currentRenameText: String {
        if case .renaming(_, let n) = mode { return n }
        return ""
    }

    // MARK: - Bindings

    private var bindingForRenameText: Binding<String> {
        Binding(
            get: { currentRenameText },
            set: { newValue in
                if case .renaming(let id, _) = mode {
                    mode = .renaming(profileID: id, newName: newValue)
                }
            }
        )
    }

    // MARK: - Edit form
    //
    // The form lives in ProfileEditForm.swift. What stays here is where its
    // state is built from a saved profile, and what Save does with it.

    @ViewBuilder
    private var editForm: some View {
        if case .editing = mode {
            ProfileEditForm(
                state: editFormState,
                save: commitEdit,
                cancel: { mode = .idle }
            )
        }
    }

    /// A binding into the `Mode` enum's associated value. Replaced six
    /// per-field bindings that each re-found their row by id.
    private var editFormState: Binding<EditFormState> {
        Binding(
            get: {
                if case .editing(let s) = mode { return s }
                return EditFormState(profileID: UUID(), name: "", entries: [])
            },
            set: { mode = .editing($0) }
        )
    }

    private func buildInitialEditState(for profile: Profile) -> EditFormState {
        let entries: [EntryEdit] = profile.entries.map { e -> EntryEdit in
            let isBuiltIn: Bool = {
                if case .builtIn = e.matcher { return true }
                return false
            }()
            let kind: MatcherKind = {
                if case .anyExternal = e.matcher { return .anyExternal }
                return .specific
            }()
            let (vendor, model, serial): (UInt32, UInt32, UInt32) = {
                switch e.matcher {
                case let .edid(v, m, s): return (v, m, s)
                case let .builtIn(v, m, s): return (v, m, s)
                case .anyExternal: return (0, 0, 0)
                }
            }()
            // Find the live displays the matcher binds to so we can populate
            // the mode picker. .specific and .builtIn bind to exactly one
            // monitor (or none if unplugged). .anyExternal binds to *every*
            // connected external — we union all their mode lists so the user
            // sees every resolution any connected external can do.
            //
            // Union (not intersection) reflects how applyDetailed actually
            // behaves: it picks the closest available mode per monitor via
            // bestMatch() scoring. So a user saving 2560×1440 for "any
            // external" on a setup with both a 4K and a 1080p monitor will
            // get 2560×1440 on the 4K monitor and a fallback to 1920×1080
            // on the 1080p one — exactly what they expect.
            let boundDisplays: [DisplayInfo] = displays.displays.filter { d in
                switch e.matcher {
                case .anyExternal: return CGDisplayIsBuiltin(d.id) == 0
                case .builtIn: return CGDisplayIsBuiltin(d.id) != 0
                case let .edid(v, m, s):
                    return CGDisplayVendorNumber(d.id) == v
                        && CGDisplayModelNumber(d.id) == m
                        && CGDisplaySerialNumber(d.id) == s
                }
            }
            // Dedup by (size, refresh, HiDPI, refresh kind) so the picker
            // doesn't show the same resolution twice when multiple monitors
            // support it, but keeps a VRR twin next to its fixed rate.
            var seen: Set<LiveMode> = []
            var live: [LiveMode] = []
            for d in boundDisplays {
                for m in d.modes {
                    let mode = LiveMode(
                        pointWidth: m.width,
                        pointHeight: m.height,
                        refreshHz: m.refreshHz,
                        isHiDPI: m.isHiDPI,
                        isVariable: d.isVariable(m)
                    )
                    if seen.insert(mode).inserted { live.append(mode) }
                }
            }
            return EntryEdit(
                id: UUID(),
                matcherKind: kind,
                isBuiltIn: isBuiltIn,
                vendor: vendor,
                model: model,
                serial: serial,
                displayName: e.displayName,
                pointWidth: e.pointWidth,
                pointHeight: e.pointHeight,
                refreshHz: e.refreshHz,
                isHiDPI: e.isHiDPI,
                isIncluded: true,
                availableModes: live,
                isVariableRefresh: e.isVariableRefresh
            )
        }
        var state = EditFormState(profileID: profile.id, name: profile.name, entries: entries)
        // Preselect the row that would save the same matcher the profile
        // already stores. A hand-edited mainDisplay matching no row shows as
        // "Don't change" and is dropped on save — the edit form owns the field.
        state.mainRowID = entries.first(where: { profile.mainDisplay == rowMatcher($0) })?.id
        state.hotkey = profile.hotkey
        return state
    }

    private func commitEdit() {
        guard case .editing(let s) = mode else { return }
        let trimmed = s.name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        guard let profile = profiles.profiles.first(where: { $0.id == s.profileID }) else {
            mode = .idle
            return
        }
        let kept = s.entries.filter(\.isIncluded)
        guard !kept.isEmpty else { return }

        // Name first. `replaceEntries` writes to disk, so a name the store will
        // refuse has to be caught before the entries are committed — otherwise
        // the user gets half a save and an error explaining the other half.
        guard !profiles.nameIsTaken(trimmed, excluding: s.profileID) else {
            announce("A profile named '\(trimmed)' already exists. Pick another name.", tone: .problem)
            return
        }

        let newEntries: [Profile.Entry] = kept.map { e in
            let matcher = rowMatcher(e)
            return Profile.Entry(
                matcher: matcher,
                displayName: e.displayName,
                pointWidth: e.pointWidth,
                pointHeight: e.pointHeight,
                refreshHz: e.refreshHz,
                isHiDPI: e.isHiDPI,
                isVariableRefresh: e.isVariableRefresh
            )
        }
        // Replace entries first so the multiple-anyExternal guard fires
        // before we rename. If save is rejected, surface the reason and
        // keep the user in the form so they can fix the conflict.
        switch profiles.replaceEntries(profile, with: newEntries) {
        // Re-fetch after replaceEntries: `profile` was captured before it and
        // still carries the old entries — updating with it would silently undo
        // the entry edits that replaceEntries just saved.
        case .saved, .savedWithMissingDisplays:
            if var fresh = profiles.profiles.first(where: { $0.id == s.profileID }) {
                fresh.name = trimmed
                fresh.mainDisplay = kept.first(where: { $0.id == s.mainRowID }).map(rowMatcher)
                fresh.hotkey = s.hotkey
                guard profiles.update(fresh) == .saved else {
                    // The entries are already saved; the name, main pick and
                    // shortcut did not land. Say so rather than claim an update.
                    announce("Entries saved, but the name could not be changed.", tone: .problem)
                    return
                }
                announce("Updated '\(trimmed)'", tone: .info)
                mode = .idle
            } else {
                // replaceEntries just saved, but the profile vanished before
                // the re-fetch — unreachable in practice, but the prior code
                // announced success here regardless.
                announce("Could not update the profile. It no longer exists.", tone: .problem)
                mode = .idle
            }
        case .failedToSave:
            return
        case .rejectedMultipleAnyExternal:
            announce("Only one entry can match 'any external monitor'. Remove or lock the duplicates first.", tone: .problem)
        case .rejectedTooManyProfiles:
            announce("VibeRes keeps at most 200 profiles. Delete one to make room for a new one.", tone: .problem)
        case .rejectedEmpty:
            announce("Keep at least one entry to save the profile.", tone: .problem)
        case .rejectedDuplicateName(let name):
            announce("A profile named '\(name)' already exists. Pick another name.", tone: .problem)
        case .rejectedEmptyName:
            announce("Give the profile a name.", tone: .problem)
        case .rejectedNotFound:
            announce("Could not update the profile. It no longer exists.", tone: .problem)
            mode = .idle
        }
    }

    /// The matcher a row would save as — single source of truth for
    /// commitEdit and for preselecting the main-display picker.
    private func rowMatcher(_ e: EntryEdit) -> DisplayMatcher {
        switch e.matcherKind {
        case .anyExternal:
            return .anyExternal
        case .specific:
            return e.isBuiltIn
                ? .builtIn(vendor: e.vendor, model: e.model, serial: e.serial)
                : .edid(vendor: e.vendor, model: e.model, serial: e.serial)
        }
    }

    // MARK: - Commit

    private func commitSave() {
        guard case .saving(let s) = mode else { return }
        let trimmed = s.name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }

        var selection: [CGDirectDisplayID: ProfileMatchKind] = [:]
        for c in s.perDisplay where c.isIncluded {
            selection[c.displayID] = c.matchAnyExternal ? .anyExternal : .specific
        }
        guard !selection.isEmpty else { return }

        switch profiles.captureCurrent(
            name: trimmed,
            displays: displays.displays,
            selection: selection,
            mainSelection: s.perDisplay.first(where: { $0.isIncluded && $0.displayID == s.mainDisplayID })?.displayID
        ) {
        case .saved:
            mode = .idle
            warnIfDisplaysAreIndistinguishable(selection: selection)
        case .savedWithMissingDisplays(let count):
            mode = .idle
            announce(
                "Saved, but \(count) selected display(s) were disconnected before saving and are not in the profile.",
                tone: .fallback
            )
        case .failedToSave:
            return
        case .rejectedMultipleAnyExternal:
            announce("Only one display can be set to 'match any external monitor'. Lock the others to a specific monitor instead.", tone: .problem)
        case .rejectedTooManyProfiles:
            announce("VibeRes keeps at most 200 profiles. Delete one to make room for a new one.", tone: .problem)
        case .rejectedEmpty:
            announce("Pick at least one display to save.", tone: .problem)
        case .rejectedDuplicateName(let name):
            // Stay in the form: the name field is right there and is the only
            // thing that needs changing.
            announce("A profile named '\(name)' already exists. Pick another name.", tone: .problem)
        case .rejectedEmptyName:
            announce("Give the profile a name.", tone: .problem)
        case .rejectedNotFound:
            announce("Could not save the profile. It is no longer in the list.", tone: .problem)
        }
    }

    /// Whether the profile contains any .anyExternal matcher.
    private func isFlexible(_ profile: Profile) -> Bool {
        profile.entries.contains {
            if case .anyExternal = $0.matcher { return true }
            return false
        }
    }

    /// Says "Applied ..." for an auto-apply that is fresh and not yet
    /// announced in this open. Both the auto-apply and the popover-close
    /// handlers call it; see `AutoApplyAnnouncement`.
    private func announceFreshAutoApply() {
        guard let record = autoApplyAnnouncement.take(profiles.lastAutoApply, now: Date()) else { return }
        announce("Applied '\(record.profileName)' for the new display setup.", tone: .info)
    }

    /// Shows a note in the given tone; see `PopoverNote` for how long it stays.
    private func announce(_ key: LocalizedStringKey, tone: ApplyOutcomeNote.Tone) {
        show(.message(key), tone: tone)
    }

    private func show(_ body: NoteBody, tone: ApplyOutcomeNote.Tone) {
        var generation = 0
        changeNote { generation = $0.show(body, tone: tone) }
        guard let delay = tone.autoDismissDelay else { return }
        Task { @MainActor in
            try? await Task.sleep(for: delay)
            changeNote { $0.expire(generation) }
        }
    }

    /// Changes the note in one transaction for the whole popover, as `mode`
    /// does: the cards and the footer it moves are `RootView`'s, out of reach
    /// of an `.animation` here.
    private func changeNote(_ change: (inout PopoverNote<NoteBody>) -> Void) {
        var next = note
        change(&next)
        guard next != note else { return }
        withAnimation(Design.Motion.rows(arriving: next.current != nil, reduceMotion: reduceMotion)) {
            note = next
        }
    }

    /// Translates outcome list into a single coloured note shown under the pills.
    /// Priority: any problem > any fallback > applied success > all already-at-target.
    private func announceOutcome(_ result: ProfileStore.ProfileApplyResult) {
        // Aggregation lives in ApplyOutcomeNote so the precedence rules are
        // testable and the copy is localisable. See ApplyOutcomeNoteTests.
        guard let outcome = ApplyOutcomeNote.make(from: result.outcomes, mainChange: result.mainChange) else {
            changeNote { $0.dismiss() }
            return
        }
        show(.outcome(outcome), tone: outcome.tone)
    }

    private func commitRename(id: UUID) {
        guard case .renaming(_, let n) = mode else { return }
        let trimmed = n.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty,
              var profile = profiles.profiles.first(where: { $0.id == id }) else {
            mode = .idle
            return
        }
        profile.name = trimmed
        switch profiles.update(profile) {
        case .saved, .savedWithMissingDisplays:
            mode = .idle
        case .rejectedDuplicateName(let name):
            // Keep the user in the rename field — the fix is one keystroke away.
            announce("A profile named '\(name)' already exists. Pick another name.", tone: .problem)
        case .failedToSave:
            return
        case .rejectedEmptyName, .rejectedEmpty, .rejectedMultipleAnyExternal, .rejectedNotFound, .rejectedTooManyProfiles:
            announce("Could not rename the profile.", tone: .problem)
            mode = .idle
        }
    }
}
