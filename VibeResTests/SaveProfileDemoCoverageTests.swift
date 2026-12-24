import Testing
@testable import VibeRes

/// What the Save-profile recording does with takes that a busy Mac cut short.
/// Such a take once ended the whole run with "the form's Save button is 851 px
/// wide": a display card, measured before the form had appeared.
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

    @Test("When no take got as far as the form, the failure says the form had not appeared")
    func saysTheFormHadNotAppeared() throws {
        var coverage = Coverage()
        for _ in 0..<3 { coverage.add(before(1.40), cutAt: 1.40) }
        let message = try #require(coverage.shortfall)
        #expect(message.contains("in 3 the save form had not appeared yet"))
        #expect(message.contains("the Mac is too busy"))
        #expect(!message.contains("later click"))
    }

    @Test("A take cut short after the form is not blamed on the form")
    func saysALaterEventCameLate() throws {
        var coverage = Coverage()
        coverage.add(before(3.95), cutAt: 3.95)
        let message = try #require(coverage.shortfall)
        #expect(message.contains("in 1 a later click or key came late"))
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
