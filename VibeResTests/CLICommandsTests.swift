import Foundation
import Testing
@testable import VibeRes

/// PRD 4.9: exit 0 on full success, 2 when anything fell back, 1 on a usage or
/// lookup error. These run `CLICommands` against stand-in modes and a stand-in
/// display write, so no live display is read or changed.
@Suite("CLI current and set decisions")
struct CLICommandsTests {
    // A laptop-like panel: two HiDPI rates and one native 1920x1080 mode.
    private let hidpi60 = StubDisplayMode.hiDPI(width: 1800, height: 1169, hz: 60, id: 1)
    private let hidpi120 = StubDisplayMode.hiDPI(width: 1800, height: 1169, hz: 120, id: 2)
    private let native1080 = StubDisplayMode(width: 1920, height: 1080, refreshRate: 60, ioDisplayModeID: 3)
    private var modes: [StubDisplayMode] { [hidpi60, hidpi120, native1080] }

    private func spec(_ text: String) throws -> ResolutionSpec {
        try #require(ResolutionSpec.parse(text))
    }

    private func set(_ text: String, applied: inout [Int32], failing: Bool = false)
        throws -> CLICommands.SetOutcome<StubDisplayMode> {
        var written: [Int32] = []
        let outcome = CLICommands.set(
            spec: try spec(text),
            modes: modes,
            isVariable: { _ in false },
            apply: { mode in
                if failing { throw ResolutionSwitcher.Failure.applyMode(.failure) }
                written.append(mode.ioDisplayModeID)
            }
        )
        applied = written
        return outcome
    }

    // MARK: current

    private let names = ["Built-in", "LG Q3279"]
    private func find(_ needle: String, _ all: [String]) -> String? {
        all.first { $0.lowercased().contains(needle.lowercased()) }
    }

    @Test("current without a target lists every display")
    func currentWithoutTarget() {
        guard case .displays(let shown) = CLICommands.currentTargets(needle: nil, displays: names, find: find) else {
            Issue.record("expected the full list"); return
        }
        #expect(shown == names)
    }

    @Test("current with a known display lists only that one")
    func currentKnown() {
        guard case .displays(let shown) = CLICommands.currentTargets(needle: "q32", displays: names, find: find) else {
            Issue.record("expected one display"); return
        }
        #expect(shown == ["LG Q3279"])
    }

    @Test("current with an unknown display is an error, never the full list")
    func currentUnknown() {
        guard case .unknown(let needle) = CLICommands.currentTargets(needle: "nope", displays: names, find: find) else {
            Issue.record("an unknown display must not fall back to all"); return
        }
        #expect(needle == "nope")
    }

    @Test("current with nothing connected says so only when no display was named")
    func currentNoDisplays() {
        guard case .noneConnected = CLICommands.currentTargets(needle: nil, displays: [String](), find: find) else {
            Issue.record("expected noneConnected"); return
        }
        guard case .unknown = CLICommands.currentTargets(needle: "x", displays: [String](), find: find) else {
            Issue.record("expected unknown"); return
        }
    }

    // MARK: set

    @Test("An exact request exits 0 and writes that mode once")
    func exactIsZero() throws {
        var written: [Int32] = []
        let outcome = try set("1800x1169@120", applied: &written)
        #expect(outcome.exitCode == 0)
        #expect(written == [2])
    }

    @Test("Leaving the rate out is not a fallback, whichever rate is chosen")
    func unspecifiedRateIsZero() throws {
        var written: [Int32] = []
        let outcome = try set("1800x1169", applied: &written)
        #expect(outcome.exitCode == 0)
        #expect(written == [2], "the highest rate wins a tie when no rate was asked for")
    }

    @Test("Leaving out -hidpi/-native is not a fallback, even on a native-only size")
    func unspecifiedScaleIsZero() throws {
        var written: [Int32] = []
        let outcome = try set("1920x1080", applied: &written)
        #expect(outcome.exitCode == 0)
        #expect(written == [3])
    }

    @Test("A rate the panel lacks exits 2 after writing the closest mode")
    func missingRateIsTwo() throws {
        var written: [Int32] = []
        let outcome = try set("1800x1169@144", applied: &written)
        #expect(outcome.exitCode == 2)
        guard case .applied(_, let fallbacks) = outcome else { Issue.record("expected applied"); return }
        #expect(fallbacks == ["refresh rate 120 Hz instead of 144 Hz"])
        #expect(written == [2])
    }

    @Test("A size the panel lacks exits 2")
    func missingSizeIsTwo() throws {
        var written: [Int32] = []
        let outcome = try set("1700x1100", applied: &written)
        #expect(outcome.exitCode == 2)
        guard case .applied(_, let fallbacks) = outcome else { Issue.record("expected applied"); return }
        #expect(fallbacks.first?.hasPrefix("size 1800x1169 instead of 1700x1100") == true)
    }

    @Test("An explicit -native that lands on HiDPI exits 2; an explicit -hidpi that gets HiDPI exits 0")
    func explicitScale() throws {
        var written: [Int32] = []
        #expect(try set("1800x1169@60-native", applied: &written).exitCode == 2)
        #expect(try set("1800x1169@60-hidpi", applied: &written).exitCode == 0)
        #expect(written == [1])
    }

    @Test("Asking for vrr on a panel with no variable mode exits 2")
    func vrrMissing() throws {
        var written: [Int32] = []
        #expect(try set("1800x1169@120vrr", applied: &written).exitCode == 2)
    }

    @Test("A write that fails exits 1, and nothing is reported as applied")
    func failedWriteIsOne() throws {
        var written: [Int32] = []
        let outcome = try set("1800x1169@120", applied: &written, failing: true)
        #expect(outcome.exitCode == 1)
        guard case .failed = outcome else { Issue.record("expected failed"); return }
    }

    @Test("No modes at all exits 1 and writes nothing")
    func noModes() throws {
        var wrote = false
        let outcome = CLICommands.set(
            spec: try spec("1800x1169"),
            modes: [StubDisplayMode](),
            isVariable: { _ in false },
            apply: { _ in wrote = true }
        )
        #expect(outcome.exitCode == 1)
        #expect(!wrote)
        let r = CLICommands.report(outcome, displayName: "Built-in", requested: "1800x1169", describe: { _ in "" })
        #expect(r == CLICommands.SetReport(stdout: nil, stderr: "error: no mode listed for Built-in", exitCode: 1))
    }

    // MARK: what the command prints and exits with

    private func report(_ text: String, failing: Bool = false) throws -> CLICommands.SetReport {
        var ignored: [Int32] = []
        let outcome = try set(text, applied: &ignored, failing: failing)
        return CLICommands.report(outcome, displayName: "Built-in", requested: text,
                                  describe: { "\($0.width)x\($0.height) @\($0.refreshHz ?? 0)Hz" })
    }

    @Test("A full success prints the mode on stdout, nothing on stderr, and exits 0")
    func reportSuccess() throws {
        let r = try report("1800x1169@120")
        #expect(r == CLICommands.SetReport(stdout: "Built-in → 1800x1169 @120Hz", stderr: nil, exitCode: 0))
    }

    @Test("A fallback prints the mode on stdout, names what differed on stderr, and exits 2")
    func reportFallback() throws {
        let r = try report("1800x1169@144")
        #expect(r.stdout == "Built-in → 1800x1169 @120Hz")
        #expect(r.stderr == "warning: \"1800x1169@144\" was applied with differences: refresh rate 120 Hz instead of 144 Hz")
        #expect(r.exitCode == 2)
    }

    @Test("A default HiDPI preference winning over a typed rate is reported as the rate it used")
    func reportRateGivenUpForScale() throws {
        // An exact native 1920x1080 @60 mode exists, but the default HiDPI
        // preference scores the 50 Hz HiDPI mode (20) below it (50). The
        // note must say what was used, not that nothing matched.
        let hidpi50 = StubDisplayMode.hiDPI(width: 1920, height: 1080, hz: 50, id: 4)
        let outcome = CLICommands.set(
            spec: try spec("1920x1080@60"),
            modes: [native1080, hidpi50],
            isVariable: { _ in false },
            apply: { _ in }
        )
        guard case .applied(let mode, let fallbacks) = outcome else { Issue.record("expected applied"); return }
        #expect(mode.ioDisplayModeID == 4)
        #expect(fallbacks == ["refresh rate 50 Hz instead of 60 Hz"])
        #expect(outcome.exitCode == 2)
    }

    @Test("A failed write prints nothing on stdout, the error on stderr, and exits 1")
    func reportFailure() throws {
        let r = try report("1800x1169@120", failing: true)
        #expect(r.stdout == nil)
        #expect(r.stderr?.hasPrefix("error: ") == true)
        #expect(r.exitCode == 1)
    }

    @Test("Only a typed -hidpi or -native counts as an explicit scale")
    func parserTracksExplicitScale() throws {
        #expect(try spec("1800x1169").hiDPIExplicit == false)
        #expect(try spec("1800x1169@60").hiDPIExplicit == false)
        #expect(try spec("1800x1169-hidpi").hiDPIExplicit == true)
        #expect(try spec("1800x1169-native").hiDPIExplicit == true)
    }
}
