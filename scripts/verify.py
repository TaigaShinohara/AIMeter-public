#!/usr/bin/env python3
"""Run every local check, one build at a time, and record success for HEAD.

scripts/release.py refuses to build, sign or publish without that record.
Nothing is signed, installed or launched.
"""
import json
import os
from pathlib import Path
import subprocess
import sys


REPO = Path(__file__).resolve().parent.parent
RECORDS = REPO / ".build/verification"
# Synthetic identifiers: the unsigned Store build must not depend on, or embed,
# the untracked Store.local.xcconfig.
STORE_SETTINGS = (
    "CODE_SIGNING_ALLOWED=NO", "ONLY_ACTIVE_ARCH=YES",
    "AIMETER_STORE_APP_BUNDLE_ID=com.example.aimeter.verify",
    "AIMETER_STORE_WIDGET_BUNDLE_ID=com.example.aimeter.verify.widget",
    "AIMETER_STORE_DEVELOPMENT_TEAM=",
    "AIMETER_STORE_APP_GROUP=group.com.example.aimeter.verify",
    "AIMETER_STORE_KEYCHAIN_SERVICE=com.example.aimeter.verify",
    "AIMETER_STORE_WIDGET_KIND=com.example.aimeter.verify.widget",
    "AIMETER_STORE_URL_SCHEME=aimeter-verify",
)
STEPS = (
    ("diff-check", ["git", "diff", "--check", "HEAD"], {}),
    ("store-project", [sys.executable, "scripts/check_store_project.py"], {}),
    ("python-test", [sys.executable, "-m", "unittest", "discover", "-s", "Tests", "-p", "test_*.py"], {}),
    ("swift-test", ["/usr/bin/swift", "test", "-j", "2"], {}),
    # Package.swift reads the variable so AIMeterCore also gets the Store define.
    ("store-build", ["/usr/bin/xcodebuild", "-project", "AppStore/AIMeterStore.xcodeproj",
                     "-scheme", "AIMeterStore", "-configuration", "Release",
                     "-destination", "platform=macOS", "-derivedDataPath", ".build/store-verify",
                     "-jobs", "2", "-quiet", *STORE_SETTINGS, "build"],
     {"AIMETER_APP_STORE": "1"}),
)
STEP_NAMES = tuple(step[0] for step in STEPS)


def covers(record, commit):
    return (isinstance(record, dict) and record.get("commit") == commit
            and isinstance(record.get("steps"), list)
            and set(STEP_NAMES) <= set(record["steps"]))


def load(commit):
    try:
        return json.loads((RECORDS / (commit + ".json")).read_text())
    except (OSError, ValueError):
        return None


def git(*args):
    return subprocess.run(["git", *args], cwd=REPO, check=True,
                          capture_output=True, text=True).stdout.strip()


def main():
    commit = git("rev-parse", "HEAD")
    clean = not git("status", "--porcelain")
    # A previous pass must not survive a failing rerun of the same commit.
    record = RECORDS / (commit + ".json")
    record.unlink(missing_ok=True)
    failed = []
    for name, command, extra in STEPS:
        print(f"==> {name}", flush=True)
        environment = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
        environment.pop("AIMETER_APP_STORE", None)
        environment.update(extra)
        if subprocess.run(command, cwd=REPO, env=environment).returncode != 0:
            failed.append(name)
    if failed:
        print("Verification FAILED: " + ", ".join(failed), file=sys.stderr)
        return 1
    if not clean or git("status", "--porcelain") or git("rev-parse", "HEAD") != commit:
        print("All checks passed, but the checkout has uncommitted or changed content; "
              "no record written. Commit first to allow a release.")
        return 0
    RECORDS.mkdir(parents=True, exist_ok=True)
    record.write_text(json.dumps({"commit": commit, "steps": list(STEP_NAMES)}, indent=2) + "\n")
    print("Verification passed and recorded for " + commit)
    return 0


if __name__ == "__main__":
    sys.exit(main())
