"""Intent: the advisory check gives a trustworthy exit status (VIBE-7, part
"aktualizacie"): the "All" range is evaluated, ordinary comparisons work, and a
format the script does not know fails the run instead of passing it.

The fixture is the live Sparkle advisory feed as read on 2026-12-15.
Run: python3 -m unittest discover -s scripts/tests
"""

import importlib.util
import json
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location(
    "advisories", HERE.parent / "check-dependency-advisories.py"
)
advisories = importlib.util.module_from_spec(spec)
spec.loader.exec_module(advisories)

FEED = json.loads((HERE / "sparkle-advisories-2026-12-15.json").read_text())


def entry(version_range, patched="2.11.0", ghsa="GHSA-test"):
    return {
        "ghsa_id": ghsa,
        "severity": "high",
        "summary": "x",
        "vulnerabilities": [
            {"vulnerable_version_range": version_range, "patched_versions": patched}
        ],
    }


def run(feed, version):
    return advisories.evaluate(feed, advisories.parse_version(version))


class RealFeed(unittest.TestCase):
    def test_2_10_0_is_covered_by_the_open_ranges(self):
        hits, unevaluated = run(FEED, "2.10.0")
        self.assertEqual(unevaluated, [])
        ids = " ".join(hits)
        self.assertIn("GHSA-rw5q-p75w-q253", ids)  # <= 2.10.1
        self.assertIn("GHSA-gcjm-h3jh-p2vc", ids)  # All, patched in 2.11

    def test_2_11_0_is_clear(self):
        self.assertEqual(run(FEED, "2.11.0"), ([], []))

    def test_the_all_range_alone_flags_a_pin_below_its_patch(self):
        hits, _ = run([FEED[1]], "2.10.1")
        self.assertEqual(len(hits), 1)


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
        ]
        for version_range, version, expected in cases:
            with self.subTest(version_range=version_range, version=version):
                hits, unevaluated = run([entry(version_range)], version)
                self.assertEqual(unevaluated, [])
                self.assertEqual(bool(hits), expected)

    def test_all_range_pin_at_or_after_patch_is_clear(self):
        self.assertEqual(run([entry("All", "2.11 (mitigations)")], "2.11.0"), ([], []))
        self.assertEqual(run([entry("All", "2.11 (mitigations)")], "2.12.0"), ([], []))


class UnknownFormatNeverPasses(unittest.TestCase):
    def test_unknown_range_is_unevaluated(self):
        for bad in ["~> 2.1", "whatever", "<= banana"]:
            with self.subTest(bad=bad):
                hits, unevaluated = run([entry(bad)], "2.11.0")
                self.assertEqual(hits, [])
                self.assertEqual(len(unevaluated), 1)

    def test_all_without_readable_patch_is_unevaluated(self):
        _, unevaluated = run([entry("All", "no fix yet")], "2.11.0")
        self.assertEqual(len(unevaluated), 1)
        _, unevaluated = run([entry("All", None)], "2.11.0")
        self.assertEqual(len(unevaluated), 1)

    def test_missing_range_or_package_is_unevaluated(self):
        _, a = run([entry(None)], "2.11.0")
        _, b = run([{"ghsa_id": "G", "vulnerabilities": []}], "2.11.0")
        self.assertEqual((len(a), len(b)), (1, 1))

    def test_main_exits_nonzero_for_unknown_format_and_for_hits(self):
        import tempfile

        def exit_code(feed):
            with tempfile.NamedTemporaryFile("w", suffix=".json") as handle:
                json.dump(feed, handle)
                handle.flush()
                return advisories.main(["--advisories-file", handle.name])

        self.assertEqual(exit_code([entry("~> 9")]), 1)
        self.assertEqual(exit_code([entry("<= 99.0.0")]), 1)
        self.assertEqual(exit_code([entry("<= 1.0.0")]), 0)


if __name__ == "__main__":
    unittest.main()
