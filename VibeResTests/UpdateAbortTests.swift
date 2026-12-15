import Foundation
import Testing
@testable import VibeRes

/// Sparkle reports "already up to date" as an abort error. VIBE-7 found that
/// ordinary state logged as an error on the owner's Mac; only that exact
/// domain and code is benign, and the same number elsewhere is a real failure.
@Suite("Update abort classification")
struct UpdateAbortTests {
    @Test("SUNoUpdateError in Sparkle's domain is not a failure")
    func noUpdateInSparkleDomain() {
        #expect(UpdateAbort.classify(domain: "SUSparkleErrorDomain", code: 1001) == .noUpdateAvailable)
    }

    @Test("The same code in another domain is still a failure", arguments: [
        NSURLErrorDomain, NSCocoaErrorDomain, NSPOSIXErrorDomain, "SUSparkleErrorDomain.other", "",
    ])
    func sameCodeElsewhere(domain: String) {
        #expect(UpdateAbort.classify(domain: domain, code: 1001) == .failure)
    }

    @Test("Other Sparkle errors are failures", arguments: [1000, 1002, 2001, 4005, 0, -1001])
    func otherSparkleCodes(code: Int) {
        #expect(UpdateAbort.classify(domain: "SUSparkleErrorDomain", code: code) == .failure)
    }

    @Test("Both outcomes leave the row cleared, so install behaviour is unchanged")
    func installBehaviourUnchanged() {
        #expect(UpdateReadiness.next(after: .aborted, currentlyReady: true) == false)
    }
}
