import Foundation

/// The decisions behind `viberes current` and `viberes set`, kept out of the
/// CLI's `main.swift` so tests can run them against stand-in displays and a
/// stand-in display write instead of the live displays.
enum CLICommands {
    /// What `viberes current [<display>]` should show.
    enum CurrentTargets<Display> {
        case displays([Display])
        /// No display is connected and none was asked for.
        case noneConnected
        /// A display was named and nothing matches. Listing every display
        /// here would answer a question nobody asked.
        case unknown(String)
    }

    static func currentTargets<Display>(
        needle: String?,
        displays: [Display],
        find: (String, [Display]) -> Display?
    ) -> CurrentTargets<Display> {
        guard let needle else {
            return displays.isEmpty ? .noneConnected : .displays(displays)
        }
        guard let match = find(needle, displays) else { return .unknown(needle) }
        return .displays([match])
    }

    /// How `viberes set` ended. PRD 4.9: 0 on full success, 2 when anything
    /// fell back, 1 on a usage or lookup error.
    enum SetOutcome<Mode> {
        case noMode
        case applied(Mode, fallbacks: [String])
        case failed(String)

        var exitCode: Int32 {
            switch self {
            case .applied(_, let fallbacks): return fallbacks.isEmpty ? 0 : 2
            case .noMode, .failed: return 1
            }
        }
    }

    /// What `viberes set` prints and exits with, decided here so a test sees
    /// the same streams and code the command emits. `stderr` carries its own
    /// `error:` or `warning:` prefix.
    struct SetReport: Equatable {
        var stdout: String?
        var stderr: String?
        var exitCode: Int32
    }

    static func report<Mode>(
        _ outcome: SetOutcome<Mode>,
        displayName: String,
        requested: String,
        describe: (Mode) -> String
    ) -> SetReport {
        switch outcome {
        case .noMode:
            return SetReport(stdout: nil, stderr: "error: no mode listed for \(displayName)", exitCode: outcome.exitCode)
        case .failed(let text):
            return SetReport(stdout: nil, stderr: "error: \(text)", exitCode: outcome.exitCode)
        case .applied(let mode, let fallbacks):
            let warning = fallbacks.isEmpty
                ? nil
                : "warning: \"\(requested)\" was applied with differences: \(fallbacks.joined(separator: ", "))"
            return SetReport(
                stdout: "\(displayName) → \(describe(mode))",
                stderr: warning,
                exitCode: outcome.exitCode
            )
        }
    }

    /// What the chosen mode differs in from what was typed. Only a choice the
    /// caller made can be missed: an omitted rate or `-hidpi`/`-native` has
    /// nothing to fall back from, whatever mode ends up chosen.
    static func fallbacks<Mode: DisplayModeProtocol>(
        of mode: Mode,
        for spec: ResolutionSpec,
        isVariable: (Mode) -> Bool
    ) -> [String] {
        var differences: [String] = []
        if mode.width != spec.width || mode.height != spec.height {
            differences.append("size \(mode.width)x\(mode.height) instead of \(spec.width)x\(spec.height)")
        }
        if let hz = spec.refreshHz, mode.refreshHz != hz {
            differences.append("refresh rate \(mode.refreshHz.map { "\($0) Hz" } ?? "unknown") instead of \(hz) Hz")
        }
        if spec.hiDPIExplicit, mode.isHiDPI != spec.preferHiDPI {
            differences.append(mode.isHiDPI ? "HiDPI instead of native" : "native instead of HiDPI")
        }
        if spec.preferVariable, !isVariable(mode) {
            differences.append("a fixed refresh rate instead of variable")
        }
        return differences
    }

    /// Picks the best-scoring mode and writes it through `apply`. Nothing is
    /// written when the display lists no mode.
    static func set<Mode: DisplayModeProtocol>(
        spec: ResolutionSpec,
        modes: [Mode],
        isVariable: (Mode) -> Bool,
        apply: (Mode) throws -> Void
    ) -> SetOutcome<Mode> {
        let request = ModeScoring.Request(
            width: spec.width,
            height: spec.height,
            refreshHz: spec.refreshHz,
            preferHiDPI: spec.preferHiDPI,
            preferVariable: spec.preferVariable
        )
        guard let mode = ModeScoring.bestMatch(in: modes, request: request, isVariable: isVariable) else {
            return .noMode
        }
        do {
            try apply(mode)
        } catch {
            return .failed(error.userFacingText)
        }
        return .applied(mode, fallbacks: fallbacks(of: mode, for: spec, isVariable: isVariable))
    }
}
