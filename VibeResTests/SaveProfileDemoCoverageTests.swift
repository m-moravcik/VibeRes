import Foundation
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
    private func watch(_ click: Double, _ turns: [Double]) -> [SaveProfileDemo.ClickWatch.State] {
        var watch = SaveProfileDemo.ClickWatch(click: click)
        return turns.map { watch.turn(at: click + $0 / 1000) }
    }

    /// The clicks that open and close the form.
    private static let opening = SaveProfileDemo.Script.addRelease
    private static let closing = SaveProfileDemo.Script.saveRelease

    @Test("Captures start again once the click's animation runs", arguments: [
        // Logged in undisturbed takes: the form opening, the form closing.
        (opening, [0.6, 18.9, 24.5, 25.2, 27.7, 29.8, 31.8, 33.7]),
        (closing, [1.9, 10.9, 13.2, 15.2, 17.6, 19.3, 21.5]),
        // A slow opening nothing held up, logged as handled in two parts, to
        // 22.3 and 46.6 ms, with the free turns after it at the ticker's pace.
        (opening, [0.9, 22.3, 46.6, 48.7, 50.7, 52.7, 54.8, 56.8]),
        // A closing that was handled from 5.9 to 18.6 ms, as logged, with the
        // free turns before and after it at the ticker's pace.
        (closing, [1.9, 3.9, 5.9, 18.6, 20.7, 22.8, 24.9, 27.0, 29.1]),
    ])
    func captureWaitsForTheAnimation(click: Double, turns: [Double]) {
        let states = watch(click, turns)
        #expect(states.last == .running)
        #expect(states.dropLast().allSatisfy { $0 == .waiting })
    }

    @Test("A take whose animation started late is cut", arguments: [
        // Logged: 23 ms to handle the click, then a stall. The form opened
        // 103 ms late.
        (opening, [0.8, 23.7, 155.9]),
        // Logged: two hold-ups in a row, each shorter than handling a click
        // can take, then free turns at the ticker's pace. The form closed
        // 25 ms late.
        (closing, [2.2, 21.7, 42.4, 44.5, 46.6]),
    ])
    func lateAnimationCutsTheTake(click: Double, turns: [Double]) {
        let states = watch(click, turns)
        #expect(states.last == .late)
        #expect(states.dropLast().allSatisfy { $0 == .waiting })
    }

    /// Whether the scheduler treats the calling thread as real-time.
    private static func isRealTime() -> Bool {
        var policy = thread_time_constraint_policy_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: policy) / MemoryLayout<integer_t>.size)
        // Comes back true when the thread has no such policy of its own.
        var isDefault: boolean_t = 0
        withUnsafeMutablePointer(to: &policy) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                _ = thread_policy_get(pthread_mach_thread_np(pthread_self()),
                                      thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, &count, &isDefault)
            }
        }
        return isDefault == 0
    }

    @Test("A take runs ahead of other programs' work, and what follows it does not")
    func takeRunsAheadOfOtherWork() async {
        // On a thread of its own: the change of policy would outlive the test
        // on one that the test runner uses again.
        let seen = await withCheckedContinuation { continuation in
            Thread.detachNewThread {
                var seen = [Self.isRealTime()]
                SaveProfileDemo.aheadOfOtherWork { seen.append(Self.isRealTime()) }
                seen.append(Self.isRealTime())
                continuation.resume(returning: seen)
            }
        }
        #expect(seen == [false, true, false])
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
