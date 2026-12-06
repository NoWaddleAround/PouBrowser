#!/usr/bin/env python3
"""Check the signing identity and browser manifest of a release APK."""

import argparse
from pathlib import Path
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import xml.etree.ElementTree as ET


ANDROID = "{http://schemas.android.com/apk/res/android}"
PACKAGE_NAME = "com.nowaddlearound.poubrowser"


def sdk_output(*command):
    try:
        return subprocess.run(command, check=True, stdout=subprocess.PIPE, timeout=60).stdout
    except FileNotFoundError:
        sys.exit(f"Add Android SDK tool {command[0]} to PATH.")
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
        sys.exit(f"{command[0]} failed: {error}")


def browser_schemes(activity):
    schemes = set()
    for rule in activity.findall("intent-filter"):
        actions = {action.get(ANDROID + "name") for action in rule.findall("action")}
        categories = {category.get(ANDROID + "name") for category in rule.findall("category")}
        data = rule.findall("data")
        if ("android.intent.action.VIEW" in actions
                and {"android.intent.category.DEFAULT", "android.intent.category.BROWSABLE"} <= categories
                and rule.find("uri-relative-filter-group") is None
                and all(set(item.attrib) == {ANDROID + "scheme"} for item in data)):
            schemes.update(item.get(ANDROID + "scheme") for item in data)
    return schemes


def verify_apk(apk, fingerprints):
    signature = sdk_output("apksigner", "verify", "--print-certs", str(apk)).decode()
    # Source stamps identify the distributor separately from the APK signing key.
    signers = set(re.findall(
        r"^(?!source stamp signer\b).+ certificate sha-256 digest: ([a-f0-9]{64})\r?$",
        signature.lower(), re.MULTILINE,
    ))
    if signers != fingerprints:
        sys.exit("APK signing certificates do not match the trusted distribution fingerprints.")

    try:
        manifest = ET.fromstring(sdk_output("apkanalyzer", "manifest", "print", str(apk)))
    except ET.ParseError:
        sys.exit("Could not read the APK manifest.")
    if (manifest.tag != "manifest" or manifest.get("package") != PACKAGE_NAME or manifest.get("split")
            or manifest.get(ANDROID + "isSplitRequired", "false") != "false"
            or manifest.get(ANDROID + "requiredSplitTypes")):
        sys.exit("Expected a standalone PouBrowser APK.")
    app = manifest.find("application")
    if (app is None or app.get(ANDROID + "enabled", "true") != "true"
            or app.get(ANDROID + "debuggable", "false") != "false"
            or app.get(ANDROID + "testOnly", "false") != "false"):
        sys.exit("The APK must be an enabled, non-debuggable release build.")
    if app.get(ANDROID + "allowBackup") != "false":
        sys.exit("PouBrowser must disable Android app data backup.")

    activity = next((item for item in app.findall("activity")
                     if item.get(ANDROID + "name") in {".MainActivity", PACKAGE_NAME + ".MainActivity"}), None)
    if (activity is None or activity.get(ANDROID + "exported") != "true"
            or activity.get(ANDROID + "enabled", "true") != "true"
            or activity.get(ANDROID + "permission") or app.get(ANDROID + "permission")
            or not {"http", "https"} <= browser_schemes(activity)):
        sys.exit("MainActivity must accept unrestricted, browsable HTTP and HTTPS links.")

    print(f"PouBrowser APK preflight passed. Version code: {manifest.get(ANDROID + 'versionCode')}.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", type=Path)
    parser.add_argument("signer_sha256", nargs="+", help="SHA-256 fingerprints of the trusted APK signing certificates")
    args = parser.parse_args()
    fingerprints = {value.replace(":", "").lower() for value in args.signer_sha256}
    if any(not re.fullmatch(r"[a-f0-9]{64}", value) for value in fingerprints):
        parser.error("Expected a SHA-256 certificate fingerprint.")
    if args.apk.suffix != ".apk" or not args.apk.is_file():
        parser.error("Expected an existing APK file.")

    with TemporaryDirectory(prefix="poubrowser-apk-") as directory:
        # Both tools must inspect the same APK, even during a concurrent build.
        snapshot = Path(directory) / "poubrowser.apk"
        try:
            shutil.copyfile(args.apk, snapshot)
        except OSError as error:
            sys.exit(f"Could not copy the APK for verification: {error}")
        verify_apk(snapshot, fingerprints)


if __name__ == "__main__":
    main()
