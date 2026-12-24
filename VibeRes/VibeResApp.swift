import AppKit
import SwiftUI

@main
struct VibeResApp: App {
    @State private var displayStore: DisplayStore
    @State private var profileStore: ProfileStore
    @State private var updater: UpdaterProviding
    @State private var preferences: Preferences
    @State private var iconAnimator: MenuBarIconAnimator
    @State private var hotkeys: HotkeyCenter

    init() {
        #if DEBUG
        // Before anything with a side effect: the harness renders and exits,
        // and must not get as far as re-registering this build as a login item.
        if let output = ScreenshotHarness.requestedOutput {
            ScreenshotHarness.run(into: output)
        }
        if let output = MotionDemo.requestedOutput {
            MotionDemo.run(into: output)
        }
        if let output = ProfileDemo.requestedOutput {
            ProfileDemo.run(into: output)
        }
        if let output = SaveProfileDemo.requestedOutput {
            SaveProfileDemo.run(into: output)
        }
        #endif
        // First, so the debug log opt-in is in force before the stores below
        // log their first refresh.
        let prefs = Preferences(logSink: Self.debugLogSink)
        let info = Bundle.main.infoDictionary
        Log.app.info("launch: VibeRes \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?")), macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(Diagnostics.hardwareModel())")
        Self.installDisplayNamer()
        // The menu bar icon reacts to every resolution switch that went
        // through, from the menu or from a profile, manual or automatic.
        let iconAnimator = MenuBarIconAnimator()
        let displays = DisplayStore()
        let profiles = ProfileStore()
        displays.onModeSwitch = { [weak iconAnimator] in iconAnimator?.play() }
        profiles.onModeSwitch = { [weak iconAnimator] in iconAnimator?.play() }
        // Auto-apply belongs to the display change, not to the popover: run
        // from a view, it waited until the popover was next opened.
        displays.onAutoApplyNeeded = { [weak displays, weak profiles] in
            guard let displays, let profiles, prefs.autoApplyOnDisplayChange else { return }
            profiles.autoApply(for: displays)
        }
        // Global shortcuts. Nothing is registered until the user records one;
        // a unit-test host registers nothing at all, so a test run cannot take
        // the user's combinations from the installed app.
        let hotkeys = HotkeyCenter(registrar: CarbonHotkeyRegistrar())
        hotkeys.onPress = { [weak displays, weak profiles] owner in
            guard let displays, let profiles else { return }
            ShortcutActions.perform(owner, displays: displays, profiles: profiles)
        }
        if !Self.isUnitTestHost {
            HotkeySync.keepInSync(hotkeys, profiles: profiles, preferences: prefs)
            // The CLI saves to the same file; follow it, so the popover and
            // the shortcuts never act on a catalog read at launch.
            profiles.watchForExternalChanges()
            hotkeys.retryWhenAppsQuit(observing: NSWorkspace.shared, \.runningApplications)
        }
        // App Intents act through these same stores, so Revert in the popover
        // takes back what a Shortcut applied.
        IntentRuntime.displays = displays
        IntentRuntime.profiles = profiles
        _hotkeys = State(initialValue: hotkeys)
        _iconAnimator = State(initialValue: iconAnimator)
        _displayStore = State(initialValue: displays)
        _profileStore = State(initialValue: profiles)
        // Sparkle schedules its own checks; there is nothing to kick off here.
        _updater = State(initialValue: makeUpdaterController())
        // Re-register if a stored "launch at login" intent no longer matches
        // what SMAppService reports. Without this the setting can quietly stop
        // working — a replaced or moved bundle invalidates the registration and
        // the toggle just reads off, with nothing to notice the regression.
        prefs.launchAtLoginIntent = LoginItem.reconcile(storedIntent: prefs.launchAtLoginIntent)
        _preferences = State(initialValue: prefs)
    }

    /// The real log file, unless this launch only hosts the unit tests: their
    /// fixtures log too, and must not land in the file a bug report carries.
    static var debugLogSink: LogSink? {
        isUnitTestHost ? nil : .shared
    }

    /// True when this launch only hosts the unit tests.
    static var isUnitTestHost: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    /// Wires up the AppKit-backed display name resolver. Must run before any
    /// DisplayStore snapshot. Keeps the Core layer free of AppKit while still
    /// giving the GUI the same names System Settings → Displays shows.
    static func installDisplayNamer() {
        DisplayNamer.install { id in
            if let screen = NSScreen.screens.first(where: { s in
                let key = NSDeviceDescriptionKey("NSScreenNumber")
                return (s.deviceDescription[key] as? NSNumber)?.uint32Value == id
            }) {
                return screen.localizedName
            }
            return DisplayNamer.fallback(for: id)
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environment(displayStore)
                .environment(profileStore)
                .environment(\.updater, updater)
                .environment(updater.updateStatus)
                .environment(preferences)
                .environment(hotkeys)
                // Plural rules follow the app's language, not the system
                // locale; see Locale.appLanguage.
                .environment(\.locale, .appLanguage)
                .frame(minWidth: 280)
        } label: {
            MenuBarLabel(animator: iconAnimator)
        }
        .menuBarExtraStyle(.window)

        // Standard macOS Settings scene — opens via ⌘, from anywhere in
        // the app, including the footer's Settings… row. Categorised tabs
        // give the preferences surface room to grow without bloating the
        // menu-bar popover.
        Settings {
            SettingsView()
                .environment(displayStore)
                .environment(profileStore)
                .environment(\.updater, updater)
                .environment(updater.updateStatus)
                .environment(preferences)
                .environment(hotkeys)
                .environment(\.locale, .appLanguage)
        }
    }
}

/// The menu bar icon, redrawn for the animator's phase while a switch
/// animation plays.
private struct MenuBarLabel: View {
    let animator: MenuBarIconAnimator

    var body: some View {
        Image(nsImage: MenuBarIcon.image(at: animator.phase))
            .accessibilityLabel("VibeRes")
    }
}
