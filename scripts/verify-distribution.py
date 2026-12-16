#!/usr/bin/env python3
"""Verifies one VibeRes distribution: a ZIP and the Sparkle appcast that offers it.

The checks run in this order and the first failure exits 1 with its reason on
stderr. They use only the public key, never a signing seed:

1. the ZIP holds VibeRes.app whose Info.plist reports the expected version and build
2. the appcast's first item offers that version and build, at the release asset URL,
   for the ZIP's byte length
3. the item's sparkle:edSignature verifies the ZIP's bytes under the public key
4. the feed ends in a sparkle-signatures trailer, its length is the byte count
   before the trailer, and its signature verifies those bytes under the public key

Usage:
  verify-distribution.py --zip <absolute path> --appcast <absolute path>
      [--public-key <base64>] [--version <x.y.z>] [--build <n>]

Defaults come from project.yml in this repository: SUPublicEDKey,
MARKETING_VERSION and CURRENT_PROJECT_VERSION. Needs the cryptography package
for Ed25519; without it the run fails rather than skipping a check.
"""

import argparse
import base64
import os
import plistlib
import re
import sys
import zipfile
import xml.etree.ElementTree as ET

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
TRAILER = re.compile(rb'<!-- sparkle-signatures:\nedSignature: (\S+)\nlength: (\d+)\n-->\n?\Z')


def fail(message):
    print(f"error: {message}", file=sys.stderr)
    sys.exit(1)


def project_value(key):
    with open(os.path.join(REPO_ROOT, "project.yml"), encoding="utf-8") as handle:
        match = re.search(rf'^\s*{key}:\s*"?([^"\n]+?)"?\s*$', handle.read(), re.M)
    if not match:
        fail(f"{key} is not in project.yml")
    return match.group(1)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--zip", required=True)
    parser.add_argument("--appcast", required=True)
    parser.add_argument("--public-key")
    parser.add_argument("--version")
    parser.add_argument("--build")
    args = parser.parse_args()

    for path in (args.zip, args.appcast):
        if not os.path.isabs(path):
            fail(f"use an absolute path: {path}")

    public_key_b64 = args.public_key or project_value("SUPublicEDKey")
    version = args.version or project_value("MARKETING_VERSION")
    build = args.build or project_value("CURRENT_PROJECT_VERSION")

    try:
        from cryptography.exceptions import InvalidSignature
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
    except ImportError:
        fail("the cryptography package is needed to verify Ed25519 signatures")

    raw_key = base64.b64decode(public_key_b64, validate=True)
    if len(raw_key) != 32:
        fail("the public key is not a 32-byte Ed25519 key")
    key = Ed25519PublicKey.from_public_bytes(raw_key)

    def verifies(signature_b64, signed):
        try:
            key.verify(base64.b64decode(signature_b64, validate=True), signed)
            return True
        except (InvalidSignature, ValueError):
            return False

    # 1. The archive holds the app at the expected version and build.
    with open(args.zip, "rb") as handle:
        archive_bytes = handle.read()
    with zipfile.ZipFile(args.zip) as archive:
        try:
            info = plistlib.loads(archive.read("VibeRes.app/Contents/Info.plist"))
        except KeyError:
            fail("the ZIP does not hold VibeRes.app/Contents/Info.plist")
    found = (info.get("CFBundleShortVersionString"), info.get("CFBundleVersion"))
    if found != (version, build):
        fail(f"the ZIP holds {found[0]} ({found[1]}), expected {version} ({build})")
    print(f"ok 1: the ZIP holds VibeRes {version} ({build})")

    # 2. The appcast offers that version and build, for this exact length.
    with open(args.appcast, "rb") as handle:
        feed_bytes = handle.read()
    item = ET.fromstring(feed_bytes.split(b"<!-- sparkle-signatures", 1)[0]).find("channel/item")
    if item is None:
        fail("the appcast has no item")
    enclosure = item.find("enclosure")
    if enclosure is None:
        fail("the appcast's first item has no enclosure")
    if item.findtext(SPARKLE + "version") != build:
        fail(f"the appcast offers build {item.findtext(SPARKLE + 'version')}, expected {build}")
    if item.findtext(SPARKLE + "shortVersionString") != version:
        fail(f"the appcast offers version {item.findtext(SPARKLE + 'shortVersionString')}, expected {version}")
    expected_url = f"https://github.com/m-moravcik/VibeRes/releases/download/v{version}/VibeRes-{version}.zip"
    if enclosure.get("url") != expected_url:
        fail(f"the enclosure points at {enclosure.get('url')}, expected {expected_url}")
    if enclosure.get("length") != str(len(archive_bytes)):
        fail(f"the enclosure length {enclosure.get('length')} differs from the ZIP's {len(archive_bytes)} bytes")
    print(f"ok 2: the appcast offers {version} ({build}) at {len(archive_bytes)} bytes")

    # 3. The enclosure signature verifies the ZIP's bytes.
    enclosure_signature = enclosure.get(SPARKLE + "edSignature")
    if not enclosure_signature or not verifies(enclosure_signature, archive_bytes):
        fail("the enclosure signature does not verify the ZIP under the public key")
    print("ok 3: the enclosure signature verifies the ZIP under the public key")

    # 4. The feed's own signature covers the bytes before its trailer.
    trailer = TRAILER.search(feed_bytes)
    if not trailer:
        fail("the appcast has no sparkle-signatures trailer; SURequireSignedFeed clients refuse it")
    signed_feed = feed_bytes[: trailer.start()]
    if int(trailer.group(2)) != len(signed_feed):
        fail("the trailer's length is not the byte count before the trailer")
    if not verifies(trailer.group(1).decode("ascii"), signed_feed):
        fail("the feed signature does not verify the appcast under the public key")
    print("ok 4: the feed signature verifies the appcast under the public key")


if __name__ == "__main__":
    main()
