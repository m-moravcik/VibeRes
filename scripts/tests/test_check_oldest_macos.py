"""Intent: the check on the oldest supported macOS fails the release when a
test fails, when the tests do not run, when the app crashes or when the popover
is not under its menu bar icon, and says up front when the disk is too small
for the image.

The readings are taken from the check's own runs on macOS 15.7.7 (shortened);
the corner popover position is the one measured without the position fix.
Run: python3 -m unittest discover -s scripts/tests
"""

import importlib.util
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("oldest", HERE.parent / "check-oldest-macos.py")
oldest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(oldest)

SMALL = "icon=1334,0,40x24"
WIDE = "icon=1654,0,40x24"
PASSING_GUI = f"""\
External Display 1 → 1920x1200 @60Hz [id=11]
step opened pid=807 mode=1920x1200 {WIDE} window=1395,26,298x207 keep=no
step changed pid=807 mode=1600x1200 {SMALL} window=1075,26,298x251 keep=yes
step countdown-before-keep pid=807 mode=1600x1200 {SMALL} window=1075,26,298x251 keep=yes
step kept pid=807 mode=1600x1200 {SMALL} window=1075,26,298x207 keep=no
step kept-after-countdown pid=807 mode=1600x1200 {SMALL} window=1075,26,298x207 keep=no
step changed-for-timeout pid=807 mode=1920x1200 {WIDE} window=1395,26,298x367 keep=no
step countdown-before-timeout pid=807 mode=1920x1200 {WIDE} window=1395,26,298x251 keep=yes
step timed-out pid=807 mode=1600x1200 {SMALL} window=1075,26,298x207 keep=no
step changed-for-revert pid=807 mode=1920x1200 {WIDE} window=1395,26,298x367 keep=no
step countdown-before-revert pid=807 mode=1920x1200 {WIDE} window=1395,26,298x251 keep=yes
step reverted pid=807 mode=1600x1200 {SMALL} window=1075,26,298x207 keep=no
step changed-outside pid=807 mode=1920x1200 {WIDE} window=1395,26,298x207 keep=no
done
"""

PASSING_UNIT = "✔ Test run with 699 tests in 97 suites passed after 15.107 seconds.\n"
FAILING_UNIT = """\
✘ Test deliberatelyBroken() recorded an issue at ZzzBrokenTests.swift:4:5: Expectation failed: 1 + 1 == 3
✘ Test run with 700 tests in 97 suites failed after 12.895 seconds with 1 issue.
"""
CUT_OFF_UNIT = """\
◇ Test run started.
✔ Suite "captureWholeSetup" passed after 0.007 seconds.
◇ Test deliberatelyExits() started.
"""


class AppReadings(unittest.TestCase):
    def test_a_good_run_passes(self):
        self.assertEqual(oldest.judge_gui(PASSING_GUI), [])

    def test_a_popover_in_the_corner_fails(self):
        log = PASSING_GUI.replace(f"{SMALL} window=1075,26,298x251 keep=yes",
                                  f"{SMALL} window=0,833,298x367 keep=yes", 1)
        self.assertEqual(oldest.judge_gui(log), [
            "app: popover is not under the menu bar icon at step changed: "
            "icon 1334,0,40x24, popover 0,833,298x367"])

    def test_a_popover_aligned_with_the_icon_right_edge_passes(self):
        log = PASSING_GUI.replace(f"{WIDE} window=1395,26,298x207",
                                  "icon=766,0,40x24 window=507,26,298x207")
        self.assertEqual(oldest.judge_gui(log), [])

    def test_a_crash_fails(self):
        lines = PASSING_GUI.splitlines()[:6]
        lines += ["step changed-for-timeout pid=none mode=1920x1200 sk.moravcik.VibeRes is not running",
                  "crash VibeRes-2026-12-27-233204.ips"]
        failures = oldest.judge_gui("\n".join(lines))
        self.assertIn("the app crashed: VibeRes-2026-12-27-233204.ips", failures)
        self.assertIn("app: not running any more at step changed-for-timeout (crashed or quit)", failures)

    def test_steps_that_did_not_run_fail(self):
        steps = ["opened", "changed", "countdown-before-keep", "kept", "kept-after-countdown",
                 "changed-for-timeout", "countdown-before-timeout", "timed-out",
                 "changed-for-revert", "countdown-before-revert", "reverted", "changed-outside"]
        self.assertEqual(oldest.judge_gui(""), [f"app: step {step} did not run" for step in steps])


class UnitLog(unittest.TestCase):
    def test_a_passing_run(self):
        self.assertEqual(oldest.judge_unit(PASSING_UNIT, "0"), [])

    def test_a_failing_test_fails(self):
        self.assertIn("unit tests failed (exit status: 1)", oldest.judge_unit(FAILING_UNIT, "1"))

    def test_a_run_without_its_summary_did_not_run(self):
        self.assertEqual(oldest.judge_unit(CUT_OFF_UNIT, "1"),
                         ["unit tests did not run (exit status: 1)"])
        self.assertEqual(oldest.judge_unit("", ""),
                         ["unit tests did not run (exit status: none)"])


class DiskSpace(unittest.TestCase):
    def test_too_little_space_stops_before_the_download(self):
        with mock.patch.object(oldest, "free_gb", return_value=20.0), \
                mock.patch.object(oldest, "have_image", return_value=False), \
                mock.patch.object(oldest.subprocess, "run") as pull, \
                mock.patch.object(oldest, "say"):
            with self.assertRaisesRegex(oldest.SetupError, "free 19 GB more"):
                oldest.fetch_image("ghcr.io/cirruslabs/macos-sequoia-base:latest")
        pull.assert_not_called()


if __name__ == "__main__":
    unittest.main()
