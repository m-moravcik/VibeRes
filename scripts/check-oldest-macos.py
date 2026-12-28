#!/usr/bin/env python3
"""Try the app built from this checkout on the oldest macOS it supports.

    python3 scripts/check-oldest-macos.py             # keep the downloaded image
    python3 scripts/check-oldest-macos.py --delete    # remove it afterwards

It builds the app, the CLI and the unit tests, boots a throwaway copy of a
macOS virtual machine through Tart without a window, and there runs the unit
tests, the CLI (with a resolution change and its restore), the offscreen
screenshots and the real app (change, Keep, countdown, Revert). Everything
that clicks or changes a display happens inside the virtual machine.

Exit status 0: every check passed. 1: a check failed, or did not get to run.
2: the check could not start (missing tool, too little disk space, build).

Needs an Apple silicon Mac with Xcode, XcodeGen and Tart
(brew install openai/tools/tart). VIBERES_VM_IMAGE names another image, such
as a local mirror's. Results land in build/oldest-macos/results.
"""

import argparse
import json
import os
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import time
from pathlib import Path
from urllib.parse import quote

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build" / "oldest-macos"
SHARE = BUILD / "share"
RESULTS = BUILD / "results"
GUEST_SHARE = "/Volumes/My Shared Files/share"

# The image for each major version the app's minimum may name.
IMAGES = {"15": "ghcr.io/cirruslabs/macos-sequoia-base:latest"}
DOWNLOAD_GB = 25.5
IMAGE_GB = 31
# What a running clone writes on top of the image, with room to spare.
RUN_GB = 8
MEMORY_MB = 4096
DISPLAY = "1920x1200"
# Short of space, `tart pull` and `tart clone` silently delete other images.
TART_ENV = {"TART_NO_AUTO_PRUNE": "1"}

# The GUI steps in order: the display mode each must end in, and whether the
# Keep button must be showing (None: the step does not say).
GUI_STEPS = [
    ("opened", "1920x1200", False),
    ("changed", "1600x1200", None),
    ("countdown-before-keep", "1600x1200", True),
    ("kept", "1600x1200", False),
    ("kept-after-countdown", "1600x1200", False),
    ("changed-for-timeout", "1920x1200", None),
    ("countdown-before-timeout", "1920x1200", True),
    ("timed-out", "1600x1200", False),
    ("changed-for-revert", "1920x1200", None),
    ("countdown-before-revert", "1920x1200", True),
    ("reverted", "1600x1200", False),
    ("changed-outside", "1920x1200", False),
]
SHOTS = ["root", "detail", "save", "countdown", "settings-shortcuts", "hero"]


class SetupError(Exception):
    pass


# --- judging ---------------------------------------------------------------
# Each takes what the guest recorded and returns the failures. A missing
# reading is a failure: a check that did not run has not passed.

def judge_unit(log, status):
    failures = []
    failed = [line for line in log.splitlines() if line.startswith("✘")]
    failures += [f"unit tests: {line[:200]}" for line in failed[:10]]
    summary = re.search(r"Test run with (\d+) tests? in \d+ suites? (passed|failed)", log)
    if not summary or int(summary.group(1)) == 0:
        failures.append(f"unit tests did not run (exit status: {status or 'none'})")
    elif summary.group(2) != "passed" or status != "0":
        failures.append(f"unit tests failed (exit status: {status or 'none'})")
    return failures


def judge_cli(log):
    calls = re.findall(r"^\$ viberes (.*)\n((?:(?!\$ ).*\n)*?)\[exit (\d+)\]$", log, re.M)
    # The command, and what its output must name (None: it must report another
    # size than asked and exit non-zero).
    expected = [
        ("set 1 1920x1200", ""), ("list", ""), ("modes 1", "1600x1000"),
        ("current 1", "1920x1200"), ("profile save Before", ""),
        ("set 1 1600x1000", ""), ("current 1", "1600x1000"),
        ("profile apply Before", ""), ("current 1", "1920x1200"),
        ("set 1 9999x9999", None), ("current 1", "1920x1200"),
    ]
    if [call[0] for call in calls] != [command for command, _ in expected]:
        return [f"CLI did not run: {len(calls)} of {len(expected)} commands recorded"]
    failures = []
    for (command, output, status), (_, needed) in zip(calls, expected):
        if needed is None:
            if status == "0":
                failures.append(f"CLI `viberes {command}` exited 0 instead of reporting another size")
        elif status != "0":
            failures.append(f"CLI `viberes {command}` exited {status}: {output.strip()[:200]}")
        elif needed not in output:
            failures.append(f"CLI `viberes {command}` did not report {needed}: {output.strip()[:200]}")
    return failures


def judge_shots(status, names):
    failures = [] if status == "0" else [f"screenshots: the app exited with {status or 'no status'}"]
    missing = [f"{shot}-{scheme}.png" for shot in SHOTS for scheme in ("light", "dark")
               if f"{shot}-{scheme}.png" not in names]
    if missing:
        failures.append(f"screenshots not rendered: {', '.join(missing)}")
    return failures


def rect(text):
    """'x,y,WxH' as numbers, or None for 'none'."""
    match = re.fullmatch(r"(-?\d+),(-?\d+),(\d+)x(\d+)", text)
    return tuple(map(int, match.groups())) if match else None


def under_icon(icon, window):
    """Where the system itself opens a popover: just below the status item,
    with the left edges aligned, or the right edges near the screen's end."""
    (ix, iy, iw, ih), (wx, wy, ww, _) = icon, window
    return 0 <= wy - (iy + ih) <= 6 and (abs(wx - ix) <= 3 or abs((wx + ww) - (ix + iw)) <= 3)


def judge_gui(log):
    failures = [f"the app crashed: {name}" for name in re.findall(r"^crash (.+)$", log, re.M)]
    readings = {
        name: dict(field.split("=", 1) for field in rest.split() if "=" in field)
        for name, rest in re.findall(r"^step (\S+) (.*)$", log, re.M)
    }
    first_pid = None
    for name, mode, keep in GUI_STEPS:
        reading = readings.get(name)
        if reading is None:
            failures.append(f"app: step {name} did not run")
            continue
        pid = reading.get("pid", "none")
        first_pid = first_pid or pid
        if pid == "none" or pid != first_pid:
            failures.append(f"app: not running any more at step {name} (crashed or quit)")
            break
        if reading.get("mode") != mode:
            failures.append(f"app: step {name} left the display at {reading.get('mode')}, not {mode}")
        icon, window = rect(reading.get("icon", "")), rect(reading.get("window", ""))
        if icon is None or window is None:
            failures.append(f"app: no popover or status item at step {name}")
            continue
        if not under_icon(icon, window):
            failures.append(f"app: popover is not under the menu bar icon at step {name}: "
                            f"icon {reading['icon']}, popover {reading['window']}")
        if keep is not None and reading.get("keep") != ("yes" if keep else "no"):
            failures.append(f"app: step {name} {'lacks' if keep else 'still shows'} the Keep button")
    return failures


# --- running ---------------------------------------------------------------

def say(message):
    print(message, flush=True)


def run(command, log=None, **options):
    """Run a host command; a failure is a setup error naming its log."""
    if log:
        with open(log, "w") as out:
            done = subprocess.run(command, stdout=out, stderr=subprocess.STDOUT, **options)
        if done.returncode:
            raise SetupError(f"{command[0]} failed, see {log}")
        return ""
    done = subprocess.run(command, capture_output=True, text=True, **options)
    if done.returncode:
        raise SetupError(f"{' '.join(command[:3])} failed: {done.stderr.strip()[-500:]}")
    return done.stdout


def tart_home():
    return Path(os.environ.get("TART_HOME", Path.home() / ".tart"))


def free_gb():
    home = tart_home()
    while not home.exists():
        home = home.parent
    return shutil.disk_usage(home).free / 1e9


def have_image(image):
    # Read Tart's cache, not `tart list`: every Tart command except pull and
    # clone first removes unfinished downloads, so an interrupted pull could
    # never resume. The tag's link appears only once the image is complete.
    repository, _, tag = image.rpartition(":")
    host, _, path = repository.partition("/")
    return (tart_home() / "cache" / "OCIs" / quote(host, safe="") / path / tag).exists()


def fetch_image(image):
    free = free_gb()
    if have_image(image):
        if free < RUN_GB:
            raise SetupError(f"a run needs about {RUN_GB} GB free, this disk has {free:.0f} GB")
        say(f"Image {image} is already here.")
        return
    needed = IMAGE_GB + RUN_GB
    say(f"Image {image} is missing: a {DOWNLOAD_GB} GB download that takes about {IMAGE_GB} GB "
        f"on disk. With the run itself that needs {needed} GB free; this disk has {free:.0f} GB.")
    if free < needed:
        raise SetupError(f"free {needed - free:.0f} GB more and run again")
    insecure = ["--insecure"] if re.match(r"(127\.0\.0\.1|localhost)[:/]", image) else []
    if subprocess.run(["tart", "pull", *insecure, image]).returncode:
        raise SetupError(f"tart pull {image} failed; run again and it continues where it stopped")


def delete_image(image):
    # An unfinished download is not the image, and any `tart delete` would
    # remove it with no way to resume.
    if not image:
        say("--delete: the check ended before it chose an image; nothing was deleted.")
        return
    if not have_image(image):
        say("--delete: there is no downloaded image to delete.")
        return
    done = subprocess.run(["tart", "delete", image], capture_output=True, text=True)
    if done.returncode:
        say(f"warning: could not delete the image {image}: {done.stderr.strip()}")
    else:
        say(f"Deleted the image {image}.")


def xcodebuild(log, scheme, configuration, *arguments):
    run(["xcodebuild", "-project", "VibeRes.xcodeproj", "-scheme", scheme,
         "-configuration", configuration, "-destination", "platform=macOS,arch=arm64",
         "-derivedDataPath", str(BUILD / "dd"), "CODE_SIGN_IDENTITY=-",
         "CODE_SIGNING_REQUIRED=NO", "-quiet", *arguments], log=BUILD / log, cwd=ROOT)


def build():
    """Fill the share folder and return the app's minimum macOS major version."""
    say("Building the app, the CLI and the unit tests...")
    shutil.rmtree(SHARE, ignore_errors=True)
    shutil.rmtree(RESULTS, ignore_errors=True)
    (SHARE / "out").mkdir(parents=True)
    run(["xcodegen", "generate"], log=BUILD / "xcodegen.log", cwd=ROOT)
    xcodebuild("build-tests.log", "VibeRes", "Debug", "build-for-testing")
    xcodebuild("build-app.log", "VibeRes", "Release", "ENABLE_HARDENED_RUNTIME=NO", "build")
    xcodebuild("build-cli.log", "viberes-cli", "Release", "build")
    products = BUILD / "dd" / "Build" / "Products"
    run(["ditto", str(products / "Debug"), str(SHARE / "debug")])
    run(["ditto", str(products / "Release" / "VibeRes.app"), str(SHARE / "VibeRes.app")])
    shutil.copy2(products / "Release" / "viberes", SHARE / "viberes")

    files = run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], cwd=ROOT)
    for name in filter(None, files.split("\0")):
        if (ROOT / name).is_file():
            (SHARE / "src" / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / name, SHARE / "src" / name)

    developer = Path(run(["xcode-select", "-p"]).strip()) / "Platforms/MacOSX.platform/Developer"
    frameworks = SHARE / "xc" / "Frameworks"
    frameworks.mkdir(parents=True)
    for pattern in ("Library/Frameworks/*.framework", "Library/PrivateFrameworks/*.framework",
                    "usr/lib/*.dylib"):
        for item in developer.glob(pattern):
            run(["ditto", str(item), str(frameworks / item.name)])

    with open(SHARE / "VibeRes.app" / "Contents" / "Info.plist", "rb") as plist:
        minimum = plistlib.load(plist)["LSMinimumSystemVersion"]
    run(["swiftc", "-target", f"arm64-apple-macos{minimum}", "-o", str(SHARE / "ax"),
         str(ROOT / "scripts" / "oldest-macos" / "ax.swift")])
    shutil.copy2(ROOT / "scripts" / "oldest-macos" / "guest.sh", SHARE / "guest.sh")
    return minimum.split(".")[0]


class VM:
    """A throwaway clone of the image, stopped and deleted on the way out."""

    def __init__(self, image):
        self.image, self.name, self.process = image, f"viberes-check-{os.getpid()}", None

    def __enter__(self):
        run(["tart", "clone", self.image, self.name])
        try:
            # The image's own display stops at 1024x768, below the modes the
            # checks switch between.
            run(["tart", "set", self.name, "--memory", str(MEMORY_MB), "--display", DISPLAY])
            self.log = open(BUILD / "vm.log", "w")
            self.process = subprocess.Popen(
                ["tart", "run", self.name, "--no-graphics", "--no-audio", "--no-clipboard",
                 f"--dir=share:{SHARE}"],
                stdout=self.log, stderr=subprocess.STDOUT, start_new_session=True)
            self.wait()
        except BaseException:
            self.__exit__()
            raise
        return self

    def wait(self):
        deadline = time.monotonic() + 240
        while time.monotonic() < deadline:
            if self.process.poll() is not None:
                raise SetupError(f"the virtual machine ended early, see {BUILD / 'vm.log'}")
            try:
                if subprocess.run(["tart", "exec", self.name, "/usr/bin/true"],
                                  capture_output=True, timeout=20).returncode == 0:
                    return
            except subprocess.TimeoutExpired:
                pass
            time.sleep(3)
        raise SetupError("the virtual machine did not answer within 240 s")

    def phase(self, name, *arguments, timeout):
        say(f"In the virtual machine: {name}...")
        try:
            done = subprocess.run(
                ["tart", "exec", self.name, "/bin/zsh", f"{GUEST_SHARE}/guest.sh", name, *arguments],
                capture_output=True, text=True, timeout=timeout)
            (SHARE / "out" / f"{name}.exec.log").write_text(done.stdout + done.stderr)
        except subprocess.TimeoutExpired:
            say(f"  {name} did not finish within {timeout} s")

    def __exit__(self, *_):
        # A second interrupt must not leave the machine running.
        for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(number, signal.SIG_IGN)
        if self.process:
            subprocess.run(["tart", "stop", self.name], capture_output=True)
            try:
                self.process.wait(timeout=60)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
            self.log.close()
        if subprocess.run(["tart", "delete", self.name], capture_output=True).returncode:
            say(f"warning: could not delete {self.name}; remove it with: tart delete {self.name}")


def read(name):
    path = SHARE / "out" / name
    return path.read_text(errors="replace").strip() if path.exists() else ""


def check(image, major):
    with VM(image) as vm:
        vm.phase("setup", timeout=120)
        version = read("macos.txt")
        if version.split(".")[0] != major:
            raise SetupError(f"the image runs macOS {version or '?'}, the app's minimum is {major}")
        say(f"Guest: macOS {version}")
        vm.phase("unit", str(ROOT), timeout=480)
        vm.phase("cli", timeout=180)
        vm.phase("shots", timeout=240)
        vm.phase("gui", timeout=300)
    shots = SHARE / "out" / "shots"
    return {
        "unit tests": judge_unit(read("unit.log"), read("unit.status")),
        "command line": judge_cli(read("cli.log") + "\n"),
        "screenshots": judge_shots(read("shots.status"),
                                   {p.name for p in shots.glob("*.png")} if shots.exists() else set()),
        "app": judge_gui(read("gui.log")),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--delete", action="store_true",
                        help="remove the downloaded image afterwards")
    delete = parser.parse_args().delete
    os.environ.update(TART_ENV)

    def interrupted(number, _):
        raise KeyboardInterrupt
    for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(number, interrupted)

    image = None
    try:
        for tool in ("tart", "xcodegen", "xcodebuild"):
            if not shutil.which(tool):
                raise SetupError(f"{tool} is not installed (tart: brew install openai/tools/tart)")
        BUILD.mkdir(parents=True, exist_ok=True)
        major = build()
        if major not in IMAGES:
            raise SetupError(f"no image is named for macOS {major}; add it to IMAGES in this script")
        image = os.environ.get("VIBERES_VM_IMAGE") or IMAGES[major]
        fetch_image(image)
        results = check(image, major)
        shutil.copytree(SHARE / "out", RESULTS)
    except SetupError as error:
        say(f"error: {error}")
        return 2
    except KeyboardInterrupt:
        say("error: interrupted; nothing was checked")
        return 2
    finally:
        if delete:
            delete_image(image)

    say("")
    for name, failures in results.items():
        say(f"{'FAIL' if failures else 'ok  '}  {name}")
        for failure in failures:
            say(f"      {failure}")
    say(f"Logs and pictures: {RESULTS}")
    failed = any(results.values())
    say("FAILED: do not tag this release." if failed else f"PASSED on macOS {major}.")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
