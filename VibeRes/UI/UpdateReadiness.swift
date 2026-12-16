import Foundation

/// Whether the popover should be offering "Update ready, restart now?".
///
/// Sparkle reports progress through a scattering of delegate callbacks, and each
/// one that can end an update has to clear this flag. Miss one and the row keeps
/// advertising an update that is no longer there, which the user clicks and
/// nothing happens.
///
/// Kept as a pure function over an enum rather than living inside the delegate:
/// the real callbacks take Sparkle types, which only compile under
/// `ENABLE_SPARKLE` in Release, and tests run in Debug.
enum UpdateReadiness {
    enum Event: Equatable, Sendable {
        /// An automatically downloaded update is staged for install on quit.
        /// This is the only event that turns the row on.
        case queuedForInstallOnQuit
        case downloadFailed
        case downloadCancelled
        case aborted
        /// The user acted through Sparkle's own UI rather than our row.
        case userChoseInstall
        case userChoseSkip
        /// Dismissed without deciding. Whether an update is still waiting
        /// depends on how far it had got.
        case userDismissed(downloaded: Bool)
        /// End of a check cycle, including "no update available".
        case cycleFinished
    }

    static func next(after event: Event, currentlyReady: Bool) -> Bool {
        switch event {
        case .queuedForInstallOnQuit:
            return true

        case .downloadFailed, .downloadCancelled, .aborted,
             .userChoseInstall, .userChoseSkip:
            return false

        case let .userDismissed(downloaded):
            // Dismissing an alert does not discard a finished download; the
            // update really is sitting there ready to install.
            return downloaded

        case .cycleFinished:
            // A scheduled check completing says nothing about an update the user
            // has already been offered and not yet acted on.
            return currentlyReady
        }
    }
}

/// What a Sparkle abort means, judged from the `NSError` alone.
///
/// Sparkle reports "you are up to date" through `didAbortWithError` as
/// `SUNoUpdateError`, and that is the normal outcome of most checks. Matching
/// the bare code is wrong: other domains reuse 1001 for real failures, so the
/// domain has to match too. Plain strings rather than
/// Sparkle's constants because this file also compiles without Sparkle.
enum UpdateAbort {
    enum Kind: Equatable, Sendable {
        case noUpdateAvailable
        case failure
    }

    static let sparkleDomain = "SUSparkleErrorDomain"
    /// SUNoUpdateError in Sparkle's SUErrors.h.
    static let noUpdateCode = 1001

    static func classify(domain: String, code: Int) -> Kind {
        domain == sparkleDomain && code == noUpdateCode ? .noUpdateAvailable : .failure
    }
}
