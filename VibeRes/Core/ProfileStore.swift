import CoreGraphics
import Foundation
import Observation

/// User-facing intent at save time: should this entry match a specific
/// physical display (EDID-locked) or any monitor of that role.
enum ProfileMatchKind {
    case specific
    case anyExternal
}

extension DisplayMatcher {
    /// Friendly message when no live display satisfies this matcher.
    func notConnectedDescription(for entry: Profile.Entry) -> String {
        switch self {
        case .edid: return "\(entry.displayName) not connected"
        case .anyExternal: return "no external monitor connected"
        case .builtIn: return "built-in display not found"
        }
    }
}

/// Persistent profile catalog. Stored as JSON in
/// `~/Library/Application Support/VibeRes/profiles.json`.
@Observable
@MainActor
final class ProfileStore {
    private(set) var profiles: [Profile] = []
    private(set) var lastError: UserFacingProblem?

    /// Clears the error row — the same acknowledgement `DisplayStore` offers.
    func dismissLastError() {
        lastError = nil
    }

    private let storeURL: URL

    init(directory: URL? = nil) {
        let dir = directory ?? Self.defaultDirectory()
        self.storeURL = dir.appendingPathComponent("profiles.json")
        load()
    }

    /// Environment override for the catalog location.
    ///
    /// Exists so the CLI can be driven by a test — and by anyone scripting it —
    /// without writing to the real profile store. The GUI passes its directory
    /// explicitly and never consults this.
    nonisolated static let directoryEnvironmentKey = "VIBERES_PROFILE_DIR"

    private static func defaultDirectory() -> URL {
        let fm = FileManager.default
        if let override = ProcessInfo.processInfo.environment[directoryEnvironmentKey],
           !override.isEmpty {
            let dir = URL(fileURLWithPath: (override as NSString).expandingTildeInPath,
                          isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        }
        // `.first!` was the one crash-by-construction left in a shipped path.
        // It cannot realistically return empty on macOS, which is exactly why
        // the day it does, a force unwrap is the worst possible way to find out.
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        let dir = base.appendingPathComponent("VibeRes", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // Bounds on the on-disk catalog. It is the user's own file, so this is
    // resilience rather than a trust boundary — but a corrupted or hand-edited
    // file should not be able to stall launch or exhaust memory on a read that
    // happens on the main actor during init.
    nonisolated static let maximumStoreBytes = 4 * 1024 * 1024
    nonisolated static let maximumProfiles = 200
    /// Display enumeration already caps active displays at 32; a profile has no
    /// reason to describe more.
    nonisolated static let maximumEntriesPerProfile = 32

    nonisolated static func isWithinSizeLimit(bytes: Int) -> Bool {
        bytes <= maximumStoreBytes
    }

    /// Trims a decoded catalog to the limits, keeping the first entries so the
    /// result is predictable rather than arbitrary.
    nonisolated static func capped(_ profiles: [Profile]) -> [Profile] {
        profiles.prefix(maximumProfiles).map { profile in
            guard profile.entries.count > maximumEntriesPerProfile else { return profile }
            // Trim in place: rebuilding the profile field by field dropped
            // every field added since (the main display, the shortcut).
            var trimmed = profile
            trimmed.entries = Array(profile.entries.prefix(maximumEntriesPerProfile))
            return trimmed
        }
    }

    /// Keeps the first profile of each id. Two profiles sharing an id (a
    /// hand edit, or a merged catalog) made delete remove both and gave the
    /// profile list non-unique ids; a profile is addressed by its id, so the
    /// second cannot be kept as it is. `load` reports the drop.
    nonisolated static func uniquelyIdentified(_ profiles: [Profile]) -> [Profile] {
        var seen = Set<UUID>()
        return profiles.filter { seen.insert($0.id).inserted }
    }

    /// True while the file on disk holds something the catalog in memory
    /// left out and no copy of it has been kept yet. `save` refuses to write
    /// over such a file: replacing it would lose for good what this version
    /// merely could not read.
    @ObservationIgnored
    private var unkeptDamage = false

    @ObservationIgnored
    private var watcher: CatalogWatcher?

    /// Reloads the catalog whenever another process changes it, such as the
    /// `viberes` CLI, so the popover, Settings and the shortcuts follow the
    /// file instead of a copy read at launch. The app calls this once; the
    /// CLI, which lives for one command, never does.
    func watchForExternalChanges() {
        guard watcher == nil else { return }
        watcher = CatalogWatcher(file: storeURL) { [weak self] in
            self?.load()
        }
    }

    /// What reading the catalog file found.
    private enum DiskRead {
        /// No file: the catalog is empty. The normal first-launch state.
        case missing
        case data(Data)
        /// Over `maximumStoreBytes`; not read into memory at all.
        case tooLarge(bytes: Int)
        /// The file is there but could not be opened or read.
        case failed(String)
    }

    private func readDisk() -> DiskRead {
        // `stat` rather than `URL.resourceValues`: a URL caches resource
        // values for its lifetime, and this one lives as long as the store,
        // so a reload would keep seeing the file as it was at launch. `stat`
        // also follows a symlinked catalog to the file it points at, so the
        // type and size checks describe what `Data(contentsOf:)` would read.
        var info = stat()
        guard stat(storeURL.path, &info) == 0 else {
            let code = errno
            return code == ENOENT ? .missing : .failed("errno \(code)")
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            return .failed("not a regular file")
        }
        // Check the size before reading rather than after: the point is to not
        // pull an implausible file into memory on the main actor at launch.
        let size = Int(info.st_size)
        guard Self.isWithinSizeLimit(bytes: size) else { return .tooLarge(bytes: size) }
        do {
            return .data(try Data(contentsOf: storeURL))
        } catch {
            return .failed(Self.errorCode(error))
        }
    }

    /// Reads the catalog from disk. Runs at launch, before every mutation
    /// (so a change another process saved is the base the mutation builds
    /// on, not something it writes over), and when the watcher sees the file
    /// change.
    func load() {
        switch readDisk() {
        case .missing:
            unkeptDamage = false
            settle([], problem: nil)

        case .failed(let reason):
            // Keep what is in memory: the file may be fine and only out of
            // reach for now, and there is nothing to copy aside. `save`
            // refuses until it can be read again.
            Log.profiles.error("load: profiles file could not be read (\(reason))")
            unkeptDamage = true
            lastError = .profilesUnreadable(keptAs: nil)

        case .tooLarge(let bytes):
            Log.profiles.error("load: profiles file is \(bytes) bytes, over the size limit; ignoring it")
            unkeptDamage = true
            settle([], problem: .profilesUnreadable(keptAs: keepDamagedFileAside()))

        case .data(let data):
            let report = CatalogDecodeReport()
            let decoder = JSONDecoder()
            decoder.userInfo[CatalogDecodeReport.key] = report
            do {
                let decoded = try decoder.decode([Lenient<Profile>].self, from: data)
                let readable = decoded.compactMap(\.value)
                let catalog = Self.capped(Self.uniquelyIdentified(readable))
                // Past the limits or sharing an id counts like an item that
                // could not be read: left out of the catalog, so the file is
                // copied aside before a save writes it over.
                let leftOut = report.dropped + (catalog == readable ? 0 : 1)
                if leftOut > 0 {
                    Log.profiles.error("load: \(leftOut) unreadable item(s) left out of the catalog")
                    unkeptDamage = true
                    let keptAs = keepDamagedFileAside()
                    settle(catalog, problem: catalog.isEmpty
                        ? .profilesUnreadable(keptAs: keptAs)
                        : .profilesPartlyUnreadable(keptAs: keptAs))
                } else {
                    unkeptDamage = false
                    settle(catalog, problem: nil)
                }
                Log.profiles.info("load: \(catalog.count) profile(s)")
            } catch {
                // Not a list at all. Sanitised: no JSONDecoder internals or
                // file paths in the log.
                Log.profiles.error("load: profiles file could not be decoded (\(Self.errorCode(error)))")
                unkeptDamage = true
                settle([], problem: .profilesUnreadable(keptAs: keepDamagedFileAside()))
            }
        }
    }

    /// Publishes a freshly read catalog. Assigns only on a real change, so a
    /// reload that finds what the app itself just saved does not redraw every
    /// observer. A clean read leaves an earlier problem alone: the file is
    /// usually clean because the app's own save replaced it, and what was
    /// left out, and where the original went, is still worth reading.
    private func settle(_ catalog: [Profile], problem: UserFacingProblem?) {
        if catalog != profiles { profiles = catalog }
        if let problem { lastError = problem }
    }

    /// Copies the catalog file, untouched, to a new file next to it before
    /// anything can be saved over it, and returns the copy's name.
    ///
    /// A copy identical to one already kept is not made again, so a damaged
    /// file read at every launch or reload leaves one copy, not one per read.
    /// An existing copy is never overwritten. `nil` when no copy could be
    /// made; `unkeptDamage` then stays set and `save` refuses.
    private func keepDamagedFileAside() -> String? {
        let fm = FileManager.default
        let directory = storeURL.deletingLastPathComponent()
        let original = storeURL.resolvingSymlinksInPath()
        let existing = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        if let twin = existing.first(where: {
            $0.lastPathComponent.hasPrefix(Self.keptCopyPrefix)
                && fm.contentsEqual(atPath: $0.path, andPath: original.path)
        }) {
            unkeptDamage = false
            return twin.lastPathComponent
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let stamp = formatter.string(from: Date())
        for attempt in 1...100 {
            let suffix = attempt == 1 ? "" : "-\(attempt)"
            let name = "\(Self.keptCopyPrefix)\(stamp)\(suffix).json"
            do {
                // `copyItem` fails rather than replace an existing file.
                try fm.copyItem(at: original, to: directory.appendingPathComponent(name))
                Log.profiles.info("load: kept the unreadable catalog aside as \(name)")
                unkeptDamage = false
                return name
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                continue
            } catch {
                Log.profiles.error("load: could not keep the unreadable catalog aside (\(Self.errorCode(error)))")
                return nil
            }
        }
        return nil
    }

    /// Name prefix of a kept copy of an unreadable catalog.
    nonisolated static let keptCopyPrefix = "profiles-unreadable-"

    /// Domain and code only: a Cocoa error's description carries the file path.
    private static func errorCode(_ error: Error) -> String {
        let ns = error as NSError
        return "\(ns.domain) \(ns.code)"
    }

    /// Writes the catalog. Callers build `catalog` from `profiles` right
    /// after `load()`, so what another process saved meanwhile is kept.
    private func save(_ catalog: [Profile]) -> SaveResult {
        guard !unkeptDamage else {
            Log.profiles.error("save: refused, the file on disk holds data that was not read and could not be kept aside")
            lastError = .profilesNotSaved
            return .failedToSave
        }
        do {
            let data = try JSONEncoder().encode(catalog)
            try data.write(to: storeURL, options: [.atomic])
            // Restrict to owner read/write only — profiles contain EDID identifiers
            // and resolution preferences which other users on the machine
            // shouldn't read.
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o600],
                ofItemAtPath: storeURL.path
            )
            profiles = catalog
            // A read problem stays until dismissed: it says what was left
            // out and where the original is, which a later save does not undo.
            if lastError?.isCatalogReadProblem != true { lastError = nil }
            Log.profiles.debug("save: \(profiles.count) profile(s)")
            return .saved
        } catch {
            Log.profiles.error("save: profiles could not be written (\(Self.errorCode(error)))")
            lastError = .profilesNotSaved
            return .failedToSave
        }
    }

    /// Adds a profile, or says why it would not.
    ///
    /// Returns a result rather than nothing: these guards used to drop the
    /// profile silently, and `captureCurrent` reported `.saved` regardless — so
    /// `viberes profile save "   "` printed success and stored nothing.
    @discardableResult
    func add(_ profile: Profile) -> SaveResult {
        load()
        var p = profile
        p.name = Self.sanitised(p.name)
        guard case .saved = nameVerdict(for: p.name, excluding: p.id) else {
            return nameVerdict(for: p.name, excluding: p.id)
        }
        // After `load()`, so a profile another process just added counts.
        // Updates and renames never come through here.
        guard capacityVerdict() == .saved else { return .rejectedTooManyProfiles }
        return save(profiles + [p])
    }

    @discardableResult
    func update(_ profile: Profile) -> SaveResult {
        load()
        guard let i = profiles.firstIndex(where: { $0.id == profile.id }) else { return .rejectedNotFound }
        var p = profile
        p.name = Self.sanitised(p.name)
        guard case .saved = nameVerdict(for: p.name, excluding: p.id) else {
            return nameVerdict(for: p.name, excluding: p.id)
        }
        var catalog = profiles
        catalog[i] = p
        return save(catalog)
    }

    /// `.rejectedTooManyProfiles` when no profile can be added, else `.saved`.
    /// Separate so the CLI can say so before it enumerates displays.
    func capacityVerdict() -> SaveResult {
        profiles.count < Self.maximumProfiles ? .saved : .rejectedTooManyProfiles
    }

    /// The refusal a name would earn, or `.saved` when it is acceptable.
    ///
    /// Separate from `add`/`update` so a caller can ask *before* doing
    /// expensive or irrelevant work: the CLI checks the name it was given
    /// before it enumerates displays, because "that name is blank" is true
    /// whatever is plugged in, and someone who mistyped a name should not be
    /// told about their monitors instead.
    func nameVerdict(for name: String, excluding id: UUID? = nil) -> SaveResult {
        let candidate = Self.sanitised(name)
        if candidate.isEmpty { return .rejectedEmptyName }
        if nameIsTaken(candidate, excluding: id) { return .rejectedDuplicateName(candidate) }
        return .saved
    }

    /// True when a *different* profile already answers to this name.
    ///
    /// Case-insensitive, because a name is a handle a person types: "work" and
    /// "Work" are the same handle to everyone except a byte comparison, and the
    /// CLI resolves them the same way.
    func nameIsTaken(_ name: String, excluding id: UUID?) -> Bool {
        let candidate = Self.sanitised(name)
        return profiles.contains {
            $0.id != id && $0.name.caseInsensitiveCompare(candidate) == .orderedSame
        }
    }

    /// How a handle typed on the command line — a name or an id — maps onto a
    /// saved profile.
    enum Lookup: Equatable {
        case found(Profile)
        case notFound
        /// More than one profile answers to this name. `add` and `update`
        /// refuse to create that state, but a catalog written by 0.9.0 or
        /// edited by hand can already be in it, and picking the first match
        /// would make `viberes profile apply Work` a coin flip.
        case ambiguous(count: Int)
    }

    /// Resolves a name or an id to exactly one profile, or refuses to guess.
    ///
    /// The id is tried first and is the documented way out of an ambiguous
    /// name — `viberes profile list` prints it for exactly this reason.
    func resolve(_ needle: String) -> Lookup {
        if let id = UUID(uuidString: needle) {
            return profiles.first(where: { $0.id == id }).map(Lookup.found) ?? .notFound
        }
        let matches = profiles.filter { $0.name.caseInsensitiveCompare(needle) == .orderedSame }
        switch matches.count {
        case 0: return .notFound
        case 1: return .found(matches[0])
        default: return .ambiguous(count: matches.count)
        }
    }

    /// Strip control characters / null bytes and cap length, so that hand-edited
    /// JSON or CLI argument abuse can't push junk into the profile name field.
    static func sanitised(_ name: String) -> String {
        let stripped = name.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar) && scalar != "\0"
        }.map(Character.init)
        let trimmed = String(stripped).trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(128)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    func delete(_ profile: Profile) -> SaveResult {
        load()
        return save(profiles.filter { $0.id != profile.id })
    }

    /// Refreshes a profile's recorded resolution+refresh+HiDPI for each entry from
    /// the displays currently connected. Keeps the profile's id, name, createdAt,
    /// and matcher policy (specific/anyExternal/builtIn) — so toggling between
    /// flexible and specific isn't lost. Entries whose matcher doesn't bind to
    /// anything live are left as-is so a Q3279 entry doesn't disappear just
    /// because the user is on the road.
    ///
    /// Each entry reads the display it binds to when the profile is applied
    /// (`bindings`), so a flexible entry next to a specific one reads the
    /// other monitor, not whichever external happens to be listed first.
    @discardableResult
    func updateFromCurrent(_ profile: Profile, displays: [DisplayInfo]) -> Profile? {
        load()
        guard let i = profiles.firstIndex(where: { $0.id == profile.id }) else { return nil }
        var updated = profiles[i]
        updated.entries = bindings(of: updated, to: displays).map { entry, bound -> Profile.Entry in
            guard let info = bound.first,
                  let mode = info.currentMode
            else { return entry } // no live match — keep prior snapshot
            return Profile.Entry(
                matcher: entry.matcher,
                displayName: info.name,
                pointWidth: mode.width,
                pointHeight: mode.height,
                refreshHz: mode.refreshHz,
                isHiDPI: mode.isHiDPI,
                isVariableRefresh: info.isVariable(mode)
            )
        }
        var catalog = profiles
        catalog[i] = updated
        guard save(catalog) == .saved else { return nil }
        return updated
    }

    /// Outcome of a flexible/specific toggle. `.blockedNoExternal` is returned
    /// when the user asks to lock an .anyExternal profile to current monitors
    /// but no external display is currently connected — without one we have
    /// no EDID to capture, so silently leaving the profile flexible would be
    /// misleading. The UI surfaces this as a problem-tone announcement.
    enum LockResult {
        case madeFlexible
        case madeSpecific
        case blockedNoExternal
        /// Making the profile flexible would give it two "any external"
        /// entries, which `replaceEntries` and `captureCurrent` refuse.
        case blockedSeveralExternals
        /// The profile is no longer in the catalog, e.g. the CLI deleted it.
        case notFound
        case failedToSave
    }

    /// Toggles each external entry between .edid (specific) and .anyExternal
    /// (flexible), and the main display with it. Built-in entries stay as-is —
    /// built-in is always exactly one physical display, so the distinction is
    /// meaningless there.
    @discardableResult
    func toggleFlexible(_ profile: Profile, displays: [DisplayInfo]) -> LockResult {
        load()
        guard let i = profiles.firstIndex(where: { $0.id == profile.id }) else { return .notFound }
        var updated = profiles[i]
        let isCurrentlyFlexible = updated.entries.contains {
            if case .anyExternal = $0.matcher { return true }
            return false
        }

        if isCurrentlyFlexible {
            // Lock each flexible entry to the monitor it binds to on apply:
            // an external the profile does not already name. Without one
            // there is no EDID to capture, so refuse rather than leave the
            // profile silently flexible after a "lock to current monitors".
            var captured: [DisplayMatcher] = []
            for (index, (entry, bound)) in bindings(of: updated, to: displays).enumerated() {
                guard case .anyExternal = entry.matcher else { continue }
                guard let info = bound.first else { return .blockedNoExternal }
                let id = displayIdentity(info.id)
                let matcher = DisplayMatcher.edid(vendor: id.vendor, model: id.model, serial: id.serial)
                updated.entries[index].matcher = matcher
                updated.entries[index].displayName = info.name
                captured.append(matcher)
            }
            // A main display pinned to "any external" follows its entry.
            // `bindings` allows one flexible entry per profile, so there is
            // at most one capture to follow.
            if updated.mainDisplay == .anyExternal, captured.count == 1 {
                updated.mainDisplay = captured[0]
            }
        } else {
            let externals = updated.entries.indices.filter {
                if case .edid = updated.entries[$0].matcher { return true }
                return false
            }
            // Two "any external" entries would fight over every external, and
            // the Edit form and the save form refuse to create them; this
            // toggle must not be the way around that.
            guard externals.count <= 1 else { return .blockedSeveralExternals }
            for index in externals {
                if updated.mainDisplay == updated.entries[index].matcher {
                    updated.mainDisplay = .anyExternal
                }
                updated.entries[index].matcher = .anyExternal
            }
        }
        var catalog = profiles
        catalog[i] = updated
        guard save(catalog) == .saved else { return .failedToSave }
        return isCurrentlyFlexible ? .madeSpecific : .madeFlexible
    }

    /// Validation outcomes for profile-mutating calls. Distinct from
    /// ApplyOutcome — those describe what happened at apply time, these
    /// describe whether the save itself was accepted.
    enum SaveResult: Equatable {
        case saved
        case failedToSave
        /// Saved, but displays the user had selected were gone by the time Save
        /// was pressed. A distinct case rather than a payload on `.saved`
        /// because Swift lets `case .saved:` match a case *with* a payload, so
        /// every call site would stay free to ignore it — which is the silence
        /// this exists to end.
        case savedWithMissingDisplays(count: Int)
        case rejectedEmpty                      // no entries to save
        case rejectedEmptyName                  // nothing left after sanitising
        case rejectedDuplicateName(String)      // another profile holds the name
        case rejectedNotFound                   // the profile is no longer in the store
        case rejectedMultipleAnyExternal        // more than one `.anyExternal` entry
        /// The catalog already holds `maximumProfiles`. Saving one more would
        /// report success, and the next load would cut the newest profile
        /// off again, so the add is refused instead.
        case rejectedTooManyProfiles
    }

    /// The limit text in English, which is also the key of its translations
    /// in the string catalog. The CLI prints it as is; the app's views name
    /// the same key as a literal so the extractor sees it.
    nonisolated static var profileLimitMessage: String {
        "VibeRes keeps at most \(maximumProfiles) profiles. Delete one to make room for a new one."
    }

    /// How many of the user's selected displays are no longer attached.
    ///
    /// `nonisolated` because it is set arithmetic; ProfileStore is @MainActor
    /// and tests would otherwise have to cross an actor boundary to count.
    nonisolated static func missingSelections(
        selection: [CGDirectDisplayID: ProfileMatchKind],
        liveDisplayIDs: Set<CGDirectDisplayID>
    ) -> Int {
        // Only selected-but-gone counts. A live display the user deliberately
        // left out is a choice, not a loss.
        selection.keys.filter { !liveDisplayIDs.contains($0) }.count
    }

    /// True if a list of entries contains more than one `.anyExternal` matcher.
    /// Multiple flexible externals cause conflicting applies (each entry
    /// matches every external, so the last entry "wins" after blinking
    /// through the earlier ones). The UI surfaces this as a hard error
    /// rather than letting users save a profile that visibly misbehaves.
    static func hasMultipleAnyExternal(_ entries: [Profile.Entry]) -> Bool {
        var seen = 0
        for e in entries {
            if case .anyExternal = e.matcher {
                seen += 1
                if seen > 1 { return true }
            }
        }
        return false
    }

    /// Replaces a profile's entries wholesale while preserving id/name/createdAt.
    /// Used by the inline Edit form so per-entry tweaks (resolution, Hz, HiDPI,
    /// matcher kind, removal) save in one shot rather than as a sequence of
    /// targeted mutations. Rejected when the list is empty or contains more
    /// than one `.anyExternal` matcher (the latter would cause conflicting
    /// applies at runtime).
    @discardableResult
    func replaceEntries(_ profile: Profile, with newEntries: [Profile.Entry]) -> SaveResult {
        guard !newEntries.isEmpty else { return .rejectedEmpty }
        guard !Self.hasMultipleAnyExternal(newEntries) else { return .rejectedMultipleAnyExternal }
        load()
        guard let i = profiles.firstIndex(where: { $0.id == profile.id }) else { return .rejectedNotFound }
        var updated = profiles[i]
        updated.entries = newEntries
        var catalog = profiles
        catalog[i] = updated
        return save(catalog)
    }

    /// Sets or clears the profile's global shortcut and saves.
    ///
    /// The store does not police clashes between shortcuts: whether a
    /// combination is free depends on macOS and on other apps, which only the
    /// app can ask, so `HotkeyCenter.problem(with:for:)` checks before anything
    /// reaches here.
    @discardableResult
    func setHotkey(_ hotkey: KeyCombo?, for id: UUID) -> SaveResult {
        load()
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return .rejectedNotFound }
        var catalog = profiles
        catalog[i].hotkey = hotkey
        return save(catalog)
    }

    /// How a live display gets bound: by role (any external) or by identity —
    /// built-in panels get `.builtIn`, everything else `.edid`. Shared by the
    /// entry loop and the main-display selection so the two can never drift.
    private static func matcher(for id: CGDirectDisplayID, kind: ProfileMatchKind) -> DisplayMatcher {
        switch kind {
        case .anyExternal:
            return .anyExternal
        case .specific:
            let identity = DisplayIdentity.capture(id)
            return CGDisplayIsBuiltin(id) != 0
                ? .builtIn(vendor: identity.vendor, model: identity.model, serial: identity.serial)
                : .edid(vendor: identity.vendor, model: identity.model, serial: identity.serial)
        }
    }

    /// Saves every connected display, as it is now, under `name`: the one-click
    /// "save what you have" the welcome tour offers. Each display is bound to
    /// that exact monitor and main is left alone, which is what the full form
    /// produces when the user changes nothing in it.
    @discardableResult
    func captureWholeSetup(name: String, displays: [DisplayInfo]) -> SaveResult {
        captureCurrent(
            name: name,
            displays: displays,
            selection: Dictionary(uniqueKeysWithValues: displays.map { ($0.id, .specific) })
        )
    }

    /// Captures the current state of selected displays as a new profile.
    /// `selection` decides which physical displays to include and how to bind
    /// each entry — by EDID (specific) or by role (any external).
    @discardableResult
    func captureCurrent(
        name: String,
        displays: [DisplayInfo],
        selection: [CGDirectDisplayID: ProfileMatchKind],
        mainSelection: CGDirectDisplayID? = nil
    ) -> SaveResult {
        let entries: [Profile.Entry] = displays.compactMap { info in
            guard let mode = info.currentMode else { return nil }
            guard let kind = selection[info.id] else { return nil }
            let matcher = Self.matcher(for: info.id, kind: kind)
            return Profile.Entry(
                matcher: matcher,
                displayName: info.name,
                pointWidth: mode.width,
                pointHeight: mode.height,
                refreshHz: mode.refreshHz,
                isHiDPI: mode.isHiDPI,
                isVariableRefresh: info.isVariable(mode)
            )
        }
        guard !entries.isEmpty else { return .rejectedEmpty }
        guard !Self.hasMultipleAnyExternal(entries) else { return .rejectedMultipleAnyExternal }

        // The main pick must be one of the *saved* displays: a selection that
        // was unchecked (or unplugged) before Save has no entry to anchor to.
        // A display with no current mode produces no entry either (see the
        // loop above) — its matcher would have nothing to anchor a "main" to.
        var mainDisplay: DisplayMatcher?
        if let mainSelection,
           let kind = selection[mainSelection],
           let mainInfo = displays.first(where: { $0.id == mainSelection }),
           mainInfo.currentMode != nil {
            mainDisplay = Self.matcher(for: mainSelection, kind: kind)
        }
        // Report what the store actually did. `add` refuses a blank or
        // already-taken name, and swallowing that here is what let the CLI
        // print `saved profile` over an empty catalog.
        let outcome = add(Profile(name: name, entries: entries, mainDisplay: mainDisplay))
        guard outcome == .saved else { return outcome }

        // A monitor unplugged between opening the form and pressing Save is no
        // longer in `displays`, so its entry never gets built. Saying nothing
        // leaves the user a display short with no reason to suspect it.
        let missing = Self.missingSelections(
            selection: selection,
            liveDisplayIDs: Set(displays.map(\.id))
        )
        return missing > 0 ? .savedWithMissingDisplays(count: missing) : .saved
    }

    /// Outcome of applying a single profile entry. Lets the UI explain *what*
    /// actually happened — exact match, fallback to a different refresh rate
    /// or close size, or skipped because no display matched.
    struct ApplyOutcome {
        enum Status: Equatable {
            case applied                  // exact request honoured
            case appliedWithFallback      // got close, see fallback fields
            case alreadyApplied           // mode === current; nothing changed
            /// The closest mode is the one already running, though it is not
            /// what the entry asked for. Nothing is written, and it is not
            /// reported as the saved setting.
            case alreadyRunningFallback
            case skippedNoMatch           // nothing matched the matcher
            case skippedNoMode            // matched but no usable mode found
            /// Another entry of the profile names the same identity (identical
            /// twin monitors) and asks it for a different mode, whether one or
            /// both twins are connected: which display gets which cannot be
            /// told, so neither entry is applied.
            case skippedIndistinguishable
            /// The transaction refused this display. Carries the problem as
            /// a value so the UI can localise it; the CLI renders
            /// `englishDescription`.
            case failed(UserFacingProblem)
        }
        let displayName: String
        let matcherKind: MatcherKind
        let requestedSize: PointSize
        let requestedHz: Int?
        // Filled in once the transaction commits: an outcome is planned before
        // it is known whether the display took the mode.
        var appliedSize: PointSize?
        var appliedHz: Int?
        var status: Status
        /// Whether "VRR" belongs next to the requested and the applied rate.
        /// Set only where the display offers a fixed and a variable mode at
        /// that rate, so the copy matches the chips: ProMotion's 120 Hz is
        /// never called VRR, Adaptive Sync's variable 160 always is.
        var requestedVRR = false
        var appliedVRR = false
        /// Set on a `.skippedNoMode` outcome when the display lists modes but
        /// none is shown to be within the entry's known rate limit (a mode whose rate is not reported counts as not shown), so it had no safe one.
        var ceilingHz: Int?

        /// Slim mirror of DisplayMatcher kept on outcomes so summary copy can
        /// adapt to the matcher style without holding EDID identifiers in UI
        /// payloads. Crucially distinguishes `.anyExternal` from `.specific`,
        /// so a flexible profile with no external connected reads as "no
        /// external monitor connected" rather than the misleading
        /// "<savedName> not connected".
        enum MatcherKind {
            case specific      // .edid or .builtIn — bound to one identity
            case anyExternal
        }

        /// A mode in the `viberes` CLI's own form, "2560x1440 @60Hz VRR", the
        /// one `viberes list` prints and `viberes set` reads back; "?" when no
        /// size is known.
        static func cliMode(_ size: PointSize?, hz: Int?, vrr: Bool) -> String {
            guard let size else { return "?" }
            var parts = ["\(size.width)x\(size.height)"]
            if let hz { parts.append("@\(hz)Hz") }
            if vrr, hz != nil { parts.append("VRR") }
            return parts.joined(separator: " ")
        }

        private var appliedMode: String {
            Self.cliMode(appliedSize, hz: appliedHz, vrr: appliedVRR)
        }

        /// English summary for `viberes apply` and the log. Sizes and rates use
        /// the CLI's form, not `ModeFormat`: the UI note is `ApplyOutcomeNote`.
        var summary: String {
            switch status {
            case .applied:
                return "\(displayName) → \(appliedMode)"
            case .alreadyApplied:
                return "\(displayName) already at requested mode"
            case .alreadyRunningFallback:
                let req = Self.cliMode(requestedSize, hz: requestedHz, vrr: requestedVRR)
                return "\(displayName): wanted \(req), already running \(appliedMode) (closest available); left unchanged"
            case .appliedWithFallback:
                let req = Self.cliMode(requestedSize, hz: requestedHz, vrr: requestedVRR)
                return "\(displayName): wanted \(req), used \(appliedMode) (closest available)"
            case .skippedNoMatch:
                switch matcherKind {
                case .anyExternal: return "no external monitor connected"
                case .specific: return "\(displayName) not connected"
                }
            case .skippedNoMode:
                let size = Self.cliMode(requestedSize, hz: nil, vrr: false)
                if let ceilingHz {
                    return "\(displayName): no mode for \(size) at or below \(ceilingHz)Hz, the limit for this display; left unchanged"
                }
                return "\(displayName): no usable mode for \(size)"
            case .skippedIndistinguishable:
                return "\(displayName): cannot be told apart from an identical monitor; left unchanged"
            case .failed(let problem):
                return "\(displayName): \(problem.englishDescription)"
            }
        }

        var isProblem: Bool {
            switch status {
            case .applied, .alreadyApplied: return false
            case .appliedWithFallback, .alreadyRunningFallback, .skippedNoMatch, .skippedNoMode, .skippedIndistinguishable, .failed: return true
            }
        }

        /// True when this entry actually mutated display state. Used by
        /// auto-apply to suppress the "Applied 'Work'…" toast when nothing
        /// in fact changed (every display was already at its target mode).
        var didChange: Bool {
            switch status {
            case .applied, .appliedWithFallback: return true
            case .alreadyApplied, .alreadyRunningFallback, .skippedNoMatch, .skippedNoMode, .skippedIndistinguishable, .failed: return false
            }
        }
    }

    /// What applying a profile did: per-display mode outcomes plus, when the
    /// profile pins a main display, what happened to the arrangement.
    struct ProfileApplyResult {
        var outcomes: [ApplyOutcome]
        var mainChange: MainChangeOutcome?

        /// True when anything on screen actually changed. Auto-apply uses
        /// this to suppress "Applied…" toasts for no-op applies.
        var didChangeAnything: Bool {
            outcomes.contains(where: \.didChange) || mainChange?.didChange == true
        }
    }

    /// Outcome of the main-display phase. `nil` on ProfileApplyResult means
    /// the profile does not pin a main display at all.
    enum MainChangeOutcome: Equatable {
        case changed(displayName: String)            // committed and verified (F5)
        case changedButAdjusted(displayName: String) // committed, but read-back differs from the plan
        case alreadyMain
        case skippedNoMatch                          // matcher bound no active display
        case skippedAmbiguous(count: Int)            // matcher bound 2+ — intent unknowable
        case skippedMirrored                         // arrangement + mirroring is unmeasured
        case failed(UserFacingProblem)               // the origin transaction threw

        var didChange: Bool {
            switch self {
            case .changed, .changedButAdjusted: return true
            case .alreadyMain, .skippedNoMatch, .skippedAmbiguous, .skippedMirrored, .failed:
                return false
            }
        }

        /// English, Core-safe (the CLI prints it verbatim); localised copy
        /// lives in ApplyOutcomeNote.
        var problemSummary: String? {
            switch self {
            case .changed, .alreadyMain:
                return nil
            case .changedButAdjusted:
                return "main display set, but macOS adjusted the arrangement"
            case .skippedNoMatch:
                return "main display not changed: the saved display is not connected"
            case .skippedAmbiguous(let count):
                return "main display not changed: \(count) connected displays match"
            case .skippedMirrored:
                return "main display not changed: displays are mirrored"
            case .failed(let problem):
                return "main display not changed: \(problem.englishDescription)"
            }
        }
    }

    /// A display change decided but not yet committed, with the slot in the
    /// result it will fill once the transaction returns.
    private struct PlannedChange {
        let outcomeIndex: Int
        let display: CGDirectDisplayID
        let name: String
        let mode: CGDisplayMode
        let previous: CGDisplayMode?
        let isExact: Bool
        let isVariable: Bool
    }

    /// Called after a profile apply switched at least one display's mode.
    /// Same contract as `DisplayStore.onModeSwitch`.
    @ObservationIgnored
    var onModeSwitch: (() -> Void)?

    /// Test seam. Reconfiguring displays is the one thing a unit test must not
    /// really do; injecting the transaction lets a test assert that a
    /// three-monitor profile is one commit rather than three, and that partial
    /// failure is reported per display.
    @ObservationIgnored
    var applyBatch: ([ResolutionSwitcher.BatchChange], CGConfigureOption) throws
        -> ResolutionSwitcher.BatchOutcome = { try ResolutionSwitcher.applyBatch($0, scope: $1) }

    /// Test seams for the main-display phase — same rationale as `applyBatch`:
    /// the origin transaction and the live arrangement reads must be
    /// injectable, because a unit test must not rearrange the machine.
    @ObservationIgnored
    var applyOrigins: ([CGDirectDisplayID: CGPoint], CGConfigureOption) throws -> Void =
        { try ResolutionSwitcher.applyOrigins($0, scope: $1) }

    @ObservationIgnored
    var liveArrangement: () -> (main: CGDirectDisplayID, bounds: [CGDirectDisplayID: CGRect]) = {
        ResolutionSwitcher.currentArrangement()
    }

    @ObservationIgnored
    var isInMirrorSet: (CGDirectDisplayID) -> Bool = { CGDisplayIsInMirrorSet($0) != 0 }

    /// Whether a matcher names a live display. Injectable so tests can fake
    /// display identity.
    @ObservationIgnored
    var displayMatches: (DisplayMatcher, CGDirectDisplayID) -> Bool = { $0.matches($1) }

    /// The EDID identity of a live display, captured when a flexible entry is
    /// locked to it. Injectable for the same reason as `displayMatches`.
    @ObservationIgnored
    var displayIdentity: (CGDirectDisplayID) -> DisplayIdentity = { DisplayIdentity.capture($0) }

    /// The live displays each entry of `profile` binds to, in entry order.
    /// An "any external" entry never binds a display that a specific entry
    /// of the same profile names, so one display never gets two entries'
    /// modes, nor one in `excludedFromAnyExternal`.
    func bindings(
        of profile: Profile,
        to displays: [DisplayInfo],
        excludingFromAnyExternal excludedFromAnyExternal: Set<CGDirectDisplayID> = []
    ) -> [(entry: Profile.Entry, displays: [DisplayInfo])] {
        let named = Self.externalsNamed(by: profile.entries, in: displays, matches: displayMatches)
        let excluded = excludedFromAnyExternal.union(named)
        return profile.entries.map { entry in
            (entry, displays.filter { display in
                guard displayMatches(entry.matcher, display.id) else { return false }
                if case .anyExternal = entry.matcher { return !excluded.contains(display.id) }
                return true
            })
        }
    }

    /// Live displays that one of `entries` names with an `.edid` matcher.
    private static func externalsNamed(
        by entries: [Profile.Entry],
        in displays: [DisplayInfo],
        matches: (DisplayMatcher, CGDirectDisplayID) -> Bool
    ) -> Set<CGDirectDisplayID> {
        let named = entries.filter {
            if case .edid = $0.matcher { return true }
            return false
        }
        return Set(displays.map(\.id).filter { id in named.contains { matches($0.matcher, id) } })
    }

    /// True when another entry of the profile names the same identity as
    /// `entry` (identical twin monitors) and asks for a different mode. Which
    /// connected twin gets which mode cannot be known, even when only one of
    /// them is connected, so apply and preview leave them alone and say so
    /// instead of staging one display twice.
    ///
    /// Twins asked for one and the same mode are not ambiguous: either way
    /// both end up where the profile wants them.
    private static func isIndistinguishable(
        _ entry: Profile.Entry,
        in profile: Profile
    ) -> Bool {
        if case .anyExternal = entry.matcher { return false }
        return profile.entries.contains { other in
            other.matcher == entry.matcher && !other.asksSameMode(as: entry)
        }
    }

    /// Apply every entry of the profile to its matching live display, picking the
    /// best mode via the same scoring used by SetResolutionIntent. Returns a
    /// per-entry outcome so the UI can distinguish between success, fallback,
    /// and skip.
    ///
    /// All matched displays are committed in a single transaction, so the
    /// desktop goes straight from the old arrangement to the profile's, with no
    /// intermediate layout and one blank instead of one per monitor.
    @discardableResult
    func applyDetailed(
        _ profile: Profile,
        displays: [DisplayInfo],
        excludingFromAnyExternal excludedFromAnyExternal: Set<CGDirectDisplayID> = [],
        revert: RevertHistory? = nil
    ) -> ProfileApplyResult {
        var outcomes: [ApplyOutcome] = []
        // Collect pre-change snapshots so a single multi-display profile
        // apply can be undone with one Revert click.
        var batchSnapshot: [(id: CGDirectDisplayID, name: String, before: CGDisplayMode)] = []
        var seenForRevert: Set<CGDirectDisplayID> = []
        // Planned first, committed once. Nothing reaches WindowServer until
        // every entry of the profile has been scored.
        var planned: [PlannedChange] = []

        for (entry, matches) in bindings(of: profile, to: displays,
                                         excludingFromAnyExternal: excludedFromAnyExternal) {
            let mk: ApplyOutcome.MatcherKind = {
                if case .anyExternal = entry.matcher { return .anyExternal }
                return .specific
            }()
            if matches.isEmpty {
                outcomes.append(ApplyOutcome(
                    displayName: entry.displayName,
                    matcherKind: mk,
                    requestedSize: PointSize(width: entry.pointWidth, height: entry.pointHeight),
                    requestedHz: entry.refreshHz,
                    appliedSize: nil,
                    appliedHz: nil,
                    status: .skippedNoMatch
                ))
                continue
            }
            if Self.isIndistinguishable(entry, in: profile) {
                outcomes.append(ApplyOutcome(
                    displayName: entry.displayName,
                    matcherKind: mk,
                    requestedSize: PointSize(width: entry.pointWidth, height: entry.pointHeight),
                    requestedHz: entry.refreshHz,
                    appliedSize: nil,
                    appliedHz: nil,
                    status: .skippedIndistinguishable
                ))
                continue
            }
            for info in matches {
                let hz = entry.requestedHz(currentHz: info.currentMode?.refreshHz)
                guard let mode = bestMatch(on: info, entry: entry, refreshHz: hz) else {
                    outcomes.append(ApplyOutcome(
                        displayName: info.name,
                        matcherKind: mk,
                        requestedSize: PointSize(width: entry.pointWidth, height: entry.pointHeight),
                        requestedHz: hz,
                        appliedSize: nil,
                        appliedHz: nil,
                        status: .skippedNoMode,
                        ceilingHz: Self.skipCeiling(on: info, entry: entry)
                    ))
                    continue
                }
                // A display whose current mode cannot be read has no mode to
                // go back to, so Revert could not undo it. Left alone.
                guard info.currentMode != nil else {
                    outcomes.append(ApplyOutcome(
                        displayName: info.name,
                        matcherKind: mk,
                        requestedSize: PointSize(width: entry.pointWidth, height: entry.pointHeight),
                        requestedHz: hz,
                        appliedSize: nil,
                        appliedHz: nil,
                        status: .failed(.previousModeUnknown)
                    ))
                    continue
                }
                // If the picked mode is the display's current mode, switching
                // is a no-op at the system level — but still surface a status
                // so callers can distinguish "we did something" from "nothing
                // to do". Auto-apply uses this to suppress redundant toasts.
                let isAlready = mode.ioDisplayModeID == info.currentMode?.ioDisplayModeID
                let isExact = Self.isExact(mode, for: entry, refreshHz: hz, on: info)
                let labels = Self.vrrLabels(for: entry, refreshHz: hz, picked: mode, on: info)

                if isAlready {
                    outcomes.append(ApplyOutcome(
                        displayName: info.name,
                        matcherKind: mk,
                        requestedSize: PointSize(width: entry.pointWidth, height: entry.pointHeight),
                        requestedHz: hz,
                        appliedSize: PointSize(width: mode.width, height: mode.height),
                        appliedHz: mode.refreshHz,
                        status: isExact ? .alreadyApplied : .alreadyRunningFallback,
                        requestedVRR: labels.requested,
                        appliedVRR: labels.applied
                    ))
                    continue
                }

                // Everything else is a real change: reserve its place in the
                // result and stage it. The status here is provisional — the
                // merge below rewrites every planned index without exception,
                // so no `.failed` placeholder can reach a caller.
                planned.append(PlannedChange(
                    outcomeIndex: outcomes.count,
                    display: info.id,
                    name: info.name,
                    mode: mode,
                    previous: info.currentMode,
                    isExact: isExact,
                    isVariable: info.isVariable(mode)
                ))
                outcomes.append(ApplyOutcome(
                    displayName: info.name,
                    matcherKind: mk,
                    requestedSize: PointSize(width: entry.pointWidth, height: entry.pointHeight),
                    requestedHz: hz,
                    appliedSize: PointSize(width: mode.width, height: mode.height),
                    appliedHz: mode.refreshHz,
                    status: .failed(.other("not attempted")),
                    requestedVRR: labels.requested,
                    appliedVRR: labels.applied
                ))
            }
        }

        // One transaction for the whole profile. Applying display by display
        // meant one full reconfiguration each: three monitors blanked three
        // times, and in between the desktop passed through layouts that match
        // no profile — which is also what made auto-apply retrigger on its own
        // intermediate states.
        if !planned.isEmpty {
            for change in planned {
                // Diagnostic logging — when apply silently fails the user has
                // zero visibility into why. Goes to Console.app under
                // sk.moravcik.VibeRes.
                Log.apply.info("apply \(DisplayLabel.label(for: change.display)): \(change.previous?.width ?? 0)×\(change.previous?.height ?? 0) → \(change.mode.width)×\(change.mode.height) @ \(change.mode.refreshHz ?? 0)Hz hidpi=\(change.mode.isHiDPI) vrr=\(change.isVariable) modeID=\(change.mode.ioDisplayModeID)", detail: change.name)
            }

            do {
                let result = try applyBatch(
                    planned.map { ResolutionSwitcher.BatchChange(display: $0.display, mode: $0.mode) },
                    .permanently
                )
                for change in planned {
                    // `applied` is checked first on purpose: two entries can
                    // match the same display, and if either staged, that
                    // display really did change.
                    if result.applied.contains(change.display) {
                        outcomes[change.outcomeIndex].status = change.isExact ? .applied : .appliedWithFallback
                        if let previous = change.previous, seenForRevert.insert(change.display).inserted {
                            batchSnapshot.append((change.display, change.name, previous))
                        }
                        Log.apply.info("apply \(DisplayLabel.label(for: change.display)): SUCCESS", detail: change.name)
                    } else {
                        let failure = result.rejected[change.display] ?? .applyMode(.failure)
                        outcomes[change.outcomeIndex].status = .failed(.switchFailed(failure))
                        let reason = failure.userFacingDescription
                        outcomes[change.outcomeIndex].appliedSize = nil
                        outcomes[change.outcomeIndex].appliedHz = nil
                        outcomes[change.outcomeIndex].appliedVRR = false
                        Log.apply.error("apply \(DisplayLabel.label(for: change.display)): REJECTED — \(reason)", detail: change.name)
                    }
                }
            } catch {
                // The commit itself failed, so not one of the staged displays
                // changed. Reporting anything as applied here would leave the
                // user with a success message and an unchanged desktop.
                Log.apply.error("apply: transaction failed with \(String(describing: error))")
                for change in planned {
                    outcomes[change.outcomeIndex].status = .failed(error.asUserFacingProblem)
                    outcomes[change.outcomeIndex].appliedSize = nil
                    outcomes[change.outcomeIndex].appliedHz = nil
                    outcomes[change.outcomeIndex].appliedVRR = false
                }
            }
        }

        if outcomes.contains(where: { $0.status == .applied || $0.status == .appliedWithFallback }) {
            onModeSwitch?()
        }

        // Phase 2 — main display. Ordered after the mode transaction: modes
        // change sizes in points, and only the *post-mode* live arrangement is
        // guaranteed to be a consistent layout to translate (F2). Stale
        // geometry could describe gaps the window server has never been
        // measured on.
        var mainChange: MainChangeOutcome?
        var previousMainID: CGDirectDisplayID?
        if let matcher = profile.mainDisplay {
            mainChange = applyMainDisplay(matcher, displays: displays,
                                          previousMain: &previousMainID)
        }

        // Revert undoes "the last profile apply" rather than the last
        // individual switch within it — and only records displays that
        // actually moved, so it never offers to restore one that never changed.
        // A main-only change (all modes already at target) must still arm it.
        if !batchSnapshot.isEmpty || previousMainID != nil, let revert = revert {
            revert.recordBatch(batchSnapshot, beforeMain: previousMainID)
        }
        return ProfileApplyResult(outcomes: outcomes, mainChange: mainChange)
    }

    /// Resolves the profile's main matcher against the live arrangement and,
    /// when it binds to exactly one active display that is not already main,
    /// commits a full-coverage origin translation and verifies it (F5).
    private func applyMainDisplay(
        _ matcher: DisplayMatcher,
        displays: [DisplayInfo],
        previousMain: inout CGDirectDisplayID?
    ) -> MainChangeOutcome {
        let live = liveArrangement()
        let activeIDs = Array(live.bounds.keys)

        switch MainDisplayPlanner.resolveTarget(matcher, activeIDs: activeIDs) {
        case .noMatch:
            return .skippedNoMatch
        case .ambiguous(let count):
            return .skippedAmbiguous(count: count)
        case .target(let target):
            guard target != live.main else { return .alreadyMain }
            // Arrangement combined with mirroring is a spike unknown; leave
            // it alone rather than find out on a user's machine.
            guard !activeIDs.contains(where: isInMirrorSet) else { return .skippedMirrored }
            guard let plan = MainDisplayPlanner.plan(bounds: live.bounds, target: target) else {
                return .skippedNoMatch
            }

            let name = displays.first(where: { $0.id == target })?.name ?? "display \(target)"
            Log.apply.info("main display: \(live.main) → \(target) (\(DisplayLabel.label(for: target))), \(plan.count) origins", detail: name)
            do {
                try applyOrigins(plan, .permanently)
            } catch {
                Log.apply.error("main display: transaction failed — \(String(describing: error))")
                return .failed(error.asUserFacingProblem)
            }
            previousMain = live.main

            // F5: the return code is not evidence — read the arrangement back.
            let after = liveArrangement()
            if after.main == target, MainDisplayPlanner.verified(plan: plan, actualBounds: after.bounds) {
                return .changed(displayName: name)
            }
            Log.apply.error("main display: committed but read-back differs from the plan (F5)")
            return .changedButAdjusted(displayName: name)
        }
    }

    /// Backward-compat wrapper that converts the result into a flat problem list.
    @discardableResult
    func apply(_ profile: Profile, displays: [DisplayInfo]) -> [String] {
        let result = applyDetailed(profile, displays: displays)
        var problems = result.outcomes.filter(\.isProblem).map(\.summary)
        if let main = result.mainChange, let summary = main.problemSummary {
            problems.append(summary)
        }
        return problems
    }

    /// Returns the saved profile that best fits the current display set, or
    /// nil if none of the saved profiles can fully match.
    ///
    /// Hierarchy (CSS-style specificity — *more specific wins*):
    ///   3 points per `.edid` external entry  (locked to one physical monitor)
    ///   2 points per `.builtIn` entry        (the laptop's own panel)
    ///   1 point  per `.anyExternal` entry    (role-based, any external)
    ///
    /// Tie-breaker: more recently saved profile wins (`createdAt desc`).
    ///
    /// Why specificity beats coverage: when both "Work" (Built-in + Q3279
    /// EDID-locked) and "Presentation" (Built-in + any external) match the
    /// same setup, the user's intent is "Work — that's *my* desk". Picking
    /// the flexible variant would override their precise saved layout with
    /// a generic fallback.
    func profileMatchingExactly(
        _ liveDisplays: [DisplayInfo],
        excludingFromAnyExternal excludedFromAnyExternal: Set<CGDirectDisplayID> = []
    ) -> Profile? {
        let liveIDs = Set(liveDisplays.map(\.id))
        let scored: [(Profile, Int)] = profiles.compactMap { profile in
            guard !profile.entries.isEmpty else { return nil }

            var matchedIDs: Set<CGDirectDisplayID> = []

            // Every entry must bind to at least one live display, and every
            // live display must be covered. Auto-apply must not run a profile
            // that would leave extra monitors untouched.
            for (_, matches) in bindings(of: profile, to: liveDisplays,
                                         excludingFromAnyExternal: excludedFromAnyExternal) {
                guard !matches.isEmpty else { return nil }
                matchedIDs.formUnion(matches.map(\.id))
            }
            guard matchedIDs == liveIDs else { return nil }

            // Specificity score — higher = more "this exact setup".
            let score = profile.entries.reduce(0) { acc, entry in
                acc + Self.specificity(of: entry.matcher)
            }
            return (profile, score)
        }

        return scored.sorted { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            return lhs.0.createdAt > rhs.0.createdAt
        }.first?.0
    }

    /// An auto-apply that changed something, for the popover's note.
    struct AutoApplyRecord: Equatable {
        let profileName: String
        let date: Date
    }

    /// The last auto-apply that changed something; the popover says so if it
    /// opens soon after.
    private(set) var lastAutoApply: AutoApplyRecord?

    /// Applies the profile `profileForAutoApply` picks for `displays`, if
    /// any. The app reaches it through `autoApply(for:)` when the display set
    /// changes or a wake settles (`DisplayStore.onAutoApplyNeeded`), never
    /// from a view.
    @discardableResult
    func autoApply(
        to displays: [DisplayInfo],
        revert: RevertHistory? = nil,
        now: Date = Date()
    ) -> ProfileApplyResult? {
        guard let match = profileForAutoApply(displays) else {
            Log.autoApply.info("autoApply: no matching profile, skipping")
            return nil
        }
        Log.autoApply.info("autoApply: invoking applyDetailed across \(displays.count) display(s)", detail: "profile '\(match.name)'")
        let result = applyDetailed(match, displays: displays,
                                   excludingFromAnyExternal: knownExternals(in: displays),
                                   revert: revert)
        Log.autoApply.info("autoApply: outcomes=\(result.outcomes.count) didChange=\(result.didChangeAnything)")
        if result.didChangeAnything {
            lastAutoApply = AutoApplyRecord(profileName: match.name, date: now)
        }
        return result
    }

    /// Auto-apply as the app runs it on a display change. Like a profile from
    /// the popover, Revert takes it back, and the countdown of a size picked
    /// just before the dock cannot time out into what it set.
    @discardableResult
    func autoApply(for store: DisplayStore, now: Date = Date()) -> ProfileApplyResult? {
        let result = autoApply(to: store.displays, revert: store.revert, now: now)
        if result?.didChangeAnything == true {
            store.endPendingConfirmation()
        }
        return result
    }

    /// The profile auto-apply picks when the display set changes: an exact
    /// match, in which a flexible ("any external") entry stands in only for
    /// an external that no saved profile names as a specific monitor.
    ///
    /// A flexible profile is for a monitor nobody saved, such as a projector
    /// or a meeting-room TV. Without this rule it also took over known
    /// monitors: with the built-in and only the LG of a three-display desk
    /// connected, 'Presentation' (saved with an Acer) gave the LG the Acer's
    /// 1920x1080. Applying a flexible profile by hand still works on any
    /// external that profile does not name itself.
    func profileForAutoApply(_ liveDisplays: [DisplayInfo]) -> Profile? {
        profileMatchingExactly(liveDisplays, excludingFromAnyExternal: knownExternals(in: liveDisplays))
    }

    /// Live displays that a saved profile names as a specific monitor.
    private func knownExternals(in displays: [DisplayInfo]) -> Set<CGDirectDisplayID> {
        Self.externalsNamed(by: profiles.flatMap(\.entries), in: displays, matches: displayMatches)
    }

    /// Per-entry specificity weight. Exposed for tests.
    static func specificity(of matcher: DisplayMatcher) -> Int {
        switch matcher {
        case .edid:        return 3   // locked to one physical external
        case .builtIn:     return 2   // locked to the (single) built-in panel
        case .anyExternal: return 1   // any external, role-based fallback
        }
    }

    /// True when applying the profile right now would change nothing:
    /// every entry binds to at least one connected display, every display it
    /// binds to is already at the entry's saved mode, and — when the profile
    /// pins a main display — that display is currently main. This is what
    /// the pill bar highlights as "active": the profile the desktop is
    /// actually in, as opposed to one that merely *could* be applied.
    func isCurrentState(_ profile: Profile, displays: [DisplayInfo]) -> Bool {
        guard !profile.entries.isEmpty else { return false }

        for (entry, matches) in bindings(of: profile, to: displays) {
            guard !matches.isEmpty else { return false }
            for info in matches {
                guard let current = info.currentMode,
                      current.width == entry.pointWidth,
                      current.height == entry.pointHeight,
                      entry.requestedHz(currentHz: current.refreshHz).map({ $0 == current.refreshHz }) ?? true,
                      current.isHiDPI == entry.isHiDPI,
                      // Variable 160 and fixed 160 are different states, or
                      // the pill would light up for the one not saved.
                      Self.honoursKind(current, for: entry, on: info)
                else { return false }
            }
        }

        if let main = profile.mainDisplay {
            let matches = displays.filter { main.matches($0.id) }
            guard matches.count == 1, matches[0].isMain else { return false }
        }
        return true
    }

    /// Compute a "what would happen" preview without mutating any display.
    /// Used by the hover tooltip and the partial-match confirmation panel so
    /// the user sees the exact set of changes before committing.
    func previewApply(_ profile: Profile, against displays: [DisplayInfo]) -> ProfileApplyPreview {
        var rows: [ProfileApplyPreview.Row] = []
        var touchedIDs: Set<CGDirectDisplayID> = []

        for (entry, matches) in bindings(of: profile, to: displays) {
            if matches.isEmpty {
                rows.append(ProfileApplyPreview.Row(
                    id: UUID(),
                    displayName: entry.displayName,
                    action: .skippedNotConnected,
                    savedWidth: entry.pointWidth,
                    savedHeight: entry.pointHeight,
                    savedHz: entry.refreshHz,
                    savedIsHiDPI: entry.isHiDPI
                ))
                continue
            }
            if Self.isIndistinguishable(entry, in: profile) {
                rows.append(ProfileApplyPreview.Row(
                    id: UUID(),
                    displayName: entry.displayName,
                    action: .skippedIndistinguishable,
                    savedWidth: entry.pointWidth,
                    savedHeight: entry.pointHeight,
                    savedHz: entry.refreshHz,
                    savedIsHiDPI: entry.isHiDPI
                ))
                continue
            }
            for info in matches {
                touchedIDs.insert(info.id)
                let hz = entry.requestedHz(currentHz: info.currentMode?.refreshHz)
                guard let mode = bestMatch(on: info, entry: entry, refreshHz: hz) else {
                    rows.append(ProfileApplyPreview.Row(
                        id: UUID(),
                        displayName: info.name,
                        action: .skippedNoMode,
                        savedWidth: entry.pointWidth,
                        savedHeight: entry.pointHeight,
                        savedHz: hz,
                        savedIsHiDPI: entry.isHiDPI,
                        ceilingHz: Self.skipCeiling(on: info, entry: entry)
                    ))
                    continue
                }
                // The same refusal `applyDetailed` makes, so the preview never
                // promises a switch that apply will not do.
                guard info.currentMode != nil else {
                    rows.append(ProfileApplyPreview.Row(
                        id: UUID(),
                        displayName: info.name,
                        action: .skippedNoMode,
                        savedWidth: entry.pointWidth,
                        savedHeight: entry.pointHeight,
                        savedHz: hz,
                        savedIsHiDPI: entry.isHiDPI,
                        modeUnreadable: true
                    ))
                    continue
                }
                let isAlready = mode.ioDisplayModeID == info.currentMode?.ioDisplayModeID
                let isExact = Self.isExact(mode, for: entry, refreshHz: hz, on: info)
                let labels = Self.vrrLabels(for: entry, refreshHz: hz, picked: mode, on: info)
                let action: ProfileApplyPreview.Row.Action = {
                    if isAlready {
                        // Report what the display is actually at right now,
                        // not what the entry asked for. For .anyExternal
                        // entries targeting a high resolution (e.g. saved
                        // from a 4K monitor) on a 1080p external, the picked
                        // mode is the closest available — saying "already at
                        // 2880×1620" when the display is at 1920×1080 is a
                        // user-facing lie.
                        return .alreadyApplied(
                            currentWidth: mode.width,
                            currentHeight: mode.height,
                            currentHz: mode.refreshHz,
                            currentIsHiDPI: mode.isHiDPI
                        )
                    }
                    if isExact { return .willApplyExact }
                    return .willApplyFallback(
                        targetWidth: mode.width,
                        targetHeight: mode.height,
                        targetHz: mode.refreshHz
                    )
                }()
                rows.append(ProfileApplyPreview.Row(
                    id: UUID(),
                    displayName: info.name,
                    action: action,
                    savedWidth: entry.pointWidth,
                    savedHeight: entry.pointHeight,
                    savedHz: hz,
                    savedIsHiDPI: entry.isHiDPI,
                    savedVRR: labels.requested,
                    targetVRR: labels.applied
                ))
            }
        }

        let untouched = displays.filter { !touchedIDs.contains($0.id) }.map(\.name)
        return ProfileApplyPreview(rows: rows, untouched: untouched)
    }

    /// `refreshHz` is the entry's rate as resolved for one display
    /// (`Profile.Entry.requestedHz`), not the raw saved value.
    ///
    /// The entry's refresh kind only breaks ties, so a variable entry gets
    /// the VRR twin where there is one and the closest fixed mode where there
    /// is not; a fixed entry gets the fixed twin.
    private func bestMatch(on info: DisplayInfo, entry: Profile.Entry, refreshHz: Int?) -> CGDisplayMode? {
        Self.bestMode(info.modes, current: info.currentMode, entry: entry,
                      refreshHz: refreshHz, isVariable: info.isVariable)
    }

    /// Modes the entry may take: all of them, or for an `.anyExternal` entry
    /// with a known limit (`Profile.Entry.requestedHz`: the lower of the saved
    /// and the running rate, or whichever is known) only those no faster than
    /// it. Under that limit a mode whose rate CoreGraphics does not report
    /// cannot be shown to be slow enough, so only the running mode itself
    /// passes. With neither rate known there is no limit and every mode stays.
    static func candidateModes<Mode: DisplayModeProtocol>(
        _ modes: [Mode], current: Mode?, entry: Profile.Entry
    ) -> [Mode] {
        guard let ceiling = entry.ceilingHz(currentHz: current?.refreshHz) else { return modes }
        return modes.filter { mode in
            if let hz = mode.refreshHz { return hz <= ceiling }
            return mode.ioDisplayModeID == current?.ioDisplayModeID
        }
    }

    static func bestMode<Mode: DisplayModeProtocol>(
        _ modes: [Mode], current: Mode?, entry: Profile.Entry, refreshHz: Int?,
        isVariable: (Mode) -> Bool = { _ in false }
    ) -> Mode? {
        ModeScoring.bestMatch(
            in: candidateModes(modes, current: current, entry: entry),
            request: ModeScoring.Request(
                width: entry.pointWidth,
                height: entry.pointHeight,
                refreshHz: refreshHz,
                preferHiDPI: entry.isHiDPI,
                preferVariable: entry.isVariableRefresh
            ),
            isVariable: isVariable
        )
    }

    /// The rate that made an entry skip a display: set only when the display
    /// lists modes and the ceiling left none of them.
    static func skipCeiling(on info: DisplayInfo, entry: Profile.Entry) -> Int? {
        guard !info.modes.isEmpty else { return nil }
        return entry.ceilingHz(currentHz: info.currentMode?.refreshHz)
    }

    /// The picked mode is what the entry asked for: size, rate, scale and
    /// refresh kind.
    static func isExact(
        _ mode: CGDisplayMode,
        for entry: Profile.Entry,
        refreshHz hz: Int?,
        on info: DisplayInfo
    ) -> Bool {
        mode.width == entry.pointWidth
            && mode.height == entry.pointHeight
            && (hz == nil || hz == mode.refreshHz)
            && mode.isHiDPI == entry.isHiDPI
            && honoursKind(mode, for: entry, on: info)
    }

    private static func honoursKind(_ mode: CGDisplayMode, for entry: Profile.Entry, on info: DisplayInfo) -> Bool {
        VariableRefresh.honoursKind(
            wantsVariable: entry.isVariableRefresh,
            modeIsVariable: info.isVariable(mode),
            modeHasTwin: info.hasTwin(mode)
        )
    }

    /// When to say "VRR" next to the requested and the picked rate: only
    /// where this display offers both kinds, so a ProMotion profile, or a
    /// variable one on a display without VRR, reads as it always has.
    private static func vrrLabels(
        for entry: Profile.Entry,
        refreshHz hz: Int?,
        picked mode: CGDisplayMode,
        on info: DisplayInfo
    ) -> (requested: Bool, applied: Bool) {
        let requested = entry.isVariableRefresh && info.offersBothKinds(
            width: entry.pointWidth, height: entry.pointHeight,
            isHiDPI: entry.isHiDPI, refreshHz: hz
        )
        return (requested, info.isVRRTwin(mode))
    }
}
