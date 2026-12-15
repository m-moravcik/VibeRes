"""Intent: the advisory check gives a trustworthy exit status. The "All" range
is evaluated, ordinary comparisons work, and any format the script does not
understand fails the run instead of passing it.

The fixture is a reduced copy of Sparkle's published advisory feed (some
fields dropped, summaries shortened). Run: python3 -m unittest discover -s scripts/tests
"""

import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location(
    "advisories", HERE.parent / "check-dependency-advisories.py"
)
advisories = importlib.util.module_from_spec(spec)
spec.loader.exec_module(advisories)

FEED = json.loads((HERE / "sparkle-advisories-2026-12-15.json").read_text())
PROJECT = (HERE.parent.parent / "project.yml").read_text()
APP_ONLY = """targets:
  VibeRes:
    type: application
    info:
      path: VibeRes/Info.plist
      properties:
        SUFeedURL: https://example.invalid/appcast.xml
        SUAllowsPackageUpdates: false
  VibeResUITests:
    type: bundle.ui-testing
"""
OTHER_TARGET_ONLY = """targets:
  VibeRes:
    type: application
    info:
      properties:
        SUFeedURL: https://example.invalid/appcast.xml
  VibeResUITests:
    type: bundle.ui-testing
    info:
      properties:
        SUAllowsPackageUpdates: false
"""
MITIGATED = APP_ONLY


def entry(version_range, patched="2.11.0", ghsa="GHSA-test"):
    return {
        "ghsa_id": ghsa,
        "severity": "high",
        "summary": "x",
        "vulnerabilities": [
            {
                "package": {"name": "Sparkle"},
                "vulnerable_version_range": version_range,
                "patched_versions": patched,
            }
        ],
    }


def run(feed, version, project=MITIGATED):
    return advisories.evaluate(feed, advisories.parse_version(version), project)


def exit_code(feed):
    with tempfile.NamedTemporaryFile("w", suffix=".json") as handle:
        json.dump(feed, handle)
        handle.flush()
        return advisories.main(["--advisories-file", handle.name])


class RealFeed(unittest.TestCase):
    def test_2_10_0_is_covered_by_the_open_ranges(self):
        hits, unevaluated = run(FEED, "2.10.0")
        self.assertEqual(unevaluated, [])
        text = " ".join(hits)
        self.assertIn("GHSA-rw5q-p75w-q253", text)  # <= 2.10.1
        self.assertIn("GHSA-gcjm-h3jh-p2vc", text)  # All, patched in 2.11

    def test_2_11_0_is_clear_with_the_package_mitigation(self):
        self.assertEqual(run(FEED, "2.11.0"), ([], []))

    def test_real_project_file_carries_the_mitigation(self):
        self.assertEqual(run(FEED, "2.11.0", project=PROJECT), ([], []))

    def test_mitigation_on_another_target_does_not_count(self):
        hits, unevaluated = run(FEED, "2.11.0", project=OTHER_TARGET_ONLY)
        self.assertEqual(unevaluated, [])
        self.assertEqual(len(hits), 1)
        self.assertIn("SUAllowsPackageUpdates", hits[0])

    def test_2_11_0_fails_when_the_package_mitigation_is_missing(self):
        hits, unevaluated = run(FEED, "2.11.0", project="")
        self.assertEqual(unevaluated, [])
        self.assertEqual(len(hits), 1)
        self.assertIn("SUAllowsPackageUpdates", hits[0])


class Comparisons(unittest.TestCase):
    def test_bounds(self):
        cases = [
            ("<= 2.10.1", "2.10.1", True),
            ("<= 2.10.1", "2.10.2", False),
            ("< 2.10.1", "2.10.1", False),
            (">= 2.2.0, <= 2.9.5", "2.2.0", True),
            (">= 2.2.0, <= 2.9.5", "2.1.9", False),
            (">= 2.2.0, <= 2.9.5", "2.9.6", False),
            ("= 2.5.0", "2.5.0", True),
            ("> 2.5.0", "2.5.0", False),
            ("<= 2.9.5", "2.10.0", False),  # numeric, not lexical
            ("<= 2.11", "2.11.0", True),  # short bound equals its zero-padded form
            ("< 2.11", "2.11.0", False),
            ("<= 2.11.0", "2.11", True),
        ]
        for version_range, version, expected in cases:
            with self.subTest(version_range=version_range, version=version):
                hits, unevaluated = run([entry(version_range)], version)
                self.assertEqual(unevaluated, [])
                self.assertEqual(bool(hits), expected)

    def test_all_range_pin_at_or_after_patch_is_clear(self):
        feed = [entry("All", "2.11")]
        self.assertEqual(run(feed, "2.11.0"), ([], []))
        self.assertEqual(run(feed, "2.12.0"), ([], []))
        self.assertEqual(len(run(feed, "2.10.9")[0]), 1)


class UnknownFormatNeverPasses(unittest.TestCase):
    def test_unsupported_range_is_unevaluated(self):
        for bad in ["~> 2.1", "whatever", "<= banana", "<= 2.11.x", "<= 2.11.0-beta.1"]:
            with self.subTest(bad=bad):
                hits, unevaluated = run([entry(bad)], "2.11.0")
                self.assertEqual(hits, [])
                self.assertEqual(len(unevaluated), 1)

    def test_unsupported_clause_is_not_hidden_by_an_earlier_false_one(self):
        hits, unevaluated = run([entry("< 2.0.0, ~> 1.0")], "2.11.0")
        self.assertEqual(hits, [])
        self.assertEqual(len(unevaluated), 1)

    def test_all_accepts_only_the_recorded_patch_note(self):
        note = "2.11 (and follow mitigations section)"
        self.assertEqual(run([entry("All", note, ghsa="GHSA-gcjm-h3jh-p2vc")], "2.11.0"), ([], []))
        _, unevaluated = run([entry("All", note, ghsa="GHSA-other")], "2.11.0")
        self.assertEqual(len(unevaluated), 1)

    def test_withdrawal_needs_a_timestamp(self):
        withdrawn = dict(entry("<= 99.0"), withdrawn_at="2026-01-02T03:04:05Z")
        self.assertEqual(run([withdrawn], "2.11.0"), ([], []))
        for bad in ["false", "yes", 0, True, "", "2026-02-30T12:00:00Z", "2026-01-02T...Z", "2026-01-02", "2026-01-02T03:04:05"]:
            with self.subTest(bad=bad):
                hits, unevaluated = run([dict(entry("<= 99.0"), withdrawn_at=bad)], "2.11.0")
                self.assertEqual((hits, len(unevaluated)), ([], 1))

    def test_all_with_unsupported_patch_is_unevaluated(self):
        for patched in [
            "no fix yet", None, "2.10.2, 2.11.1", "2.11-beta.2", "2.11.0-beta.2",
            "2.10.2 (2.11 users need 2.11.1)", "2.11 (and follow mitigations section)",
        ]:
            with self.subTest(patched=patched):
                _, unevaluated = run([entry("All", patched)], "2.11.0")
                self.assertEqual(len(unevaluated), 1)

    def test_missing_range_package_or_shape_is_unevaluated(self):
        no_package = entry("<= 1.0")
        del no_package["vulnerabilities"][0]["package"]
        for bad in [entry(None), {"ghsa_id": "G", "vulnerabilities": []}, no_package, "text", {}]:
            with self.subTest(bad=str(bad)[:40]):
                _, unevaluated = run([bad], "2.11.0")
                self.assertEqual(len(unevaluated), 1)

    def test_pin_with_a_suffix_is_refused(self):
        with self.assertRaises(advisories.Unevaluable):
            advisories.parse_version("2.11.0-beta.2")

    def test_main_exit_codes(self):
        self.assertEqual(exit_code([entry("~> 9")]), 1)
        self.assertEqual(exit_code([entry("< 2.0.0, ~> 1.0")]), 1)
        self.assertEqual(exit_code([entry("<= 99.0.0")]), 1)
        self.assertEqual(exit_code([entry("<= 1.0.0")]), 0)

    def test_evaluate_rejects_a_feed_that_is_not_a_list(self):
        _, unevaluated = run({}, "2.11.0")
        self.assertEqual(len(unevaluated), 1)

    def test_main_rejects_a_feed_that_is_not_a_list(self):
        self.assertEqual(exit_code({}), 1)
        self.assertEqual(exit_code({"message": "Not Found"}), 1)
        for scalar in [None, 0, True, "text"]:
            with self.subTest(scalar=scalar):
                self.assertEqual(exit_code(scalar), 1)

    def test_main_rejects_an_unreadable_feed_file(self):
        self.assertEqual(advisories.main(["--advisories-file", "/nonexistent/feed.json"]), 1)


if __name__ == "__main__":
    unittest.main()
