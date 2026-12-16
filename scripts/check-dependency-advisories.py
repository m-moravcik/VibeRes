#!/usr/bin/env python3
"""Fails when a pinned dependency is covered by a published security advisory.

VibeRes has exactly one third-party dependency, Sparkle, and it is pinned by
exact version — which is the right call for an updater, and also the reason
nothing tells you when an advisory lands against the pin. 2.9.4 sat three
advisories deep for over a month before a manual audit noticed.

Reads the pin out of project.yml, asks GitHub for that repository's advisories,
and compares. No dependencies beyond the standard library so it runs the same
way locally and in CI.

An advisory this script cannot evaluate (a range format it does not know, a
missing range, a feed that may be truncated) fails the run exactly like a hit:
"I could not tell" must never read as "all clear".

Usage:
  scripts/check-dependency-advisories.py           # check every pin
  GITHUB_TOKEN=... scripts/check-dependency-advisories.py   # higher rate limit
  scripts/check-dependency-advisories.py --advisories-file feed.json
      # evaluate a saved feed (a JSON list) instead of calling GitHub
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import urllib.error
import urllib.request
from datetime import datetime
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent

# Package pin in project.yml -> the GitHub repo whose advisories cover it.
# Explicit rather than derived from the URL so that a dependency added without
# a thought about this file shows up as a KeyError, not as silence.
PAGE_SIZE = 100

ADVISORY_SOURCES = {
    "https://github.com/sparkle-project/Sparkle": "sparkle-project/Sparkle",
}


NUMERIC_VERSION = re.compile(r"[0-9]+(\.[0-9]+)*")

# An advisory that is only "fixed" together with a setting of ours. The
# advisory's own text says the patched release is not enough on its own, so the
# audit also demands the setting while the pin is at or past the patch.
REQUIRED_SETTINGS = {
    "GHSA-gcjm-h3jh-p2vc": ("SUAllowsPackageUpdates", "false"),
}


class Unevaluable(ValueError):
    """Input in a shape this script does not understand. Fails the run."""


def parse_version(text: str) -> tuple[int, ...]:
    """'2.10.0' -> (2, 10, 0). Only complete numeric versions are understood:
    a suffix such as -beta.2 or a wildcard would otherwise be silently dropped
    and compared as if it were not there."""
    stripped = text.strip()
    if not NUMERIC_VERSION.fullmatch(stripped):
        raise Unevaluable(f"unsupported version {text!r}")
    return tuple(int(part) for part in stripped.split("."))


def compare(left: tuple[int, ...], right: tuple[int, ...]) -> int:
    """-1, 0 or 1; missing trailing components count as zero (2.11 == 2.11.0)."""
    width = max(len(left), len(right))
    left += (0,) * (width - len(left))
    right += (0,) * (width - len(right))
    return (left > right) - (left < right)


CLAUSE = re.compile(r"\s*(>=|<=|>|<|=)?\s*([0-9]+(?:\.[0-9]+)*)\s*")


def parse_clause(clause: str) -> tuple[str, tuple[int, ...]]:
    match = CLAUSE.fullmatch(clause)
    if not match:
        raise Unevaluable(f"cannot parse version clause: {clause!r}")
    return match.group(1) or "=", parse_version(match.group(2))


def holds(version: tuple[int, ...], operator: str, bound: tuple[int, ...]) -> bool:
    """One parsed comparator clause from a GitHub vulnerable_version_range."""
    order = compare(version, bound)
    return {
        ">=": order >= 0,
        "<=": order <= 0,
        ">": order > 0,
        "<": order < 0,
        "=": order == 0,
    }[operator]


# A bare "2.11" / "2.11.0", optionally followed by one parenthesised note. The
# note is only understood when it is exactly the one recorded for that
# advisory in PATCH_NOTES; any other condition may change who is fixed.
PATCH_FORM = re.compile(r"\s*([0-9]+(?:\.[0-9]+)*)\s*(?:\(([^()]*)\))?\s*")
PATCH_NOTES = {
    "GHSA-gcjm-h3jh-p2vc": "and follow mitigations section",
}


def covers(
    version: tuple[int, ...],
    version_range: str,
    patched_versions: str | None = None,
    understood_note: str | None = None,
) -> bool:
    """Whether the advisory's range includes the version.

    GitHub ranges are comma-separated clauses, all of which must hold; every
    clause is parsed before any is evaluated so that an unsupported one cannot
    hide behind an earlier false one. The literal "All" has no bounds, so it
    falls back to a single patched version.
    """
    if version_range.strip().lower() == "all":
        match = PATCH_FORM.fullmatch(patched_versions or "")
        if match and match.group(2) is not None and match.group(2).strip() != understood_note:
            match = None
        if not match:
            raise Unevaluable(
                f"range 'All' with unsupported patched version: {patched_versions!r}"
            )
        return compare(version, parse_version(match.group(1))) < 0
    clauses = [parse_clause(clause) for clause in version_range.split(",")]
    return all(holds(version, operator, bound) for operator, bound in clauses)


def app_info_properties(project_text: str) -> dict[str, str]:
    """The VibeRes app target's info.properties out of project.yml.

    Scoped to that one target: a setting on the UI-test target or anywhere else
    does not configure the shipped app's updater.
    """
    target = re.search(
        r"^targets:\n(?:.*\n)*?  VibeRes:\n((?:(?:    .*)?\n)*)", project_text, re.M
    )
    if not target:
        return {}
    info = re.search(r"^    info:\n(?:(?:      .*)?\n)*?      properties:\n((?:(?:        .*)?\n)*)", target.group(1), re.M)
    if not info:
        return {}
    properties: dict[str, str] = {}
    for line in info.group(1).splitlines():
        if pair := re.fullmatch(r"        ([A-Za-z0-9_]+):\s*(\S.*?)\s*", line):
            properties[pair.group(1)] = pair.group(2)
    return properties


def has_setting(project_text: str, key: str, value: str) -> bool:
    return app_info_properties(project_text).get(key) == value


def is_timestamp(text: str) -> bool:
    """A real date and time with a UTC marker or offset, as GitHub writes
    withdrawn_at. Z is rewritten because fromisoformat only takes it from 3.11."""
    if not re.fullmatch(r".+T.+(Z|[+-][0-9]{2}:[0-9]{2})", text):
        return False
    try:
        datetime.fromisoformat(re.sub(r"Z$", "+00:00", text))
    except ValueError:
        return False
    return True


def evaluate(
    advisories: object, version: tuple[int, ...], project_text: str = ""
) -> tuple[list[str], list[str]]:
    """(hits, unevaluated) for one pinned version against a feed."""
    if not isinstance(advisories, list):
        return [], [f"  feed is not a list of advisories: {type(advisories).__name__}"]
    hits: list[str] = []
    unevaluated: list[str] = []
    for advisory in advisories:
        if not isinstance(advisory, dict) or not isinstance(advisory.get("ghsa_id"), str):
            unevaluated.append(f"  entry without a ghsa_id: {str(advisory)[:80]!r}")
            continue
        ghsa = advisory["ghsa_id"]
        withdrawn = advisory.get("withdrawn_at")
        if withdrawn is not None:
            if isinstance(withdrawn, str) and is_timestamp(withdrawn):
                continue
            unevaluated.append(f"  {ghsa}: unrecognised withdrawn_at {withdrawn!r}")
            continue
        vulnerabilities = advisory.get("vulnerabilities")
        if not isinstance(vulnerabilities, list) or not vulnerabilities:
            unevaluated.append(f"  {ghsa}: lists no vulnerable package or range")
            continue
        for vulnerability in vulnerabilities:
            if not isinstance(vulnerability, dict) or not isinstance(
                vulnerability.get("package"), dict
            ):
                unevaluated.append(f"  {ghsa}: vulnerability without a package")
                continue
            version_range = vulnerability.get("vulnerable_version_range")
            if not isinstance(version_range, str) or not version_range.strip():
                unevaluated.append(f"  {ghsa}: no vulnerable_version_range")
                continue
            patched = vulnerability.get("patched_versions")
            try:
                covered = covers(
                    version,
                    version_range,
                    patched if isinstance(patched, str) else None,
                    PATCH_NOTES.get(ghsa),
                )
            except Unevaluable as error:
                unevaluated.append(f"  {ghsa}: {error}")
                continue
            if covered:
                hits.append(
                    f"  {ghsa} [{advisory.get('severity') or 'unrated'}] "
                    f"{version_range}\n"
                    f"    {str(advisory.get('summary') or '').strip()}"
                )
            elif ghsa in REQUIRED_SETTINGS and not has_setting(
                project_text, *REQUIRED_SETTINGS[ghsa]
            ):
                key, value = REQUIRED_SETTINGS[ghsa]
                hits.append(
                    f"  {ghsa}: patched, but its mitigation needs {key}: {value} in project.yml"
                )
    return hits, unevaluated


def pinned_packages() -> dict[str, str]:
    """{package url: exact version} straight out of project.yml.

    Deliberately a narrow regex walk rather than a YAML parse: the repo has no
    third-party Python dependencies and this file is not worth adding one for.
    """
    text = (REPO_ROOT / "project.yml").read_text()
    packages_block = re.search(
        r"^packages:\n(.*?)(?=^\S)", text, re.MULTILINE | re.DOTALL
    )
    if not packages_block:
        return {}

    pins: dict[str, str] = {}
    url = None
    for line in packages_block.group(1).splitlines():
        if url_match := re.match(r"\s*url:\s*(\S+)", line):
            url = url_match.group(1)
        elif version_match := re.match(r"\s*exactVersion:\s*\"?([^\"\s]+)", line):
            if url:
                pins[url] = version_match.group(1)
                url = None
    return pins


def fetch_advisories(repo: str) -> list[dict]:
    request = urllib.request.Request(
        f"https://api.github.com/repos/{repo}/security-advisories?per_page={PAGE_SIZE}",
        headers={
            "Accept": "application/vnd.github+json",
            "User-Agent": "viberes-dependency-audit",
        },
    )
    if token := os.environ.get("GITHUB_TOKEN"):
        request.add_header("Authorization", f"Bearer {token}")
    with urllib.request.urlopen(request, timeout=30) as response:
        advisories = json.load(response)
    if not isinstance(advisories, list):
        raise Unevaluable(f"{repo} advisories are not a JSON list")
    if len(advisories) >= PAGE_SIZE:
        # Only the first page is read; a full page may hide a covering advisory.
        raise Unevaluable(f"{repo} returned a full page of advisories; add paging")
    return advisories


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--advisories-file", type=Path)
    args = parser.parse_args(argv)

    pins = pinned_packages()
    if not pins:
        print("no exact-version pins found in project.yml", file=sys.stderr)
        return 1

    hits: list[str] = []
    unevaluated: list[str] = []
    for url, version_text in sorted(pins.items()):
        repo = ADVISORY_SOURCES.get(url)
        if repo is None:
            print(f"error: no advisory source configured for {url}", file=sys.stderr)
            print("  add it to ADVISORY_SOURCES in this script", file=sys.stderr)
            return 1

        try:
            version = parse_version(version_text)
        except Unevaluable as error:
            print(f"error: pin for {url}: {error}", file=sys.stderr)
            return 1
        try:
            if args.advisories_file:
                advisories = json.loads(args.advisories_file.read_text())
            else:
                advisories = fetch_advisories(repo)
        except (urllib.error.URLError, TimeoutError, OSError, ValueError) as error:
            # A rate limit or a network blip must not read as "all clear".
            print(f"error: could not fetch advisories for {repo}: {error}", file=sys.stderr)
            return 1

        count = len(advisories) if isinstance(advisories, list) else "invalid"
        print(f"{repo} pinned at {version_text}: {count} advisories published")
        repo_hits, repo_unevaluated = evaluate(
            advisories, version, (REPO_ROOT / "project.yml").read_text()
        )
        hits += repo_hits
        unevaluated += repo_unevaluated

    if hits:
        print(f"\nerror: the pinned version is covered by {len(hits)} advisory range(s):")
        print("\n".join(hits))
        print("\nBump the pin in project.yml to a version outside every range,")
        print("rebuild, and re-run the release so the published appcast carries it.")
    if unevaluated:
        print(f"\nerror: {len(unevaluated)} advisory entr(ies) could not be evaluated:")
        print("\n".join(unevaluated))
        print("\nRead them by hand and teach this script their format.")
    if hits or unevaluated:
        return 1

    print("\nno advisory covers any pinned version")
    return 0


if __name__ == "__main__":
    sys.exit(main())
