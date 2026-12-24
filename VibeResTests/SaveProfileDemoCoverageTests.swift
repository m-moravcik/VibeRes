import Testing
@testable import VibeRes

/// What the Save-profile recording does with takes that a busy Mac cut short.
@Suite("Save profile demo on a busy Mac")
struct SaveProfileDemoCoverageTests {
    typealias Coverage = SaveProfileDemo.Coverage

    /// Sample times of a take that kept up, 30 a second over the 7 s clip.
    private static let everyFrame = (0..<210).map { Double($0) / 30 }

    private func before(_ time: Double) -> [Double] { Self.everyFrame.filter { $0 < time } }

    @Test("A take cut short before the form opened is recorded over by the next one")
    func nextTakeFillsIn() {
        var coverage = Coverage()
        coverage.add(before(1.40), cutAt: 1.40)
        #expect(!coverage.gaps.isEmpty)
        // Free to sample all of it: a take told to wait for the middle of the
        // 5.6 s left would record only half.
        #expect(coverage.targets.isEmpty)

        coverage.add(Self.everyFrame, cutAt: nil)
        #expect(coverage.gaps.isEmpty)
        #expect(coverage.shortfall == nil)
    }

    @Test("A clip nothing was recorded of is not complete")
    func nothingRecorded() {
        var coverage = Coverage()
        #expect(!coverage.gaps.isEmpty)
        // Held up from before its first sample.
        coverage.add([], cutAt: 1.25)
        #expect(!coverage.gaps.isEmpty)
        // Nor is one whose beginning is missing.
        coverage.add(Self.everyFrame.filter { $0 > 0.5 }, cutAt: nil)
        #expect(!coverage.gaps.isEmpty)
    }

    @Test("A slow capture's gap is what the next take aims at")
    func slowCaptureIsAimedAt() throws {
        var coverage = Coverage()
        coverage.add(Self.everyFrame.filter { $0 <= 1.5 || $0 >= 1.7 }, cutAt: nil)
        let target = try #require(coverage.targets.first)
        #expect(coverage.targets.count == 1)
        #expect(abs(target.time - 1.6) < 1e-9)
    }

    @Test("No take is spent on the moments after a click that none samples")
    func unsampledMomentsAreNoGap() {
        // The sample at 1.40 s, the click on + Save, is missing, which leaves
        // 67 ms. At 2.00 s, with no click, the same wait is a gap.
        var click = Coverage()
        click.add(Self.everyFrame.filter { abs($0 - 1.40) > 0.001 }, cutAt: nil)
        #expect(click.gaps.isEmpty)
        var elsewhere = Coverage()
        elsewhere.add(Self.everyFrame.filter { abs($0 - 2.00) > 0.001 }, cutAt: nil)
        #expect(elsewhere.gaps.count == 1)
    }

    /// What the watch says at each turn, given in ms after the click.
    private func watch(_ turns: [Double]) -> [SaveProfileDemo.ClickWatch.State] {
        var watch = SaveProfileDemo.ClickWatch(click: 1.40)
        return turns.map { watch.turn(at: 1.40 + $0 / 1000) }
    }

    @Test("Captures start again once the click's animation runs", arguments: [
        // Logged in undisturbed takes: the form opening, the form closing.
        [0.6, 18.9, 24.5, 25.2, 27.7, 29.8, 31.8, 33.7],
        [1.9, 10.9, 13.2, 15.2, 17.6, 19.3, 21.5],
        // A closing that was handled from 5.9 to 18.6 ms, as logged, with the
        // free turns before and after it at the ticker's pace.
        [1.9, 3.9, 5.9, 18.6, 20.7, 22.8, 24.9, 27.0, 29.1],
    ])
    func captureWaitsForTheAnimation(turns: [Double]) {
        let states = watch(turns)
        #expect(states.last == .running)
        #expect(states.dropLast().allSatisfy { $0 == .waiting })
    }

    @Test("A take whose animation started late is cut", arguments: [
        // Logged: 23 ms to handle the click, then a stall. The form opened
        // 103 ms late.
        [0.8, 23.7, 155.9],
        // Two hold-ups in a row, each shorter than handling a click can take.
        [1.0, 25.5, 49.5],
    ])
    func lateAnimationCutsTheTake(turns: [Double]) {
        let states = watch(turns)
        #expect(states == [.waiting, .waiting, .late])
    }

    @Test("When no take got as far as the form, the failure says the form had not appeared")
    func saysTheFormHadNotAppeared() throws {
        var coverage = Coverage()
        for _ in 0..<3 { coverage.add(before(1.40), cutAt: 1.40) }
        let message = try #require(coverage.shortfall)
        #expect(message.contains("in 3 the save form had not appeared in time"))
        #expect(message.contains("the Mac is too busy"))
        #expect(!message.contains("later click"))
    }

    @Test("A take cut short after the form is not blamed on the form")
    func saysALaterEventCameLate() throws {
        var coverage = Coverage()
        coverage.add(before(3.95), cutAt: 3.95)
        let message = try #require(coverage.shortfall)
        #expect(message.contains("in 1 a later click or key took effect late"))
        #expect(!message.contains("form"))
    }

    @Test("Takes that kept up but captured slowly are not blamed on a busy Mac")
    func slowCapturesOnly() throws {
        var coverage = Coverage()
        coverage.add(Self.everyFrame.filter { $0 <= 1.5 || $0 >= 1.7 }, cutAt: nil)
        let message = try #require(coverage.shortfall)
        #expect(!message.contains("busy"))
    }
}
