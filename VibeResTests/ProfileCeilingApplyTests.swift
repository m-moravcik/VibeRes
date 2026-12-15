import CoreGraphics
import Foundation
import Testing
@testable import VibeRes

/// PRD 4.5 and 4.6 at the profile store: an any-external entry that has no
/// mode within the display's running rate skips that display and says why, and
/// a display whose current mode cannot be read is never switched, because
/// Revert would have nothing to go back to. The apply transaction is injected;
/// the modes are the main display's real ones and nothing is applied to it.
@Suite("Profile apply with a rate ceiling and an unreadable current mode")
@MainActor
struct ProfileCeilingApplyTests {
    private func realModes() throws -> [CGDisplayMode] {
        let all = try #require(CGDisplayCopyAllDisplayModes(CGMainDisplayID(), nil) as? [CGDisplayMode])
        let distinct = all.reduce(into: [CGDisplayMode]()) { acc, mode in
            if !acc.contains(where: { $0.width == mode.width && $0.height == mode.height }) { acc.append(mode) }
        }
        try #require(distinct.count >= 2, "need two differently-sized modes")
        return distinct
    }

    private func makeStore() -> ProfileStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VibeResTests-ceiling-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return ProfileStore(directory: dir)
    }

    @Test("A display with no readable current mode is not switched and keeps the older Revert")
    func unreadableCurrentModeNotSwitched() throws {
        let modes = try realModes()
        let store = makeStore()
        var batches = 0
        store.applyBatch = { changes, _ in
            batches += 1
            return ResolutionSwitcher.BatchOutcome(applied: Set(changes.map(\.display)), rejected: [:])
        }
        let profile = Profile(name: "Desk", entries: [Profile.Entry(
            matcher: .edid(vendor: .max, model: .max, serial: .max), displayName: "Fake",
            pointWidth: modes[0].width, pointHeight: modes[0].height, refreshHz: nil, isHiDPI: modes[0].isHiDPI)])
        let display = DisplayInfo(id: 101, name: "Fake", isMain: false, modes: modes, currentMode: nil, groups: [])
        let revert = RevertHistory()
        revert.recordBatch([(id: 102, name: "Older", before: modes[1])])

        let result = store.applyDetailed(profile, displays: [display], revert: revert)

        #expect(batches == 0)
        #expect(result.outcomes.map(\.status) == [.failed(.previousModeUnknown)])
        #expect(revert.entries.map(\.displayID) == [102])
    }

    @Test("A skip caused by the ceiling names the rate it came from")
    func ceilingNamedOnSkip() throws {
        let modes = try realModes()
        let running = try #require(modes.first { $0.refreshHz != nil })
        let entry = Profile.Entry(matcher: .anyExternal, displayName: "Fake",
                                  pointWidth: 1920, pointHeight: 1080, refreshHz: 60, isHiDPI: false)
        let display = DisplayInfo(id: 101, name: "TV", isMain: false, modes: modes, currentMode: running, groups: [])

        #expect(ProfileStore.skipCeiling(on: display, entry: entry) == running.refreshHz)
        let locked = Profile.Entry(matcher: .edid(vendor: 1, model: 2, serial: 3), displayName: "Fake",
                                   pointWidth: 1920, pointHeight: 1080, refreshHz: 60, isHiDPI: false)
        #expect(ProfileStore.skipCeiling(on: display, entry: locked) == nil)

        let outcome = ProfileStore.ApplyOutcome(
            displayName: "TV", matcherKind: .anyExternal, requestedSize: PointSize(width: 1920, height: 1080),
            requestedHz: 30, appliedSize: nil, appliedHz: nil, status: .skippedNoMode, ceilingHz: 30)
        #expect(outcome.summary == "TV: no mode for 1920x1080 at or below 30Hz, the rate it runs at now; left unchanged")
    }
}
