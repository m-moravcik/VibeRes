import CoreGraphics
import Foundation

/// How a profile entry binds to a live display when applied. Three flavours
/// cover the realistic use-cases without exposing "matcher" jargon to the user.
enum DisplayMatcher: Hashable {
    /// Default. Locked to one specific physical monitor by EDID identifiers.
    /// "Office Desk" — applies only when the same Q3279WG5B is connected.
    case edid(vendor: UInt32, model: UInt32, serial: UInt32)

    /// Match any non-built-in display. Lets a profile travel — useful for
    /// "Presentation" mode where you want a fixed point-size on whatever
    /// external monitor (projector, TV, hotel screen) happens to be hooked up.
    case anyExternal

    /// Match the built-in display by its EDID. We always know the built-in
    /// is the same physical panel, but storing identity keeps the matcher
    /// uniform and re-bindable across MacBook trades-in.
    case builtIn(vendor: UInt32, model: UInt32, serial: UInt32)

    /// Returns true if this matcher would bind to the given live display.
    func matches(_ id: CGDirectDisplayID) -> Bool {
        switch self {
        case let .edid(vendor, model, serial):
            return CGDisplayVendorNumber(id) == vendor
                && CGDisplayModelNumber(id) == model
                && CGDisplaySerialNumber(id) == serial
        case .anyExternal:
            return CGDisplayIsBuiltin(id) == 0
        case let .builtIn(vendor, model, serial):
            return CGDisplayIsBuiltin(id) != 0
                && CGDisplayVendorNumber(id) == vendor
                && CGDisplayModelNumber(id) == model
                && CGDisplaySerialNumber(id) == serial
        }
    }
}

/// Codable representation of DisplayMatcher. Includes a "kind" discriminator
/// and the EDID fields. Backwards compatible: when reading old Profile.Entry
/// JSON that lacks `matcher`, the decoder synthesises an `.edid` matcher from
/// the legacy displayVendor/Model/Serial fields.
extension DisplayMatcher: Codable {
    private enum Kind: String, Codable {
        case edid, anyExternal, builtIn
    }

    private enum CodingKeys: String, CodingKey {
        case kind, vendor, model, serial
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(Kind.self, forKey: .kind)
        switch kind {
        case .edid:
            self = .edid(
                vendor: try c.decode(UInt32.self, forKey: .vendor),
                model: try c.decode(UInt32.self, forKey: .model),
                serial: try c.decode(UInt32.self, forKey: .serial)
            )
        case .anyExternal:
            self = .anyExternal
        case .builtIn:
            self = .builtIn(
                vendor: try c.decode(UInt32.self, forKey: .vendor),
                model: try c.decode(UInt32.self, forKey: .model),
                serial: try c.decode(UInt32.self, forKey: .serial)
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .edid(vendor, model, serial):
            try c.encode(Kind.edid, forKey: .kind)
            try c.encode(vendor, forKey: .vendor)
            try c.encode(model, forKey: .model)
            try c.encode(serial, forKey: .serial)
        case .anyExternal:
            try c.encode(Kind.anyExternal, forKey: .kind)
        case let .builtIn(vendor, model, serial):
            try c.encode(Kind.builtIn, forKey: .kind)
            try c.encode(vendor, forKey: .vendor)
            try c.encode(model, forKey: .model)
            try c.encode(serial, forKey: .serial)
        }
    }
}

/// A named, multi-display resolution preset. "Office Desk" — both monitors;
/// "Presentation" — built-in + any external; "Code Mode" — just the built-in.
struct Profile: Identifiable, Codable, Hashable {
    var id: UUID
    var name: String
    var entries: [Entry]
    var createdAt: Date
    /// Which display should become main (host the menu bar) when this profile
    /// is applied. `nil` — the default and the value every pre-0.9 profile
    /// decodes to — means the arrangement is never touched. Resolved against
    /// live displays at apply time and honoured only when it binds to exactly
    /// one of them; no geometry is stored.
    var mainDisplay: DisplayMatcher?
    /// Global keyboard shortcut that applies this profile from any app. `nil`
    /// (the default, and what every earlier profile decodes to) registers
    /// nothing: shortcuts exist only once the user records one.
    var hotkey: KeyCombo?

    private enum CodingKeys: String, CodingKey {
        case id, name, entries, createdAt, mainDisplay, hotkey
    }

    /// Reads a profile leniently: what this version cannot read is dropped
    /// and counted in the decoder's `CatalogDecodeReport`, never fatal to the
    /// catalog (VISION: "a field the app cannot read is dropped, never the
    /// whole catalog"). Only a profile with no id, no name, or entries none
    /// of which can be read is refused, and then only that profile.
    init(from decoder: Decoder) throws {
        let report = CatalogDecodeReport.of(decoder)
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        // One entry with a matcher kind from a newer version, or a hand-edit
        // typo, costs that entry rather than the profile.
        let lenient = try c.decode([Lenient<Entry>].self, forKey: .entries)
        entries = lenient.compactMap(\.value)
        if !lenient.isEmpty, entries.isEmpty {
            throw DecodingError.dataCorruptedError(
                forKey: .entries, in: c,
                debugDescription: "none of the profile's entries could be read"
            )
        }
        // The date only breaks auto-apply ties, so an unreadable one sorts
        // last rather than costing the profile.
        createdAt = Self.lenientField(Date.self, .createdAt, in: c, report: report) ?? .distantPast
        mainDisplay = Self.lenientField(DisplayMatcher.self, .mainDisplay, in: c, report: report)
        hotkey = Self.lenientField(KeyCombo.self, .hotkey, in: c, report: report)
    }

    /// The field's value, or `nil` when it is absent, `null`, or unreadable;
    /// only the last counts as dropped.
    private static func lenientField<T: Decodable>(
        _ type: T.Type,
        _ key: CodingKeys,
        in c: KeyedDecodingContainer<CodingKeys>,
        report: CatalogDecodeReport?
    ) -> T? {
        do {
            return try c.decodeIfPresent(type, forKey: key)
        } catch {
            report?.dropped += 1
            return nil
        }
    }

    /// Per-display target. The matcher decides which live display this entry
    /// applies to; the resolution fields decide what mode to switch it into.
    struct Entry: Codable, Hashable {
        var matcher: DisplayMatcher
        /// Snapshotted localized name at save time, for UI display only
        /// (e.g. shown in error messages and the save dialog preview).
        var displayName: String
        var pointWidth: Int
        var pointHeight: Int
        var refreshHz: Int?
        var isHiDPI: Bool
        /// Saved from a variable refresh (VRR) mode. `false` is "fixed or
        /// unknown": every entry written before VRR support decodes to it,
        /// and `VariableRefresh.honoursKind` treats it accordingly, so those
        /// profiles behave exactly as they did.
        var isVariableRefresh: Bool

        // Backward compatibility: old JSON had displayVendor/Model/Serial as
        // top-level fields and no `matcher`. Detect that shape and rebuild.
        private enum CodingKeys: String, CodingKey {
            case matcher, displayName, pointWidth, pointHeight, refreshHz, isHiDPI
            case variableRefresh
            // Legacy keys:
            case displayVendor, displayModel, displaySerial
        }

        init(
            matcher: DisplayMatcher,
            displayName: String,
            pointWidth: Int,
            pointHeight: Int,
            refreshHz: Int?,
            isHiDPI: Bool,
            isVariableRefresh: Bool = false
        ) {
            self.matcher = matcher
            self.displayName = displayName
            self.pointWidth = pointWidth
            self.pointHeight = pointHeight
            self.refreshHz = refreshHz
            self.isHiDPI = isHiDPI
            self.isVariableRefresh = isVariableRefresh
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // Validate untrusted inputs from a JSON file that may have been
            // hand-edited or come from a different version of the app.
            let rawName = try c.decode(String.self, forKey: .displayName)
            self.displayName = String(rawName.prefix(256))
            let w = try c.decode(Int.self, forKey: .pointWidth)
            let h = try c.decode(Int.self, forKey: .pointHeight)
            // Hard ceiling derived from current largest commercially-available
            // display panels — anything beyond is almost certainly corrupt.
            self.pointWidth = max(1, min(w, 16384))
            self.pointHeight = max(1, min(h, 16384))
            self.refreshHz = try c.decodeIfPresent(Int.self, forKey: .refreshHz).map { max(1, min($0, 1000)) }
            self.isHiDPI = try c.decode(Bool.self, forKey: .isHiDPI)
            self.isVariableRefresh = try c.decodeIfPresent(Bool.self, forKey: .variableRefresh) ?? false

            if let m = try c.decodeIfPresent(DisplayMatcher.self, forKey: .matcher) {
                self.matcher = m
            } else {
                // Legacy format — synthesise an .edid matcher from the loose fields.
                let vendor = try c.decode(UInt32.self, forKey: .displayVendor)
                let model = try c.decode(UInt32.self, forKey: .displayModel)
                let serial = try c.decode(UInt32.self, forKey: .displaySerial)
                self.matcher = .edid(vendor: vendor, model: model, serial: serial)
            }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(matcher, forKey: .matcher)
            try c.encode(displayName, forKey: .displayName)
            try c.encode(pointWidth, forKey: .pointWidth)
            try c.encode(pointHeight, forKey: .pointHeight)
            try c.encodeIfPresent(refreshHz, forKey: .refreshHz)
            try c.encode(isHiDPI, forKey: .isHiDPI)
            // Written only when true, so a fixed entry stays byte-for-byte the
            // JSON every earlier version reads and writes.
            if isVariableRefresh {
                try c.encode(true, forKey: .variableRefresh)
            }
        }

        /// Whether two entries ask for the same mode, whatever display they
        /// name.
        func asksSameMode(as other: Entry) -> Bool {
            pointWidth == other.pointWidth && pointHeight == other.pointHeight
                && refreshHz == other.refreshHz && isHiDPI == other.isHiDPI
                && isVariableRefresh == other.isVariableRefresh
        }

        /// The refresh rate to ask of one live display, given the rate it
        /// runs at right now.
        ///
        /// A locked entry was saved on this very panel, so its rate is known
        /// to work there. An `.anyExternal` rate was measured on whatever
        /// monitor was attached at save time, and CoreGraphics lists rates a
        /// link cannot carry (a 4K TV behind a USB-C→HDMI adapter lists 60 Hz
        /// and goes dark on it). So the external's current rate, which macOS
        /// remembers per display, is the ceiling: applying such a profile
        /// never pushes a display faster than it already runs.
        func requestedHz(currentHz: Int?) -> Int? {
            guard case .anyExternal = matcher else { return refreshHz }
            switch (refreshHz, currentHz) {
            case let (saved?, current?): return min(saved, current)
            case let (saved, current): return saved ?? current
            }
        }

        /// The fastest rate a mode may have for this entry to take it on the
        /// display that runs at `currentHz` now, or nil when nothing bounds it.
        /// It is the same limit `requestedHz` asks for: the lower of the saved
        /// and the running rate, or whichever of them is known.
        ///
        /// `requestedHz` only biases the scoring, and size outweighs rate
        /// there: with 1920×1080 at 60 Hz saved and a 30 Hz display offering
        /// 1280×720 at 30 Hz and 1920×1080 at 60 Hz, the 60 Hz mode scores
        /// better. So the ceiling is applied to the candidates, not the score.
        func ceilingHz(currentHz: Int?) -> Int? {
            guard case .anyExternal = matcher else { return nil }
            return requestedHz(currentHz: currentHz)
        }
    }

    /// True when applying this profile would touch any display currently connected.
    func hasMatchingDisplay(in displays: [DisplayInfo]) -> Bool {
        entries.contains { entry in
            displays.contains { entry.matcher.matches($0.id) }
        }
    }

    /// One-line description for tooltips: "Built-in only" / "Built-in + any external" /
    /// "Built-in + Q3279WG5B" so users can hover a pill and see what it'll touch.
    /// Default name offered when saving a new profile.
    ///
    /// Names the hardware rather than counting profiles: "Built-in + LG
    /// UltraFine" is something the user can accept or tweak, where "Setup 2"
    /// forces them to retype the field to get any meaning out of it.
    static func suggestedName(displayNames: [String], existingNames: Set<String>) -> String {
        let base: String
        switch displayNames.count {
        case 0:
            base = "New profile"
        case 1:
            base = displayNames[0]
        default:
            let joined = displayNames.joined(separator: " + ")
            // Profile pills are narrow; past ~30 characters the name is
            // truncated anyway, so collapse to the first display plus a count.
            base = joined.count <= 30
                ? joined
                : "\(displayNames[0]) +\(displayNames.count - 1)"
        }

        guard existingNames.contains(base) else { return base }
        // Start at 2: the unsuffixed name is conceptually the first.
        var suffix = 2
        while existingNames.contains("\(base) \(suffix)") { suffix += 1 }
        return "\(base) \(suffix)"
    }

    var humanSummary: String {
        let parts = entries.map { entry -> String in
            switch entry.matcher {
            case .builtIn: return "Built-in"
            case .anyExternal: return "any external"
            case .edid: return entry.displayName
            }
        }
        return parts.joined(separator: " + ")
    }

    init(
        id: UUID = UUID(),
        name: String,
        entries: [Entry],
        createdAt: Date = Date(),
        mainDisplay: DisplayMatcher? = nil,
        hotkey: KeyCombo? = nil
    ) {
        self.id = id
        self.name = name
        self.entries = entries
        self.createdAt = createdAt
        self.mainDisplay = mainDisplay
        self.hotkey = hotkey
    }
}

/// Counts what a lenient decode of the catalog had to leave out, so the store
/// can say so and keep the original file before anything is saved over it.
///
/// Travels in the decoder's `userInfo`, which is how a nested `init(from:)`
/// reports to whoever started the decode. `@unchecked Sendable` because
/// `userInfo` requires it: a decode runs synchronously on the caller's thread
/// and the report never outlives it.
final class CatalogDecodeReport: @unchecked Sendable {
    var dropped = 0

    nonisolated static let key = CodingUserInfoKey(rawValue: "sk.moravcik.VibeRes.catalogDecodeReport")!

    static func of(_ decoder: Decoder) -> CatalogDecodeReport? {
        decoder.userInfo[key] as? CatalogDecodeReport
    }
}

/// One element of an array decoded on its own: an element that fails yields
/// `nil` and is counted, instead of failing the whole array.
struct Lenient<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        do {
            value = try Value(from: decoder)
        } catch {
            CatalogDecodeReport.of(decoder)?.dropped += 1
            value = nil
        }
    }
}

/// Captures EDID identifiers we use to re-bind a Profile.Entry to a live CGDirectDisplayID
/// on apply. CGDisplaySerialNumber + Vendor + Model uniquely identify a physical display
/// on the user's setup, and survive USB-C reconnects.
struct DisplayIdentity: Hashable, Codable {
    let vendor: UInt32
    let model: UInt32
    let serial: UInt32

    static func capture(_ id: CGDirectDisplayID) -> DisplayIdentity {
        DisplayIdentity(
            vendor: CGDisplayVendorNumber(id),
            model: CGDisplayModelNumber(id),
            serial: CGDisplaySerialNumber(id)
        )
    }

    /// Identities shared by more than one attached display, each reported once.
    ///
    /// Two identical monitors — the common dual-monitor purchase — can report the
    /// same vendor, model and serial, and then a single `.edid` entry binds to
    /// both: `applyDetailed` applies each entry to every display its matcher
    /// accepts. 0.8.0 fixed the equivalent collision for `.anyExternal` by
    /// allowing one such entry per profile, but that remedy does not transfer
    /// here — these displays genuinely are indistinguishable, so the only honest
    /// response is to say so rather than to reject the profile.
    static func ambiguous(_ identities: [DisplayIdentity]) -> [DisplayIdentity] {
        var seen: [DisplayIdentity: Int] = [:]
        for identity in identities {
            seen[identity, default: 0] += 1
        }
        // Preserve first-appearance order so a warning lists them predictably.
        var reported: Set<DisplayIdentity> = []
        return identities.filter { identity in
            guard seen[identity, default: 0] > 1, !reported.contains(identity) else { return false }
            reported.insert(identity)
            return true
        }
    }
}
