import Foundation
import SwiftUI

/// The single note shown under the profile pills after a profile is applied,
/// aggregated from one outcome per display.
///
/// Lives in the UI layer on purpose. `ProfileStore.ApplyOutcome.summary` stays
/// an English string because `VibeRes/Core` is also compiled into the
/// `viberes` command-line tool, which prints it verbatim and has no bundle to
/// resolve a String Catalog against. Localisable copy therefore belongs here,
/// built from the outcome's structured fields rather than from `summary`.
struct ApplyOutcomeNote: Equatable {
    enum Tone: Equatable, Comparable {
        case info
        case fallback
        case problem
    }

    /// One line of the note. Carries values, not prose, so the view can render
    /// it through a String Catalog entry in any language.
    enum Detail: Equatable {
        /// `vrr`, `wantedVRR` and `usedVRR` append "VRR" to the rate; see
        /// `ProfileStore.ApplyOutcome.requestedVRR` for when that is said.
        case applied(display: String, width: Int, height: Int, hz: Int?, vrr: Bool = false)
        case fallback(
            display: String,
            wantedWidth: Int, wantedHeight: Int, wantedHz: Int?,
            usedWidth: Int, usedHeight: Int, usedHz: Int?,
            wantedVRR: Bool = false, usedVRR: Bool = false
        )
        case notConnected(display: String)
        case noExternalConnected
        case noUsableMode(display: String, width: Int, height: Int, ceilingHz: Int? = nil)
        case indistinguishable(display: String)
        case failed(display: String, problem: UserFacingProblem)

        case mainChanged(display: String)
        case mainAdjusted(display: String)
        case mainNotConnected
        case mainAmbiguous(count: Int)
        case mainMirrored
        case mainFailed(problem: UserFacingProblem)
    }

    enum Content: Equatable {
        case problems([Detail])
        case fallbacks([Detail])
        case applied(Detail, extraCount: Int)
        case alreadyAtSavedSettings
        /// Every display the profile names was missing, so nothing was
        /// applied. The details say which.
        case skippedOnly([Detail])
    }

    let tone: Tone
    let content: Content
    /// The main-display line, rendered after the per-display content. Kept
    /// separate from Content so the aggregation precedence above stays about
    /// modes only.
    let mainDetail: Detail?
    /// Displays the profile names that are not connected, said on a line of
    /// their own under the content.
    ///
    /// Not part of the tone. A manual apply reaches a missing display only
    /// after the confirmation panel listed it and the user chose Apply Anyway,
    /// and auto-apply never applies a profile with one, so the skip is news to
    /// nobody. It used to count as a problem: the note then read "GN246HL not
    /// connected" in red and nothing else, over a profile whose other displays
    /// had applied fine.
    let skipped: [Detail]

    init(tone: Tone, content: Content, mainDetail: Detail? = nil, skipped: [Detail] = []) {
        self.tone = tone
        self.content = content
        self.mainDetail = mainDetail
        self.skipped = skipped
    }

    static func make(
        from outcomes: [ProfileStore.ApplyOutcome],
        mainChange: ProfileStore.MainChangeOutcome? = nil
    ) -> ApplyOutcomeNote? {
        let base = modeNote(from: outcomes)
        guard let (detail, mainTone) = resolveMainDetail(for: mainChange) else { return base }
        // The main line rides on whatever the modes produced; when the modes
        // produced nothing (rare mixed statuses), it still deserves a note.
        let content = base?.content ?? .alreadyAtSavedSettings
        return ApplyOutcomeNote(
            tone: max(base?.tone ?? .info, mainTone),
            content: content,
            mainDetail: detail,
            skipped: base?.skipped ?? []
        )
    }

    private static func resolveMainDetail(
        for change: ProfileStore.MainChangeOutcome?
    ) -> (Detail, Tone)? {
        switch change {
        case nil, .alreadyMain:
            return nil
        case .changed(let name):
            return (.mainChanged(display: name), .info)
        case .changedButAdjusted(let name):
            return (.mainAdjusted(display: name), .fallback)
        case .skippedNoMatch:
            return (.mainNotConnected, .fallback)
        case .skippedAmbiguous(let count):
            return (.mainAmbiguous(count: count), .fallback)
        case .skippedMirrored:
            return (.mainMirrored, .fallback)
        case .failed(let problem):
            return (.mainFailed(problem: problem), .problem)
        }
    }

    private static func modeNote(from all: [ProfileStore.ApplyOutcome]) -> ApplyOutcomeNote? {
        guard !all.isEmpty else { return nil }

        // Missing displays are taken out first and said separately; see
        // `skipped`. Only when nothing else is left are they the whole note.
        let skipped = all
            .filter { if case .skippedNoMatch = $0.status { return true } else { return false } }
            .map(detail(for:))
        let outcomes = all.filter {
            if case .skippedNoMatch = $0.status { return false } else { return true }
        }
        guard !outcomes.isEmpty else {
            return ApplyOutcomeNote(tone: .fallback, content: .skippedOnly(skipped))
        }

        // Precedence is deliberate: one broken display matters more than three
        // working ones, so the worst status in the batch sets the tone. Every
        // problem is carried, because "Dell has no usable mode" and "LG failed"
        // are different actions for the user.
        let problems = outcomes.filter {
            switch $0.status {
            case .skippedNoMode, .skippedIndistinguishable, .failed: return true
            case .skippedNoMatch, .applied, .alreadyApplied, .appliedWithFallback, .alreadyRunningFallback: return false
            }
        }
        if !problems.isEmpty {
            // Identical twins report one name, so both of their entries would
            // say the same sentence; an equal detail is said once.
            var details: [Detail] = []
            for problem in problems.map(detail(for:)) where !details.contains(problem) {
                details.append(problem)
            }
            return ApplyOutcomeNote(
                tone: .problem, content: .problems(details), skipped: skipped
            )
        }

        let fallbacks = outcomes.filter {
            switch $0.status {
            case .appliedWithFallback, .alreadyRunningFallback: return true
            default: return false
            }
        }
        if !fallbacks.isEmpty {
            return ApplyOutcomeNote(
                tone: .fallback, content: .fallbacks(fallbacks.map(detail(for:))), skipped: skipped
            )
        }

        if let first = outcomes.first(where: {
            if case .applied = $0.status { return true }
            return false
        }) {
            return ApplyOutcomeNote(
                tone: .info,
                content: .applied(detail(for: first), extraCount: outcomes.count - 1),
                skipped: skipped
            )
        }

        // Manual apply against an identical state: confirm the click registered
        // without pretending anything changed.
        if outcomes.allSatisfy({
            if case .alreadyApplied = $0.status { return true }
            return false
        }) {
            return ApplyOutcomeNote(tone: .info, content: .alreadyAtSavedSettings, skipped: skipped)
        }

        return nil
    }

    /// A display mode rendered as digits only, for use as an argument inside a
    /// localised sentence. Deliberately free of words so no translation of it
    /// is ever needed.
    ///
    /// "VRR" is an acronym like "Hz" and stays as it is in every language.
    static func modeString(width: Int, height: Int, hz: Int?, vrr: Bool = false) -> String {
        ModeFormat.mode(width: width, height: height, hz: hz, vrr: vrr)
    }

    private static func detail(for outcome: ProfileStore.ApplyOutcome) -> Detail {
        // `appliedSize` is nil for statuses that never reached a mode change;
        // falling back to the request keeps the numbers meaningful.
        let size = outcome.appliedSize ?? outcome.requestedSize

        switch outcome.status {
        case .applied, .alreadyApplied:
            return .applied(
                display: outcome.displayName,
                width: size.width,
                height: size.height,
                hz: outcome.appliedHz,
                vrr: outcome.appliedVRR
            )
        case .appliedWithFallback, .alreadyRunningFallback:
            return .fallback(
                display: outcome.displayName,
                wantedWidth: outcome.requestedSize.width,
                wantedHeight: outcome.requestedSize.height,
                wantedHz: outcome.requestedHz,
                usedWidth: size.width,
                usedHeight: size.height,
                usedHz: outcome.appliedHz,
                wantedVRR: outcome.requestedVRR,
                usedVRR: outcome.appliedVRR
            )
        case .skippedNoMatch:
            // A flexible profile that found no external monitor must not name
            // the saved label — "Desk monitor not connected" would be a lie
            // about a profile that matches any external.
            switch outcome.matcherKind {
            case .anyExternal: return .noExternalConnected
            case .specific: return .notConnected(display: outcome.displayName)
            }
        case .skippedNoMode:
            return .noUsableMode(
                display: outcome.displayName,
                width: outcome.requestedSize.width,
                height: outcome.requestedSize.height,
                ceilingHz: outcome.ceilingHz
            )
        case .skippedIndistinguishable:
            return .indistinguishable(display: outcome.displayName)
        case .failed(let problem):
            return .failed(display: outcome.displayName, problem: problem)
        }
    }
}

// MARK: - Localised rendering
//
// View glue, deliberately not unit-tested: the repo does not test views, and
// asserting on rendered output would test Foundation's formatter rather than
// our logic. What is testable — the aggregation rules and the numeric mode
// formatting — is covered in ApplyOutcomeNoteTests.
//
// Explicit dot-notation keys, matching the convention already used by
// OnboardingView, rather than letting the compiler derive keys like
// "%@ \u{2192} %@" from the literal. A translator sees a name and a comment
// instead of a puzzle. Numbers arrive pre-formatted via `modeString`, so no
// language has to reassemble "2 560 \u{00D7} 1 440 \u{00B7} 60 Hz".

extension ApplyOutcomeNote.Detail {
    /// `locale` decides the plural form as well as the table, so it defaults to
    /// the app's language rather than `Locale.current`; see `Locale.appLanguage`.
    func localizedDescription(locale: Locale = .appLanguage) -> String {
        switch self {
        case let .applied(display, width, height, hz, vrr):
            let mode = ApplyOutcomeNote.modeString(width: width, height: height, hz: hz, vrr: vrr)
            return String(localized: LocalizedStringResource(
                "note.detail.applied",
                defaultValue: "\(display) \u{2192} \(mode)",
                locale: locale,
                comment: "Display was set to a mode. 1: display name, 2: mode e.g. 2 560 \u{00D7} 1 440 \u{00B7} 60 Hz"
            ))

        case let .fallback(display, wantedWidth, wantedHeight, wantedHz, usedWidth, usedHeight, usedHz, wantedVRR, usedVRR):
            let wanted = ApplyOutcomeNote.modeString(width: wantedWidth, height: wantedHeight, hz: wantedHz, vrr: wantedVRR)
            let used = ApplyOutcomeNote.modeString(width: usedWidth, height: usedHeight, hz: usedHz, vrr: usedVRR)
            return String(localized: LocalizedStringResource(
                "note.detail.fallback",
                defaultValue: "\(display): wanted \(wanted), used \(used) (closest available)",
                locale: locale,
                comment: "Requested mode was unavailable. 1: display, 2: requested mode, 3: mode actually used"
            ))

        case let .notConnected(display):
            return String(localized: LocalizedStringResource(
                "note.detail.notConnected",
                defaultValue: "\(display) not connected",
                locale: locale,
                comment: "A profile names this display but it is not attached. 1: display name"
            ))

        case .noExternalConnected:
            return String(localized: LocalizedStringResource(
                "note.detail.noExternalConnected",
                defaultValue: "No external monitor connected",
                locale: locale,
                comment: "A flexible profile matches any external monitor, but none is attached"
            ))

        case let .noUsableMode(display, width, height, ceilingHz?):
            let mode = ApplyOutcomeNote.modeString(width: width, height: height, hz: nil)
            return String(localized: LocalizedStringResource(
                "note.detail.noModeUnderCeiling",
                defaultValue: "\(display): no \(mode) mode at or below \(ceilingHz) Hz, the limit for this display. Left unchanged",
                locale: locale,
                comment: "A flexible profile skipped a display because no mode of the saved size is shown to be within the limit for that display (one with an unreported rate is not), which its link may not carry. 1: display, 2: saved size, 3: the limit in Hz"
            ))

        case let .noUsableMode(display, width, height, nil):
            let mode = ApplyOutcomeNote.modeString(width: width, height: height, hz: nil)
            return String(localized: LocalizedStringResource(
                "note.detail.noUsableMode",
                defaultValue: "\(display): no usable mode for \(mode)",
                locale: locale,
                comment: "Display matched but offers no mode close to the saved one. 1: display, 2: saved mode"
            ))

        case let .indistinguishable(display):
            return String(localized: LocalizedStringResource(
                "note.detail.indistinguishable",
                defaultValue: "\(display) looks the same as another monitor, so it was left unchanged",
                locale: locale,
                comment: "The profile names one monitor identity twice at different modes (identical twin monitors), whether one or both are connected, so that monitor is not changed. 1: display name"
            ))

        case let .failed(display, problem):
            // The problem is localised first, then placed in the sentence —
            // it used to arrive as a finished English string from Core.
            let reason = problem.localizedDescription
            return String(localized: LocalizedStringResource(
                "note.detail.failed",
                defaultValue: "\(display): \(reason)",
                locale: locale,
                comment: "Applying a mode failed. 1: display name, 2: the reason"
            ))

        case let .mainChanged(display):
            return String(localized: LocalizedStringResource(
                "note.detail.mainChanged",
                defaultValue: "Main display \u{2192} \(display)",
                locale: locale,
                comment: "The menu bar moved to this display. 1: display name"
            ))

        case let .mainAdjusted(display):
            return String(localized: LocalizedStringResource(
                "note.detail.mainAdjusted",
                defaultValue: "Main display \u{2192} \(display), but macOS adjusted the arrangement",
                locale: locale,
                comment: "Main display was set but the layout differs from what was requested. 1: display name"
            ))

        case .mainNotConnected:
            return String(localized: LocalizedStringResource(
                "note.detail.mainNotConnected",
                defaultValue: "Main display unchanged: the saved display is not connected",
                locale: locale,
                comment: "The profile's main display is not attached"
            ))

        case let .mainAmbiguous(count):
            return String(localized: LocalizedStringResource(
                "note.detail.mainAmbiguous",
                defaultValue: "Main display unchanged: \(count) connected displays match",
                locale: locale,
                comment: "Several displays match the saved main. 1: how many"
            ))

        case .mainMirrored:
            return String(localized: LocalizedStringResource(
                "note.detail.mainMirrored",
                defaultValue: "Main display unchanged: displays are mirrored",
                locale: locale,
                comment: "Arrangement is not touched while mirroring is on"
            ))

        case let .mainFailed(problem):
            let reason = problem.localizedDescription
            return String(localized: LocalizedStringResource(
                "note.detail.mainFailed",
                defaultValue: "Main display unchanged: \(reason)",
                locale: locale,
                comment: "Setting the main display failed. 1: the reason"
            ))
        }
    }
}

extension ApplyOutcomeNote {
    /// The whole note as one resolved string.
    ///
    /// Resolved rather than composed from `Text` values because concatenating
    /// `Text` with `+` is deprecated on macOS 26, and interpolating one `Text`
    /// into another would put an opaque `%@` in the middle of a translatable
    /// sentence.
    func localizedDescription(locale: Locale = .appLanguage) -> String {
        let base: String
        switch content {
        case let .problems(details):
            base = Self.joined(details, locale: locale)

        case let .fallbacks(details):
            base = Self.joined(details, locale: locale)

        case let .skippedOnly(details):
            base = Self.joined(details, locale: locale)

        case let .applied(detail, extraCount):
            if extraCount > 0 {
                let more = String(localized: LocalizedStringResource(
                    "note.moreDisplays",
                    defaultValue: " (+\(extraCount) more)",
                    locale: locale,
                    comment: "Appended when a profile also applied to further displays. 1: how many others"
                ))
                base = detail.localizedDescription(locale: locale) + more
            } else {
                base = detail.localizedDescription(locale: locale)
            }

        case .alreadyAtSavedSettings:
            base = String(localized: LocalizedStringResource(
                "note.alreadyAtSavedSettings",
                defaultValue: "Already at the saved settings.",
                locale: locale,
                comment: "The profile was applied but nothing needed changing"
            ))
        }
        guard let mainDetail else { return base }
        return base + "; " + mainDetail.localizedDescription(locale: locale)
    }

    /// The skipped displays as one resolved string, for the note's second
    /// line; nil when none was skipped.
    func localizedSkipped(locale: Locale = .appLanguage) -> String? {
        skipped.isEmpty ? nil : Self.joined(skipped, locale: locale)
    }

    private static func joined(_ details: [Detail], locale: Locale) -> String {
        details.map { $0.localizedDescription(locale: locale) }.joined(separator: "; ")
    }
}
