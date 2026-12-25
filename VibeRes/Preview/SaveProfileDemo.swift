#if DEBUG
import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Development harness: renders the website's "Save profile" clip, the current
/// displays saved as a new profile from the popover. Debug builds only;
/// `scripts/demo-takes.sh` drives it and `scripts/website-media.sh` encodes
/// the MP4s.
///
/// The story: the pointer clicks "+ Save", the form takes the pills' place,
/// the name is typed over the suggested one, the pointer clicks Save, and the
/// new profile arrives as the active pill.
///
/// Built like `ProfileDemo`: the real `RootView` in an off-screen window the
/// harness owns, sampled through `NSHostingView.cacheDisplay` 30 times a
/// second while its animations play. The clicks and the keystrokes are events
/// sent to that window, so the form's own code runs (`buildInitialFormState`,
/// the name field's focus, `commitSave`, `ProfileStore.captureCurrent`). The
/// profiles live in a scratch directory; the displays are the ones this process
/// sees, read once and never changed. Nothing reaches WindowServer and no screen is
/// recorded, so the harness needs no Screen Recording permission.
@MainActor
enum SaveProfileDemo {
    static let environmentKey = "VIBERES_SAVE_PROFILE_DEMO"
    nonisolated(unsafe) private static var scratch: URL?
    nonisolated private static let encoder = DispatchQueue(label: "save-profile-demo.encode", qos: .utility, attributes: .concurrent)
    nonisolated private static let encoding = DispatchGroup()

    static var requestedOutput: URL? {
        guard let path = ProcessInfo.processInfo.environment[environmentKey], !path.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    nonisolated static let fps = 30.0
    /// The clip keeps the render's own size (900 px at 3x).
    /// `VIBERES_DEMO_SCALE` overrides it.
    static let renderScale = DemoScale.value(default: 3)
    /// The widest wait between two samples the clip may have. Wider, and the
    /// clip would show a stall the app does not have.
    nonisolated static let sampleGap = 1.5 / fps
    static let maxTakes = 24

    // MARK: Run

    static func run(into output: URL) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        VibeResApp.installDisplayNamer()

        let preferences = Preferences()
        guard !preferences.livePreviewEnabled else {
            fail("pass -VibeRes.LivePreviewEnabled NO: live preview would capture the real desktop")
        }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            fail("Reduce Motion is on, so the popover would play its reduced variant; turn it off for the take")
        }

        let real = DisplayManager.snapshot()
        guard let main = real.first(where: \.isMain) ?? real.first else { fail("no active display") }
        let world = DemoDisplays(real)

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("VibeResSaveProfileDemo-\(UUID().uuidString)", isDirectory: true)
        scratch = root

        // A capture of the popover while the form fades in or out takes
        // longer than a frame (up to 200 ms at 3x here, 400 ms on an older
        // Intel Mac), and the app does not wait for it. So the same scripted
        // take is played again until the captures together leave no gap
        // wider than `sampleGap`: each later take holds its captures back
        // so that one lands in the middle of every gap still open. Every
        // sample is the real popover at the moment it was taken; the takes
        // are interchangeable because each one's clicks and keys land and
        // take effect on their scheduled time and the form is in place when
        // it should be, and the app's animations run on the clock from
        // there. On a busy Mac a take can fall behind that: it ends there,
        // what it recorded before still counts, and the next one records the
        // rest.
        var takes: [Take] = []
        func makeTake(_ scheme: ColorScheme, _ name: String) -> Take {
            world.reset()
            // A fresh catalog per take: the last take saved its profile.
            let catalog = root.appendingPathComponent(name, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: catalog, withIntermediateDirectories: true)
            } catch {
                fail("\(error)")
            }
            seed(ProfileStore(directory: catalog), main: main)
            let take = Take(scheme: scheme, world: world, catalog: catalog,
                            samples: catalog.appendingPathComponent("samples", isDirectory: true),
                            preferences: preferences)
            takes.append(take)
            return take
        }
        for scheme in [ColorScheme.light, .dark] {
            let name = scheme == .dark ? "dark" : "light"
            let buttons = makeTake(scheme, "\(name)-rehearsal").rehearse()
            var samples: [Sample] = []
            var coverage = Coverage()
            while !coverage.gaps.isEmpty && coverage.cuts.count < maxTakes {
                let take = makeTake(scheme, "\(name)-\(coverage.cuts.count + 1)")
                let recording = take.record(targets: coverage.targets, buttons: buttons)
                samples += recording.samples
                coverage.add(recording.samples.map(\.time), cutAt: recording.cutAt)
            }
            print(String(format: "%@: %d takes (%d cut short), %d samples, widest gap %.0f ms", name, coverage.cuts.count,
                         coverage.cuts.compactMap(\.self).count, samples.count, 1000 * coverage.widestWait))
            if let shortfall = coverage.shortfall { fail(shortfall) }
            let dir = output.appendingPathComponent("frames-\(name)", isDirectory: true)
            compose(samples.sorted { $0.time < $1.time }, buttons: buttons, scheme: scheme, into: dir)
            print("wrote \(dir.path)")
        }
        removeScratch()
        withExtendedLifetime(takes) { exit(0) }
    }

    /// How much of the clip the takes have recorded, and what the next one is
    /// for. Pure, so it can be tested without a take.
    nonisolated struct Coverage {
        struct Wait {
            let start: Double
            let end: Double
            /// Without the moments after a click that no take samples: hardly
            /// anything has changed in them yet.
            var width: Double {
                let still = Script.clicks.filter { start <= $0 && $0 < end }.map { min(end - $0, ClickWatch.deadline(after: $0)) }
                return end - start - still.reduce(0, +)
            }
        }

        /// When the samples that count were taken, sorted.
        private(set) var times: [Double] = []
        /// One entry per take: from when it did not count, nil for a take
        /// that kept the script's time to the end.
        private(set) var cuts: [Double?] = []

        mutating func add(_ samples: [Double], cutAt: Double?) {
            times = (times + samples).sorted()
            cuts.append(cutAt)
        }

        /// Between two samples, from the clip's start and to its end.
        private var waits: [Wait] {
            let bounds = [0] + times + [Script.length]
            return zip(bounds, bounds.dropFirst()).map { Wait(start: $0, end: $1) }
        }

        var widestWait: Double { waits.map(\.width).max() ?? 0 }

        /// The waits the clip cannot have.
        var gaps: [Wait] { waits.filter { $0.width > sampleGap } }

        /// The moments the next take holds its captures back for, one in the
        /// middle of each gap. A capture in a fade can take longer than the
        /// gap it left, so the take starts none for a quarter of a second
        /// before. A gap wider than half a second was not left by a slow
        /// capture but by a take that was cut short: holding back would only
        /// halve it, so the next take samples it like the rest of the clip.
        var targets: [(time: Double, reach: Double)] {
            gaps.filter { $0.width <= 0.5 }
                .map { (time: ($0.start + $0.end) / 2, reach: max($0.width, 0.25)) }
        }

        /// What to tell whoever runs the script when the takes do not cover
        /// the clip, nil when they do.
        var shortfall: String? {
            guard !gaps.isEmpty else { return nil }
            let left = String(format: "%d takes still leave a %.0f ms gap in the clip", cuts.count, 1000 * widestWait)
            let cut = cuts.compactMap(\.self)
            guard !cut.isEmpty else { return left }
            let beforeForm = cut.count(where: { $0 <= Script.addRelease })
            var reasons: [String] = []
            if beforeForm > 0 {
                reasons.append("in \(beforeForm) the save form had not appeared in time")
            }
            if beforeForm < cut.count {
                reasons.append("in \(cut.count - beforeForm) a later click or key took effect late")
            }
            return "\(left): \(reasons.joined(separator: ", ")). This usually means the Mac is too busy; let other work finish and record again"
        }
    }

    /// Follows the turns of the main run loop after a click that opens or
    /// closes the form, until the click's animation is sure to run. SwiftUI
    /// starts it a turn or two after it has handled the click, which was
    /// measured to take 8 to 46 ms. Whatever holds the loop up before that, a
    /// capture too, makes the animation start later than in the other
    /// takes, and the clip, made of all of them, jumps back. Once the
    /// animation runs, a hold-up no longer shifts it.
    nonisolated struct ClickWatch {
        enum State { case waiting, running, late }

        /// Turns closer together than this are free: the take's ticker turns
        /// the loop every 2 ms.
        static let freeTurn = 0.005
        /// This many free turns in a row and the animation runs. Up to three
        /// come before SwiftUI begins to handle the click.
        static let freeTurns = 5
        /// The animation has to run by this long after the click was due. One
        /// limit for all hold-ups together, so that short ones cannot add up.
        /// The same delay shifts the opening's animation less than the
        /// closing's, so the opening has the later limit. Measured with clicks
        /// held up on purpose, up to its limit each starts at most about 14 ms
        /// late, under half a frame of the clip. Neither has room to spare:
        /// the opening was 21 ms late at 61 ms, the closing 33 ms at 57 ms.
        static func deadline(after click: Double) -> Double {
            click == Script.saveRelease ? 0.045 : 0.057
        }

        let click: Double
        private var lastTurn: Double
        private var free = 0

        init(click: Double) {
            self.click = click
            lastTurn = click
        }

        mutating func turn(at time: Double) -> State {
            guard time <= click + Self.deadline(after: click) else { return .late }
            free = time - lastTurn < Self.freeTurn ? free + 1 : 0
            lastTurn = time
            return free < Self.freeTurns ? .waiting : .running
        }
    }

    /// Runs `body` with this thread ahead of every program's ordinary work.
    /// A recorder started by a script is not the front app, so its main thread
    /// ranks with compilers and exports and waits its turn among them: on a
    /// busy Mac 10 ms of work was measured to take up to 51 ms, and at most
    /// 14 ms with real-time scheduling. The user-interactive class hardly
    /// helped. Only for the take: composing the frames afterwards would keep
    /// others waiting.
    nonisolated static func aheadOfOtherWork(_ body: () -> Void) {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        func ticks(milliseconds: Double) -> UInt32 {
            UInt32(milliseconds * 1_000_000 * Double(timebase.denom) / Double(timebase.numer))
        }
        let thread = pthread_mach_thread_np(pthread_self())
        // About what handling a click takes, to be done within twice that.
        var policy = thread_time_constraint_policy_data_t(
            period: 0, computation: ticks(milliseconds: 20), constraint: ticks(milliseconds: 40), preemptible: 1
        )
        let words = MemoryLayout.size(ofValue: policy) / MemoryLayout<integer_t>.size
        let raised = withUnsafeMutablePointer(to: &policy) {
            $0.withMemoryRebound(to: integer_t.self, capacity: words) {
                thread_policy_set(thread, thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, mach_msg_type_number_t(words))
            }
        }
        if raised != KERN_SUCCESS {
            print("could not put the recording ahead of other programs' work (\(raised)); on a busy Mac it may need more takes")
        }
        body()
        // The standard policy takes no parameters.
        var none: integer_t = 0
        thread_policy_set(thread, thread_policy_flavor_t(THREAD_STANDARD_POLICY), &none, 0)
    }

    /// Two invented profiles on the main display, neither of them the current
    /// state, so the profile the clip saves is the one that becomes active.
    private static func seed(_ store: ProfileStore, main: DisplayInfo) {
        let names = localizedNames
        let others = otherSizes(on: main)
        guard others.count >= 2 else { fail("\(main.name) needs two other sizes for the seeded profiles") }
        for (index, group) in others.prefix(2).enumerated() {
            let profile = Profile(name: names.seeded[index], entries: [
                Profile.Entry(matcher: matcher(for: main.id), displayName: main.name,
                              pointWidth: group.pointWidth, pointHeight: group.pointHeight,
                              refreshHz: group.modesByRefresh.last?.hz, isHiDPI: group.isHiDPI),
            ])
            guard case .saved = store.add(profile) else { fail("could not save the demo profile \(profile.name)") }
        }
    }

    private static func matcher(for id: CGDirectDisplayID) -> DisplayMatcher {
        let identity = DisplayIdentity.capture(id)
        return CGDisplayIsBuiltin(id) != 0
            ? .builtIn(vendor: identity.vendor, model: identity.model, serial: identity.serial)
            : .edid(vendor: identity.vendor, model: identity.model, serial: identity.serial)
    }

    /// The display's other sizes, nearest to the current one first: one
    /// larger, then one smaller where both exist.
    private static func otherSizes(on display: DisplayInfo) -> [ResolutionGroup] {
        let list = display.groups
        guard let current = list.firstIndex(where: { group in
            group.modesByRefresh.contains { $0.mode.ioDisplayModeID == display.currentMode?.ioDisplayModeID }
        }) else { return [] }
        return list.indices
            .filter { $0 != current }
            .sorted { (abs($0 - current), $0) < (abs($1 - current), $1) }
            .map { list[$0] }
    }

    /// The names `ProfileDemo` uses, so the clips read as one catalog: the
    /// typed one is the profile that loop starts from.
    static var localizedNames: (typed: String, seeded: [String]) {
        switch Bundle.main.preferredLocalizations.first {
        case "sk": return ("Práca", ["Prezentácia", "Kód"])
        case "de": return ("Arbeit", ["Präsentation", "Code"])
        default: return ("Desk", ["Presentation", "Code"])
        }
    }

    nonisolated fileprivate static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("save-profile-demo: \(message)\n".utf8))
        if Thread.isMainThread { _ = encoding.wait(timeout: .now() + 5) }
        removeScratch()
        exit(1)
    }

    nonisolated private static func removeScratch() {
        if let scratch { try? FileManager.default.removeItem(at: scratch) }
    }

    // MARK: Script

    /// The clip's timeline, in seconds. Pure, so the beats can be tested.
    nonisolated struct Script: Sendable {
        /// The clip's length: the new pill holds for a while before the loop
        /// cuts back to the start.
        static let length = 7.0
        /// The pointer moves from where the last clip left it to "+ Save".
        static let toAdd = 0.40...1.05
        static let addPress = 1.25
        static let addRelease = 1.40
        /// The form has settled: the harness checks that it is in place.
        static let locate = 2.00
        /// One keystroke each.
        static let keys: [Double] = [2.15, 2.31, 2.47, 2.63, 2.79, 2.95]
        /// The name is typed; the field ends editing, as it would when focus
        /// leaves it. The harness's window is never the key window (an app
        /// launched in the background is not activated), and there a form
        /// whose name field is still being edited is never removed: its
        /// fade-out never finishes and the pill strip never returns. Ending
        /// the edit first is the harness standing in for the key window.
        static let endEditing = 3.05
        /// The pointer moves from "+ Save" to the form's Save button.
        static let toSave = 3.10...3.75
        static let savePress = 3.95
        static let saveRelease = 4.10
        /// The clicks that open and close the form.
        static let clicks = [addRelease, saveRelease]

        /// Where the pointer is: it starts and ends on the form's Save button
        /// (`save`), so it does not jump when the loop starts again.
        static func pointer(at t: Double, add: CGPoint, save: CGPoint) -> CGPoint {
            if t < toSave.lowerBound {
                return mix(save, add, ease(progress(t, toAdd)))
            }
            return mix(add, save, ease(progress(t, toSave)))
        }

        /// The pointer shrinks a touch while the button is down.
        static func pointerScale(at t: Double) -> Double {
            for (down, up) in [(addPress, addRelease), (savePress, saveRelease)] where t >= down && t < up {
                return 1 - 0.1 * sin(.pi * (t - down) / (up - down))
            }
            return 1
        }

        private static func mix(_ a: CGPoint, _ b: CGPoint, _ u: Double) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * u, y: a.y + (b.y - a.y) * u)
        }

        private static func progress(_ t: Double, _ r: ClosedRange<Double>) -> Double {
            min(1, max(0, (t - r.lowerBound) / (r.upperBound - r.lowerBound)))
        }

        private static func ease(_ u: Double) -> Double {
            u < 0.5 ? 4 * u * u * u : 1 - pow(-2 * u + 2, 3) / 2
        }
    }

    // MARK: Take

    struct Sample {
        let time: Double
        let url: URL
    }

    /// Where the pointer clicks, in popover points from the top left.
    struct Buttons: Equatable {
        /// "+ Save" in the pill strip.
        let add: CGPoint
        /// Save in the form.
        let save: CGPoint
    }

    struct Recording {
        /// Taken while the take kept the script's time.
        let samples: [Sample]
        /// From when it did not, nil when it was played to the end.
        let cutAt: Double?
    }

    @MainActor
    private final class Take {
        let scheme: ColorScheme
        let world: DemoDisplays
        let displays = DisplayStore()
        let profiles: ProfileStore
        let window: NSWindow
        let hosting: NSHostingView<AnyView>
        let samplesDir: URL
        var start: TimeInterval = 0
        var now: Double { ProcessInfo.processInfo.systemUptime - start }
        /// When the scripted clicks and keys still to be sent are due.
        private var events: [Double] = []
        /// Set when this take falls behind the script: from then on its
        /// samples do not count. No event is sent any more either, because
        /// the popover is not in the state the script expects.
        private var cutAt: Double?
        /// Where the mouse button went down, nil once it is up again.
        private var pressed: CGPoint?
        /// Set from a click that opens or closes the form until its animation
        /// runs. No capture starts meanwhile.
        private var watch: ClickWatch?
        /// When the captures started and how long they took. A capture does
        /// not start when it would still run as an event comes due, so the
        /// event is not held up behind it. What a capture costs changes
        /// within a quarter of a second (the form's fades), so only the
        /// captures that recent count.
        private var costs: [(start: Double, cost: Double)] = []
        private func eventGuard(at t: Double) -> Double {
            let recent = costs.filter { $0.start > t - 0.25 }.map(\.cost)
            return 1.3 * (recent.max() ?? 0.04) + 0.003
        }

        init(scheme: ColorScheme, world: DemoDisplays, catalog: URL, samples: URL, preferences: Preferences) {
            self.scheme = scheme
            self.world = world
            self.samplesDir = samples
            profiles = ProfileStore(directory: catalog)
            let updater = makeUpdaterController()
            let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            let canvas = CGSize(width: Design.Layout.popoverWidth, height: Design.Layout.popoverMaxHeight)
            hosting = NSHostingView(rootView: AnyView(
                RootView(path: .constant(NavigationPath()))
                    .environment(displays)
                    .environment(profiles)
                    .environment(preferences)
                    .environment(\.updater, updater)
                    .environment(updater.updateStatus)
                    .frame(width: Design.Layout.popoverWidth)
                    .frame(maxHeight: Design.Layout.popoverMaxHeight)
                    .fixedSize(horizontal: false, vertical: true)
                    .background(scheme == .dark
                                ? Color(red: 0.16, green: 0.16, blue: 0.17)
                                : Color(red: 0.95, green: 0.95, blue: 0.96))
                    .environment(\.colorScheme, scheme)
                    .frame(width: canvas.width, height: canvas.height, alignment: .top)
            ))
            hosting.appearance = appearance
            hosting.sizingOptions = []
            // Key, so the name field takes focus and the keystrokes reach
            // its field editor.
            window = DemoRenderWindow(size: canvas, renderScale: SaveProfileDemo.renderScale, acceptsKey: true)
            window.appearance = appearance
            window.isReleasedWhenClosed = false
            window.backgroundColor = .clear
            window.isOpaque = false
            window.contentView = hosting
            rig()
        }

        /// Every path that could reach the displays ends the process: saving
        /// a profile reads the displays and changes none of them.
        private func rig() {
            let world = world, displays = displays
            displays.demoSnapshot = { world.snapshot() }
            displays.applyMode = { _, _, _ in SaveProfileDemo.fail("the demo tried to apply a display mode") }
            displays.applyOrigins = { _, _ in SaveProfileDemo.fail("the demo tried to rearrange the displays") }
            displays.dismissStalePopoverOverride = {
                SaveProfileDemo.fail("the app would close the popover here")
            }
            let window = window
            displays.popoverIsOpenOverride = { window.isVisible }
            displays.refresh()
            profiles.applyBatch = { _, _ in SaveProfileDemo.fail("the demo tried to apply a profile") }
            profiles.applyOrigins = { _, _ in SaveProfileDemo.fail("the demo tried to rearrange the displays") }
            profiles.liveArrangement = { world.arrangement }
            profiles.isInMirrorSet = { _ in false }
        }

        private func show() {
            window.makeKeyAndOrderFront(nil)
            for _ in 0..<4 { turnRunLoop(for: 0.2) }
        }

        private func turnRunLoop(for seconds: TimeInterval) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
            hosting.layoutSubtreeIfNeeded()
        }

        /// How long the rehearsal waits for a control before it gives up.
        private static let patience: TimeInterval = 60

        /// Where `find` sees a control once two looks in a row agree, or nil
        /// when it has not come to rest within `patience`.
        private func restingPoint(_ find: () -> CGPoint?) -> CGPoint? {
            let deadline = Date().addingTimeInterval(Self.patience)
            var last: CGPoint?
            while Date() < deadline {
                let point = find()
                if let point, point == last { return point }
                last = point
                turnRunLoop(for: 0.2)
            }
            return nil
        }

        /// Opens the form with nothing timed and nothing recorded, and reads
        /// where the buttons come to rest. A take can then tell a form that
        /// is not there yet from one that is, however busy this Mac is.
        func rehearse() -> Buttons {
            show()
            guard let add = restingPoint(addButtonPoint) else { SaveProfileDemo.fail("could not find + Save") }
            click(.leftMouseDown, at: add)
            turnRunLoop(for: Script.addRelease - Script.addPress)
            click(.leftMouseUp, at: add)
            guard let save = restingPoint(saveButtonPoint) else {
                SaveProfileDemo.fail("the save form had not appeared \(Int(Self.patience)) s after the click on + Save")
            }
            window.orderOut(nil)
            return Buttons(add: add, save: save)
        }

        /// Plays the take, to the end or until it falls behind the script.
        /// Around each target it starts no capture within `reach` before it,
        /// so one starts right at it.
        func record(targets: [(time: Double, reach: Double)], buttons: Buttons) -> Recording {
            try? FileManager.default.createDirectory(at: samplesDir, withIntermediateDirectories: true)
            show()
            guard profiles.profiles.count == 2,
                  !profiles.profiles.contains(where: { profiles.isCurrentState($0, displays: displays.displays) })
            else { SaveProfileDemo.fail("the seeded profiles must not match the displays as they are") }
            guard restingPoint(addButtonPoint) == buttons.add else {
                SaveProfileDemo.fail("+ Save is not where the rehearsal found it")
            }

            let typed = SaveProfileDemo.localizedNames.typed
            let frameCount = Int((Script.length * SaveProfileDemo.fps).rounded())
            var samples: [Sample] = []
            var nextFrame = 0
            var done = false

            start = ProcessInfo.processInfo.systemUptime
            schedule(at: Script.addPress) { $0.click(.leftMouseDown, at: buttons.add) }
            schedule(at: Script.addRelease) {
                $0.click(.leftMouseUp, at: buttons.add)
                $0.watch = ClickWatch(click: Script.addRelease)
            }
            // A late look still tells whether the form is in place, so it is
            // not held to its time.
            timer(at: Script.locate) {
                if $0.saveButtonPoint() != buttons.save { $0.cutAt = Script.addRelease }
            }
            for (index, character) in typed.enumerated() where index < Script.keys.count {
                schedule(at: Script.keys[index]) { $0.press(character) }
            }
            schedule(at: Script.savePress) { $0.click(.leftMouseDown, at: buttons.save) }
            schedule(at: Script.saveRelease) {
                $0.click(.leftMouseUp, at: buttons.save)
                $0.watch = ClickWatch(click: Script.saveRelease)
            }
            // Typing done, the name field ends editing. See `Script.endEditing`.
            schedule(at: Script.endEditing) { _ = $0.window.makeFirstResponder(nil) }

            // A capture of the form arriving or leaving takes about two
            // frames, so those stretches are sampled at what the capture
            // allows. Each sample keeps the time it was really taken, and
            // `compose` shows every frame the latest sample by then, as a
            // screen recording that dropped frames would.
            var pending = targets.sorted { $0.time < $1.time }
            let ticker = Timer(timeInterval: 1.0 / 480, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !done, self.cutAt == nil else { return }
                    let t = self.now
                    switch self.watch?.turn(at: t) {
                    case .waiting: return
                    case .late:
                        self.cutAt = self.watch?.click
                        return
                    case .running, nil: self.watch = nil
                    }
                    pending.removeAll { $0.time <= t - 0.5 / SaveProfileDemo.fps }
                    let atTarget = pending.contains { $0.time <= t }
                    let due = Double(nextFrame) / SaveProfileDemo.fps
                    guard t >= due || atTarget else { return }
                    // A target is captured even if it holds up the next event,
                    // but not ahead of one that is due already: when the loop
                    // wakes late, this timer can fire before the event's, and
                    // the capture would cost the take.
                    if self.events.contains(where: { $0 <= t || !atTarget && $0 - t < self.eventGuard(at: t) }) { return }
                    if !atTarget, pending.contains(where: { $0.time > t && $0.time - t < $0.reach }) { return }
                    pending.removeAll { $0.time <= t }
                    let url = self.capture(to: self.samplesDir.appendingPathComponent(String(format: "sample_%04d.png", samples.count)))
                    samples.append(Sample(time: t, url: url))
                    self.costs.append((start: t, cost: self.now - t))
                    // The next frame due after this one, skipping any it ran past.
                    nextFrame = Int((self.now * SaveProfileDemo.fps).rounded(.down)) + 1
                    if nextFrame >= frameCount { done = true }
                }
            }
            RunLoop.main.add(ticker, forMode: .common)
            SaveProfileDemo.aheadOfOtherWork {
                while !done && cutAt == nil {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                }
            }
            ticker.invalidate()
            // Cut short between a press and its release: without the release
            // no later take's click reaches a button, in any window.
            if let pressed { click(.leftMouseUp, at: pressed) }
            SaveProfileDemo.encoding.wait()
            window.orderOut(nil)

            if let problem = displays.lastError ?? profiles.lastError {
                SaveProfileDemo.fail("the popover showed a problem during the take: \(problem.englishDescription)")
            }
            if let cutAt {
                return Recording(samples: samples.filter { $0.time < cutAt }, cutAt: cutAt)
            }
            // The clip claims a profile was saved under the typed name and is
            // now the active one; the store has to agree.
            guard let saved = profiles.profiles.first(where: { $0.name == typed }), profiles.profiles.count == 3 else {
                SaveProfileDemo.fail("no profile named \(typed) after Save; the catalog has \(profiles.profiles.map(\.name))")
            }
            guard profiles.isCurrentState(saved, displays: displays.displays) else {
                SaveProfileDemo.fail("\(typed) was saved but does not match the displays")
            }
            return Recording(samples: samples, cutAt: nil)
        }

        /// Sends a click or a key, or cuts the take short when it is late.
        private func schedule(at time: Double, _ action: @escaping @MainActor (Take) -> Void) {
            events.append(time)
            timer(at: time) {
                $0.events.removeAll { $0 == time }
                guard $0.now - time <= 0.010 else {
                    $0.cutAt = time
                    return
                }
                action($0)
            }
        }

        private func timer(at time: Double, _ action: @escaping @MainActor (Take) -> Void) {
            let timer = Timer(fire: Date().addingTimeInterval(time - now), interval: 0, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.cutAt == nil else { return }
                    action(self)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
        }

        private func capture(to url: URL) -> URL {
            let rep = bitmap()
            guard let image = rep.cgImage else { SaveProfileDemo.fail("could not read a sample") }
            SaveProfileDemo.encoder.async(group: SaveProfileDemo.encoding) { writePNG(image, to: url) }
            return url
        }

        private func bitmap() -> NSBitmapImageRep {
            let size = hosting.bounds.size
            let scale = SaveProfileDemo.renderScale
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ) else { SaveProfileDemo.fail("could not allocate a bitmap") }
            rep.size = size
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            return rep
        }

        private func click(_ type: NSEvent.EventType, at point: CGPoint) {
            let inView = CGPoint(x: point.x, y: hosting.isFlipped ? point.y : hosting.bounds.height - point.y)
            let location = hosting.convert(inView, to: nil)
            guard let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseDown ? 1 : 0
            ) else { SaveProfileDemo.fail("could not make a mouse event") }
            window.sendEvent(event)
            pressed = type == .leftMouseDown ? point : nil
        }

        /// One keystroke to the window, which hands it to the focused name
        /// field. Over a selection, as the suggested name is on focus, the
        /// first one replaces it.
        private func press(_ character: Character) {
            let text = String(character)
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                guard let event = NSEvent.keyEvent(
                    with: kind, location: .zero,
                    modifierFlags: character.isUppercase ? [.shift] : [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: text, charactersIgnoringModifiers: text.lowercased(),
                    isARepeat: false, keyCode: 0
                ) else { SaveProfileDemo.fail("could not make a key event") }
                window.sendEvent(event)
            }
        }

        // MARK: Finding the controls

        /// SwiftUI builds no accessibility tree without a client attached, so
        /// the controls are found in a capture, as `ProfileDemo` finds pills.
        private struct Pixels {
            let rep: NSBitmapImageRep
            let data: UnsafeMutablePointer<UInt8>
            var width: Int { rep.pixelsWide }
            var height: Int { rep.pixelsHigh }

            init(_ rep: NSBitmapImageRep) {
                guard let data = rep.bitmapData else { SaveProfileDemo.fail("could not read the popover") }
                self.rep = rep
                self.data = data
            }

            func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
                let i = y * rep.bytesPerRow + x * 4
                return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
            }

            func differs(_ x: Int, _ y: Int) -> Bool {
                let p = rgb(x, y), b = rgb(2, 2)
                return abs(p.0 - b.0) + abs(p.1 - b.1) + abs(p.2 - b.2) > 6
            }

            func runs(_ y: Int, minimum: Int) -> [ClosedRange<Int>] {
                var out: [ClosedRange<Int>] = []
                var x = 0
                while x < width {
                    guard differs(x, y) else { x += 1; continue }
                    let begin = x
                    while x < width, differs(x, y) { x += 1 }
                    if x - begin >= minimum { out.append(begin...(x - 1)) }
                }
                return out
            }

            func rowIsBlank(_ y: Int, in columns: Range<Int>) -> Bool {
                !columns.contains { differs($0, y) }
            }
        }

        /// "+ Save" at the end of the pill strip: on the pills' row after the
        /// last pill, or alone on the next row when the strip wraps. Its
        /// dashed outline makes no solid run, so it is the drawn area there.
        private func addButtonPoint() -> CGPoint? {
            let px = Pixels(bitmap())
            let scale = SaveProfileDemo.renderScale
            let minimum = Int(30 * scale)
            var y = 0
            while y < px.height, px.runs(y, minimum: minimum).count < 2 { y += 1 }
            let top = y
            while y < px.height, px.runs(y, minimum: minimum).count >= 2 { y += 1 }
            let bottom = y - 1
            guard top < px.height, let lastPill = px.runs(min(top + Int(2 * scale), bottom), minimum: minimum).last else {
                return nil
            }
            let padding = Int(Design.Spacing.l * scale)
            // Same row, right of the last pill.
            let right = (lastPill.upperBound + Int(3 * scale))..<(px.width - padding / 2)
            var box = bounds(px, rows: top...bottom, columns: right)
            if box == nil {
                // The next band below the pills.
                var y = bottom + 1
                let columns = 0..<(px.width / 2)
                while y < px.height, px.rowIsBlank(y, in: columns) { y += 1 }
                let bandTop = y
                while y < px.height, !px.rowIsBlank(y, in: columns) { y += 1 }
                box = bounds(px, rows: bandTop...(y - 1), columns: columns)
            }
            guard let box, box.width > 30 * scale else { return nil }
            return CGPoint(x: box.maxX / scale - 14, y: box.midY / scale + 1)
        }

        /// The form's Save button. Off screen the window is never the active
        /// one, so the button is drawn in its inactive grey, not the accent
        /// (as in the screenshots); it is found by layout instead. Down a
        /// column just inside the right padding, the first filled control is
        /// the name field and the second the Cancel and Save row, where the
        /// rightmost button is Save. Nil until the form is there with its name
        /// field focused: before that the second one is a display card, much
        /// wider than a button, and keys would go nowhere.
        private func saveButtonPoint() -> CGPoint? {
            guard window.firstResponder is NSTextView else { return nil }
            let px = Pixels(bitmap())
            let scale = SaveProfileDemo.renderScale
            let column = px.width - Int((Design.Spacing.l + 6) * scale)
            var bands: [ClosedRange<Int>] = []
            var y = 0
            while y < px.height, bands.count < 2 {
                guard px.differs(column, y) else { y += 1; continue }
                let begin = y
                while y < px.height, px.differs(column, y) { y += 1 }
                // A control, not a hairline or a letter's stroke.
                if y - begin >= Int(14 * scale) { bands.append(begin...(y - 1)) }
            }
            guard bands.count == 2 else { return nil }
            let row = (bands[1].lowerBound + bands[1].upperBound) / 2
            var left = column, right = column
            while left > 0, px.differs(left - 1, row) { left -= 1 }
            while right < px.width - 1, px.differs(right + 1, row) { right += 1 }
            guard right - left > Int(30 * scale), right - left < Int(90 * scale) else { return nil }
            return CGPoint(x: CGFloat(left + right) / 2 / scale + 6, y: CGFloat(row) / scale + 4)
        }

        private func bounds(_ px: Pixels, rows: ClosedRange<Int>, columns: Range<Int>) -> CGRect? {
            guard !rows.isEmpty, !columns.isEmpty else { return nil }
            var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
            for y in rows where y < px.height {
                for x in columns where px.differs(x, y) {
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
            guard maxX >= 0 else { return nil }
            return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        }
    }

    // MARK: Compose

    /// The popover with the pointer over it, cropped to the tallest the
    /// popover gets during the clip.
    private static func compose(_ samples: [Sample], buttons: Buttons, scheme: ColorScheme, into dir: URL) {
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            fail("\(error)")
        }
        let images = samples.map { sample -> CGImage in
            guard let source = CGImageSourceCreateWithURL(sample.url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { fail("could not read \(sample.url.lastPathComponent)") }
            return image
        }
        let tallest = images.map(contentHeight).max() ?? 1
        let size = CGSize(width: Design.Layout.popoverWidth, height: (CGFloat(tallest) / renderScale).rounded(.up))
        let frameCount = Int((Script.length * fps).rounded())
        for frame in 0..<frameCount {
            let time = Double(frame) / fps
            // The latest sample taken by this frame's time; the pointer, which
            // is scenery, moves at the frame's own time.
            let index = samples.lastIndex(where: { $0.time <= time + 0.5 / fps }) ?? 0
            let sample = samples[index]
            guard let cropped = images[index].cropping(to: CGRect(x: 0, y: 0, width: images[index].width, height: tallest)) else {
                fail("could not crop \(sample.url.lastPathComponent)")
            }
            let view = SaveStage(
                popover: NSImage(cgImage: cropped, size: size),
                pointer: Script.pointer(at: time, add: buttons.add, save: buttons.save),
                pointerScale: Script.pointerScale(at: time),
                scheme: scheme,
                size: size
            )
            let renderer = ImageRenderer(content: view)
            renderer.scale = renderScale
            guard let image = renderer.cgImage else { fail("render failed") }
            writePNG(image, to: dir.appendingPathComponent(String(format: "frame_%04d.png", frame)))
        }
    }

    /// The popover's height in pixels: the opaque rows from the top.
    private static func contentHeight(_ image: CGImage) -> Int {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { fail("could not read a sample's pixels") }
        let x = width / 2
        var rows = 0
        while rows < height, pixels[(rows * width + x) * 4 + 3] > 0 { rows += 1 }
        return max(rows, 1)
    }

    nonisolated private static func writePNG(_ image: CGImage, to url: URL) {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            fail("could not write \(url.lastPathComponent)")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { fail("could not write \(url.lastPathComponent)") }
    }
}

/// The popover's content with the pointer on it: what the website's menu tour
/// shows in each tab.
private struct SaveStage: View {
    let popover: NSImage
    let pointer: CGPoint
    let pointerScale: Double
    let scheme: ColorScheme
    let size: CGSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Below a popover shorter than the tallest one: its own resting
            // colour, as in the take, not black or white.
            (scheme == .dark ? Color(red: 0.16, green: 0.16, blue: 0.17) : Color(red: 0.95, green: 0.95, blue: 0.96))
            Image(nsImage: popover)
                .interpolation(.high)
                .frame(width: size.width, height: size.height)
            DemoPointer(scale: pointerScale)
                .offset(x: pointer.x, y: pointer.y)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
        .environment(\.colorScheme, scheme)
    }
}
#endif
