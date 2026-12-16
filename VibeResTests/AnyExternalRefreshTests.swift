import Testing
@testable import VibeRes

/// An `.anyExternal` entry's saved refresh rate was measured on whichever
/// monitor happened to be attached when the profile was saved. Forcing it onto
/// a different external is how a 4K TV behind a USB-C→HDMI adapter got
/// switched to 60 Hz: CoreGraphics lists 60 Hz as valid, the link cannot carry
/// it, and the TV went dark. The external's own current rate, which macOS
/// remembers per display, is the ceiling instead.
@Suite("Refresh rate requested per display")
struct AnyExternalRefreshTests {
    private func entry(_ matcher: DisplayMatcher, hz: Int?) -> Profile.Entry {
        Profile.Entry(
            matcher: matcher,
            displayName: "Saved on another monitor",
            pointWidth: 1920,
            pointHeight: 1080,
            refreshHz: hz,
            isHiDPI: false
        )
    }

    private let specific = DisplayMatcher.edid(vendor: 1, model: 2, serial: 3)
    private let builtIn = DisplayMatcher.builtIn(vendor: 1, model: 2, serial: 3)

    @Test("Any external never asks for more than the display runs at now")
    func anyExternalCappedByCurrent() {
        #expect(entry(.anyExternal, hz: 60).requestedHz(currentHz: 30) == 30)
    }

    @Test("Any external keeps the saved rate when the display runs faster")
    func anyExternalKeepsLowerSaved() {
        #expect(entry(.anyExternal, hz: 60).requestedHz(currentHz: 144) == 60)
    }

    @Test("Any external falls back to whichever rate is known")
    func anyExternalPartialKnowledge() {
        #expect(entry(.anyExternal, hz: 60).requestedHz(currentHz: nil) == 60)
        #expect(entry(.anyExternal, hz: nil).requestedHz(currentHz: 30) == 30)
        #expect(entry(.anyExternal, hz: nil).requestedHz(currentHz: nil) == nil)
    }

    @Test("A monitor-locked entry keeps its saved rate", arguments: [
        DisplayMatcher.edid(vendor: 1, model: 2, serial: 3),
        DisplayMatcher.builtIn(vendor: 1, model: 2, serial: 3),
    ])
    func lockedEntriesUnchanged(matcher: DisplayMatcher) {
        // Saved on this very panel, so the rate is known to work on it.
        #expect(entry(matcher, hz: 60).requestedHz(currentHz: 30) == 60)
        #expect(entry(matcher, hz: nil).requestedHz(currentHz: 30) == nil)
    }

    /// The reported case: Samsung TV at 1920×1080 HiDPI 30 Hz, profile saved
    /// as 1920×1080 native 60 Hz on another monitor. Every rate below is one
    /// CoreGraphics really listed for that TV.
    @Test("The TV stays at 30 Hz instead of being pushed to 60 Hz")
    func samsungOverAdapter() {
        let modes: [StubDisplayMode] = [
            .native(width: 1920, height: 1080, hz: 60, id: 92),
            .hiDPI(width: 1920, height: 1080, hz: 60, id: 93),
            .native(width: 1920, height: 1080, hz: 50, id: 94),
            .native(width: 1920, height: 1080, hz: 30, id: 96),
            .hiDPI(width: 1920, height: 1080, hz: 30, id: 97),
            .native(width: 1920, height: 1080, hz: 24, id: 100),
        ]
        let hz = entry(.anyExternal, hz: 60).requestedHz(currentHz: 30)
        let picked = ModeScoring.bestMatch(
            in: modes,
            request: ModeScoring.Request(width: 1920, height: 1080, refreshHz: hz, preferHiDPI: false)
        )
        #expect(picked?.refreshHz == 30)
    }
}

/// PRD 4.5: an any-external entry's rate is a ceiling. Scoring weighs size
/// above rate, so the ceiling has to filter candidates; a penalty is not
/// enough. Modes are what CoreGraphics listed for a 30 Hz HDMI link.
@Suite("Any external ceiling applied to candidates")
@MainActor
struct AnyExternalCeilingTests {
    private func entry(_ matcher: DisplayMatcher = .anyExternal, hz: Int?, vrr: Bool = false,
                       width: Int = 1920, height: Int = 1080) -> Profile.Entry {
        Profile.Entry(matcher: matcher, displayName: "Saved elsewhere",
                      pointWidth: width, pointHeight: height, refreshHz: hz,
                      isHiDPI: false, isVariableRefresh: vrr)
    }

    private func pick(_ entry: Profile.Entry, _ modes: [StubDisplayMode], current: StubDisplayMode,
                      variable: Set<Int32> = []) -> StubDisplayMode? {
        let hz = entry.requestedHz(currentHz: current.refreshHz)
        return ProfileStore.bestMode(modes, current: current, entry: entry, refreshHz: hz,
                                     isVariable: { variable.contains($0.ioDisplayModeID) })
    }

    @Test("1280x720 at 30 Hz is chosen over 1920x1080 at 60 Hz under a 30 Hz limit")
    func slowerSizeBeatsFasterRate() {
        let current = StubDisplayMode.native(width: 1280, height: 720, hz: 30, id: 1)
        let modes = [current, .native(width: 1920, height: 1080, hz: 60, id: 2)]
        #expect(pick(entry(hz: 60), modes, current: current)?.ioDisplayModeID == 1)
    }

    @Test("A saved rate below the running one is the ceiling: 720p at 30 Hz beats 1080p at 60 Hz")
    func savedBelowRunning() {
        let current = StubDisplayMode.native(width: 1920, height: 1080, hz: 60, id: 1)
        let modes = [current, .native(width: 1280, height: 720, hz: 30, id: 2),
                     .native(width: 2560, height: 1440, hz: 60, id: 3)]
        #expect(pick(entry(hz: 30, width: 2560, height: 1440), modes, current: current)?.ioDisplayModeID == 2)
    }

    @Test("With the running rate unknown the saved rate is the ceiling")
    func savedRateBoundsWhenRunningUnknown() {
        let current = StubDisplayMode.native(width: 800, height: 600, hz: 0, id: 1)
        let modes = [current, .native(width: 1280, height: 720, hz: 30, id: 2),
                     .native(width: 1920, height: 1080, hz: 60, id: 3)]
        #expect(pick(entry(hz: 30), modes, current: current)?.ioDisplayModeID == 2)
    }

    @Test("With only faster modes of the saved size the display is skipped")
    func noSafeModeMeansNil() {
        let current = StubDisplayMode.native(width: 640, height: 480, hz: 30, id: 1)
        let modes = [StubDisplayMode.native(width: 1920, height: 1080, hz: 60, id: 2),
                     StubDisplayMode.native(width: 1920, height: 1080, hz: 50, id: 3)]
        #expect(pick(entry(hz: 60), modes, current: current) == nil)
    }

    @Test("A monitor-locked entry still takes its saved 60 Hz")
    func lockedEntryUnbounded() {
        let current = StubDisplayMode.native(width: 1280, height: 720, hz: 30, id: 1)
        let modes = [current, .native(width: 1920, height: 1080, hz: 60, id: 2)]
        for matcher in [DisplayMatcher.edid(vendor: 1, model: 2, serial: 3),
                        DisplayMatcher.builtIn(vendor: 1, model: 2, serial: 3)] {
            #expect(pick(entry(matcher, hz: 60), modes, current: current)?.ioDisplayModeID == 2)
        }
    }

    @Test("A mode with an unknown rate is not taken under a ceiling, the running one is")
    func unknownRateMode() {
        let unknown = StubDisplayMode.native(width: 1920, height: 1080, hz: 0, id: 2)
        let current = StubDisplayMode.native(width: 1280, height: 720, hz: 30, id: 1)
        #expect(pick(entry(hz: 60), [current, unknown], current: current)?.ioDisplayModeID == 1)
        // Running on an unknown rate: the saved 60 Hz is the known limit.
        let runningUnknown = StubDisplayMode.native(width: 1280, height: 720, hz: 0, id: 3)
        let fast = StubDisplayMode.native(width: 1920, height: 1080, hz: 60, id: 4)
        #expect(pick(entry(hz: 60), [runningUnknown, fast], current: runningUnknown)?.ioDisplayModeID == 4)
        #expect(pick(entry(hz: 60), [runningUnknown], current: runningUnknown)?.ioDisplayModeID == 3)
    }

    @Test("VRR: 160 Hz modes of the saved size are out under a 60 Hz ceiling, even though they are the closest size")
    func variableRefreshUnderCeiling() {
        let current = StubDisplayMode.native(width: 1920, height: 1080, hz: 60, id: 1)
        let modes = [current,
                     StubDisplayMode.native(width: 1920, height: 1080, hz: 60, id: 2),
                     StubDisplayMode.native(width: 2560, height: 1440, hz: 160, id: 3),
                     StubDisplayMode.native(width: 2560, height: 1440, hz: 160, id: 4)]
        let variable: Set<Int32> = [2, 4]
        let wanted = entry(hz: 160, vrr: true, width: 2560, height: 1440)
        let kept = ProfileStore.candidateModes(modes, current: current, entry: wanted)
        #expect(kept.map(\.ioDisplayModeID) == [1, 2], "neither 160 Hz twin, fixed or variable, is a candidate")
        #expect(pick(wanted, modes, current: current, variable: variable)?.ioDisplayModeID == 2,
                "the variable 60 Hz twin")
    }
}
