#!/bin/zsh
# Runs only inside the check's virtual machine, one phase per call:
#   guest.sh <setup|unit|cli|shots|gui> [<source path of the build>]
# It records what happened and judges nothing: scripts/check-oldest-macos.py
# reads the files in out/ and decides.
# It rewrites the app's settings and privacy grants and clicks: never on a Mac.
if [[ $(sysctl -n kern.hv_vmm_present) != 1 ]]; then
    echo "refusing to run outside a virtual machine" >&2
    exit 2
fi
S="/Volumes/My Shared Files/share"; O="$S/out"; W=~/vr; V=$W/viberes; X=$W/ax
B=sk.moravcik.VibeRes
mkdir -p "$O" $W ~/Applications

setup() {
    cp "$S/viberes" "$S/ax" $W/
    # The image ships with SIP off, so the accessibility and screen capture
    # grants the check needs can be written into the guest's own database.
    local db="/Library/Application Support/com.apple.TCC/TCC.db" agent
    agent=$(ps -axo comm= | grep -m1 tart-guest-agent)
    for client in "$agent" /bin/zsh $X /opt/homebrew/bin/tart-guest-agent; do
        for service in Accessibility ScreenCapture PostEvent; do
            sudo sqlite3 "$db" "insert or replace into access(service,client,client_type,auth_value,auth_reason,auth_version,indirect_object_identifier,flags) values('kTCCService$service','$client',1,2,4,1,'UNUSED',0)"
        done
    done
    sudo killall tccd
    sleep 1
    defaults write $B VibeRes.OnboardingShown -bool YES
    defaults write $B VibeRes.ConfirmDisplayChanges -bool YES
    defaults write $B VibeRes.SimpleMode -bool NO
    defaults write $B VibeRes.LivePreviewEnabled -bool NO
    defaults write $B VibeRes.LivePreviewHintDismissed -bool YES
    defaults write $B VibeRes.DebugLogEnabled -bool YES
    defaults write $B SUEnableAutomaticChecks -bool NO
    sw_vers -productVersion > "$O/macos.txt"
}

# The tests read the project's own files at the path they were built from, and
# run inside their host app because the guest has no Xcode.
unit() {
    local source="$1" D=$W/debug F=$W/xc
    sudo mkdir -p "${source:h}"
    sudo ditto "$S/src" "$source"
    sudo chmod -R a+rX "${source:h}"
    ditto "$S/debug" $D
    ditto "$S/xc" $F
    env DYLD_FRAMEWORK_PATH="$F/Frameworks:$D:$D/PackageFrameworks" DYLD_LIBRARY_PATH="$F/Frameworks" \
        VIBERES_PROFILE_DIR=$W/test-profiles XCTestConfigurationFilePath="" \
        DYLD_INSERT_LIBRARIES="$F/Frameworks/libXCTestBundleInject.dylib" \
        XCTestBundlePath="$D/VibeRes.app/Contents/PlugIns/VibeResTests.xctest" \
        "$D/VibeRes.app/Contents/MacOS/VibeRes" > "$O/unit.log" 2>&1 &
    finish $! 300 "$O/unit.status"
}

# finish <pid> <seconds> <status file>: the exit status, or "timeout".
finish() {
    local i
    for i in {1..$2}; do
        kill -0 $1 2>/dev/null || { wait $1; echo $? > "$3"; return; }
        sleep 1
    done
    kill -9 $1
    echo timeout > "$3"
}

cli() {
    export VIBERES_PROFILE_DIR=$W/profiles
    mkdir -p $VIBERES_PROFILE_DIR
    r() { echo "\$ viberes $*"; $V "$@" 2>&1; echo "[exit $?]"; }
    {
        r set 1 1920x1200
        r list
        r modes 1
        r current 1
        r profile save Before
        r set 1 1600x1000
        r current 1
        r profile apply Before
        r current 1
        r set 1 9999x9999
        r current 1
    } > "$O/cli.log"
}

shots() {
    ditto "$S/debug" $W/debug
    VIBERES_SCREENSHOTS=$W/shots $W/debug/VibeRes.app/Contents/MacOS/VibeRes \
        -AppleLanguages "(en)" -VibeRes.OnboardingShown YES -VibeRes.SimpleMode NO \
        -VibeRes.LivePreviewEnabled NO -VibeRes.LivePreviewHintDismissed YES \
        -VibeRes.ConfirmDisplayChanges NO > "$O/shots.log" 2>&1 &
    finish $! 120 "$O/shots.status"
    mkdir -p "$O/shots"
    cp $W/shots/*.png "$O/shots/"
}

# One reading per step: the app's process, the display mode, and where the
# status item and the popover are.
step() {
    local pid mode
    pid=$(pgrep -x VibeRes | head -1)
    mode=$($V current 1 | grep -oE '[0-9]+x[0-9]+' | head -1)
    echo "step $1 pid=${pid:-none} mode=${mode:-none} $($X $B frames)"
}
press() { $X $B press "$@" AXButton; sleep ${PAUSE:-1.5}; }
# A change made in the display detail, from the popover's first page and back.
change() { press "×"; press "$1 by 1200"; }
# After some changes the popover is already back on its first page, where the
# countdown is; the reading that follows checks for Keep either way.
back() { press Back >/dev/null; }

# Waits until the app has put its status item in the menu bar.
started() {
    local i
    for i in {1..60}; do
        $X $B frames 2>/dev/null | grep -q 'icon=[0-9]' && break
        sleep 0.5
    done
    sleep 1
}

gui() {
    mkdir -p "$O/gui"
    {
        $V set 1 1920x1200
        ditto "$S/VibeRes.app" ~/Applications/VibeRes.app
        open ~/Applications/VibeRes.app --args -AppleLanguages "(en)"
        started
        $X $B menu
        sleep 1.5
        step opened
        change 1600;   step changed
        back;          step countdown-before-keep
        press Keep;    step kept
        sleep 14;      step kept-after-countdown
        change 1920;   step changed-for-timeout
        back;          step countdown-before-timeout
        sleep 15;      step timed-out
        change 1920;   step changed-for-revert
        back;          step countdown-before-revert
        press Revert;  step reverted
        $V set 1 1920x1200; sleep 2; step changed-outside
        # Only one picture, after the last step: a few seconds after a first
        # screen capture Sequoia opens a permission dialog that swallows clicks.
        screencapture -x "$O/gui/end.png"
        echo "done"
        for report in ~/Library/Logs/DiagnosticReports/*VibeRes*(N); do
            echo "crash ${report:t}"
            cp "$report" "$O/gui/"
        done
        for log in ~/Library/Logs/VibeRes/*.log(N); do cp "$log" "$O/gui/"; done
    } > "$O/gui.log" 2>&1
}

"$@"
