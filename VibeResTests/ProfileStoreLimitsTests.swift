import Foundation
import Testing
@testable import VibeRes

/// `profiles.json` is read with `Data(contentsOf:)` on the main actor with no
/// size or count limit. It is the user's own file, so this is resilience rather
/// than a trust boundary — but a hand-edited or corrupted file should not be
/// able to stall launch or exhaust memory, and the app should say so instead of
/// hanging.
@Suite("Profile store limits")
struct ProfileStoreLimitsTests {
    @Test("An ordinary catalog is well inside the limit")
    func ordinaryFileAccepted() {
        #expect(ProfileStore.isWithinSizeLimit(bytes: 0))
        #expect(ProfileStore.isWithinSizeLimit(bytes: 64 * 1024))
    }

    @Test("An implausibly large file is refused before it is read")
    func hugeFileRefused() {
        #expect(!ProfileStore.isWithinSizeLimit(bytes: 64 * 1024 * 1024))
        // Right at the boundary: the limit itself is still acceptable.
        #expect(ProfileStore.isWithinSizeLimit(bytes: ProfileStore.maximumStoreBytes))
        #expect(!ProfileStore.isWithinSizeLimit(bytes: ProfileStore.maximumStoreBytes + 1))
    }

    @Test("Decoded catalogs are capped rather than trusted")
    func profileCountCapped() {
        let many = (0..<(ProfileStore.maximumProfiles + 25)).map {
            Profile(name: "P\($0)", entries: [])
        }
        let capped = ProfileStore.capped(many)
        #expect(capped.count == ProfileStore.maximumProfiles)
        // Keeps the first ones, so the cap is predictable rather than arbitrary.
        #expect(capped.first?.name == "P0")
    }

    @Test("A single profile cannot carry an unbounded number of entries")
    func entryCountCapped() {
        let entry = Profile.Entry(
            matcher: .anyExternal,
            displayName: "X",
            pointWidth: 1920,
            pointHeight: 1080,
            refreshHz: 60,
            isHiDPI: false
        )
        let bloated = Profile(
            name: "Bloated",
            entries: Array(repeating: entry, count: ProfileStore.maximumEntriesPerProfile + 10)
        )
        let capped = ProfileStore.capped([bloated])
        #expect(capped.first?.entries.count == ProfileStore.maximumEntriesPerProfile)
    }

    @Test("A catalog already within limits is returned untouched")
    func withinLimitsUnchanged() {
        let profiles = [Profile(name: "Desk", entries: []), Profile(name: "Travel", entries: [])]
        #expect(ProfileStore.capped(profiles).map(\.name) == ["Desk", "Travel"])
    }
}

/// VIBE-9 / PRD 4.9: the 201st profile used to be saved, reported as saved,
/// and cut off again by the next load (with the file copied aside).
@Suite("Profile limit on save")
@MainActor
struct ProfileLimitOnSaveTests {
    private func makeDirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VibeResTests-limit-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func catalog(count: Int) -> [Profile] {
        (0..<count).map { Profile(name: "Profile \($0)", entries: []) }
    }

    private func write(_ profiles: [Profile], to dir: URL) throws -> Data {
        let data = try JSONEncoder().encode(profiles)
        try data.write(to: dir.appendingPathComponent("profiles.json"))
        return data
    }

    private func files(in dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
    }

    @Test("The 201st profile is refused, the file stays byte for byte, and a reload still holds 200")
    func twoHundredAndFirstRefused() throws {
        let dir = makeDirectory()
        let original = try write(catalog(count: ProfileStore.maximumProfiles), to: dir)
        let store = ProfileStore(directory: dir)

        let result = store.add(Profile(name: "One too many", entries: []))

        #expect(result == .rejectedTooManyProfiles)
        #expect(try Data(contentsOf: dir.appendingPathComponent("profiles.json")) == original)
        #expect(try files(in: dir) == ["profiles.json"], "a refusal must not leave a kept copy behind")
        let reloaded = ProfileStore(directory: dir)
        #expect(reloaded.profiles.count == 200)
        #expect(reloaded.profiles.last?.name == "Profile 199")
        #expect(reloaded.lastError == nil)
    }

    @Test("The 200th profile is still accepted")
    func twoHundredthAccepted() throws {
        let dir = makeDirectory()
        _ = try write(catalog(count: ProfileStore.maximumProfiles - 1), to: dir)
        let store = ProfileStore(directory: dir)
        #expect(store.add(Profile(name: "Last one", entries: [])) == .saved)
        #expect(ProfileStore(directory: dir).profiles.count == 200)
    }

    @Test("At the limit, renaming and deleting still work, and the freed slot can be filled")
    func editsStillSaveAtTheLimit() throws {
        let dir = makeDirectory()
        _ = try write(catalog(count: ProfileStore.maximumProfiles), to: dir)
        let store = ProfileStore(directory: dir)

        var renamed = try #require(store.profiles.first)
        renamed.name = "Renamed"
        #expect(store.update(renamed) == .saved)
        #expect(ProfileStore(directory: dir).profiles.first?.name == "Renamed")

        #expect(store.delete(try #require(store.profiles.last)) == .saved)
        #expect(store.add(Profile(name: "Replacement", entries: [])) == .saved)
        let reloaded = ProfileStore(directory: dir)
        #expect(reloaded.profiles.count == 200)
        #expect(reloaded.profiles.first?.name == "Renamed")
        #expect(reloaded.profiles.last?.name == "Replacement")
    }

    @Test("A profile another process added counts toward the limit")
    func limitSeesOtherProcessWrites() throws {
        let dir = makeDirectory()
        _ = try write(catalog(count: ProfileStore.maximumProfiles - 1), to: dir)
        let store = ProfileStore(directory: dir)
        _ = try write(catalog(count: ProfileStore.maximumProfiles), to: dir)
        #expect(store.add(Profile(name: "Late", entries: [])) == .rejectedTooManyProfiles)
    }

    @Test("A file already over the limit is still copied aside once and trimmed to 200 as before")
    func overLimitFileKeepsBackupMechanism() throws {
        let dir = makeDirectory()
        let original = try write(catalog(count: ProfileStore.maximumProfiles + 1), to: dir)

        let store = ProfileStore(directory: dir)
        #expect(store.profiles.count == 200)
        #expect(store.lastError?.isCatalogReadProblem == true)
        let kept = try files(in: dir).filter { $0.hasPrefix(ProfileStore.keptCopyPrefix) }
        #expect(kept.count == 1)
        #expect(try Data(contentsOf: dir.appendingPathComponent(kept[0])) == original)

        _ = ProfileStore(directory: dir)
        #expect(try files(in: dir).filter { $0.hasPrefix(ProfileStore.keptCopyPrefix) }.count == 1)
    }

    @Test("The limit message names the number")
    func messageNamesLimit() {
        #expect(ProfileStore.profileLimitMessage.contains("200"))
    }
}
