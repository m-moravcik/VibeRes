import CoreGraphics
import Foundation
import Testing
@testable import VibeRes

/// PRD 4.5 and 4.6 at the profile store: an any-external entry with no mode
/// within its rate limit skips that display in apply and in preview and says
/// why, a display whose current mode cannot be read is never switched (nor
/// promised a switch), and a substitute that is already running is named, not
/// reported as the saved setting. The apply transaction is injected; the modes
/// are the main display's real ones and nothing is applied to it.
@Suite("Profile apply with a rate ceiling and an unreadable current mode")
@MainActor
struct ProfileCeilingApplyTests {
    /// Real modes of the main display, one per size. Which rates they carry
    /// is the Mac's business; nothing below depends on it.
    private func realModes() throws -> [CGDisplayMode] {
        let all = try #require(CGDisplayCopyAllDisplayModes(CGMainDisplayID(), nil) as? [CGDisplayMode])
        var distinct: [CGDisplayMode] = []
        for mode in all where !distinct.contains(where: { $0.width == mode.width && $0.height == mode.height }) {
            distinct.append(mode)
        }
        try #require(distinct.count >= 2, "need two differently-sized modes")
        return distinct
    }

    private struct Rig {
        let store: ProfileStore
        var writes: () -> Int
    }

    private func rig() -> Rig {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VibeResTests-ceiling-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = ProfileStore(directory: dir)
        var batches = 0
        store.displayMatches = { matcher, id in
            if case .anyExternal = matcher { return id == 101 }
            return false
        }
        store.applyBatch = { changes, _ in
            batches += 1
            return ResolutionSwitcher.BatchOutcome(applied: Set(changes.map(\.display)), rejected: [:])
        }
        return Rig(store: store, writes: { batches })
    }

    private func profile(_ entry: Profile.Entry) -> Profile { Profile(name: "Room", entries: [entry]) }

    private func flexible(_ mode: CGDisplayMode, hz: Int?) -> Profile.Entry {
        Profile.Entry(matcher: .anyExternal, displayName: "Saved elsewhere", pointWidth: mode.width,
                      pointHeight: mode.height, refreshHz: hz, isHiDPI: mode.isHiDPI)
    }

    @Test("A display with no readable current mode is neither switched nor promised a switch")
    func unreadableCurrentMode() throws {
        let modes = try realModes()
        let r = rig()
        let entry = flexible(modes[0], hz: nil)
        let display = DisplayInfo(id: 101, name: "TV", isMain: false, modes: modes, currentMode: nil, groups: [])
        let revert = RevertHistory()
        revert.recordBatch([(id: 102, name: "Older", before: modes[1])])

        let result = r.store.applyDetailed(profile(entry), displays: [display], revert: revert)
        let preview = r.store.previewApply(profile(entry), against: [display])

        #expect(r.writes() == 0)
        #expect(result.outcomes.map(\.status) == [.failed(.previousModeUnknown)])
        #expect(revert.entries.map(\.displayID) == [102])
        #expect(preview.rows.map(\.action) == [.skippedNoMode])
        #expect(preview.rows.first?.modeUnreadable == true)
    }

    @Test("When every listed mode is over the limit, apply and preview skip, write nothing and name the limit")
    func skipNamesLimit() throws {
        let modes = try realModes()
        // Saved at 1 Hz, so the limit is 1 Hz. The only mode on offer is not
        // the running one, so whether its rate is reported or not it cannot be
        // shown to be within the limit.
        let entry = flexible(modes[0], hz: 1)
        let display = DisplayInfo(id: 101, name: "TV", isMain: false, modes: [modes[0]], currentMode: modes[1], groups: [])
        let r = rig()

        let result = r.store.applyDetailed(profile(entry), displays: [display])
        let preview = r.store.previewApply(profile(entry), against: [display])

        #expect(r.writes() == 0)
        #expect(result.outcomes.map(\.status) == [.skippedNoMode])
        #expect(result.outcomes.first?.ceilingHz == 1)
        #expect(result.outcomes.first?.summary == "TV: no mode for \(modes[0].width)x\(modes[0].height) at or below 1Hz, the limit for this display; left unchanged")
        #expect(preview.rows.map(\.action) == [.skippedNoMode])
        #expect(preview.rows.first?.ceilingHz == 1)
        #expect(preview.rows.first?.modeUnreadable == false)
    }

    @Test("A monitor-locked entry has no limit and is not skipped for one")
    func lockedEntryNotLimited() throws {
        let modes = try realModes()
        let r = rig()
        r.store.displayMatches = { matcher, id in
            if case .edid = matcher { return id == 101 }
            return false
        }
        let entry = Profile.Entry(matcher: .edid(vendor: 1, model: 2, serial: 3), displayName: "Mine",
                                  pointWidth: modes[0].width, pointHeight: modes[0].height, refreshHz: 1,
                                  isHiDPI: modes[0].isHiDPI)
        // Offers only the target, so nothing in the Mac's mode list decides
        // the pick; the running mode is a different one.
        let display = DisplayInfo(id: 101, name: "Mine", isMain: false, modes: [modes[0]], currentMode: modes[1], groups: [])

        let result = r.store.applyDetailed(profile(entry), displays: [display])

        #expect(result.outcomes.first?.ceilingHz == nil)
        #expect(result.outcomes.first?.status != .skippedNoMode)
        #expect(r.writes() == 1)
    }

    @Test("A substitute that already runs is named as one, writes nothing and counts as a problem")
    func alreadyRunningFallback() throws {
        let modes = try realModes()
        let r = rig()
        // Asks for a size the display does not list; the only mode is the
        // running one, so the closest available is what already runs.
        let wanted = Profile.Entry(matcher: .anyExternal, displayName: "Saved elsewhere",
                                   pointWidth: modes[0].width + 7, pointHeight: modes[0].height + 7,
                                   refreshHz: nil, isHiDPI: modes[0].isHiDPI)
        let running = modes[0]
        let display = DisplayInfo(id: 101, name: "TV", isMain: false, modes: [running], currentMode: running, groups: [])

        let result = r.store.applyDetailed(profile(wanted), displays: [display])
        let outcome = try #require(result.outcomes.first)

        #expect(outcome.status == .alreadyRunningFallback)
        #expect(r.writes() == 0)
        #expect(outcome.isProblem, "the status the CLI derives its exit code from")
        #expect(!outcome.didChange)
        #expect(!result.didChangeAnything)
        #expect(outcome.summary.contains("already running"))
    }
}
