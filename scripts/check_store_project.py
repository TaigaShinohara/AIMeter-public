#!/usr/bin/env python3
"""Check that the App Store Xcode project compiles the current Swift sources.

SwiftPM picks up new files automatically; the hand-maintained project does not.
"""
import json
from pathlib import Path
import subprocess
import sys


TARGET_SOURCES = {
    "AIMeterStore": "Sources/AIMeter",
    "AIMeterStoreWidget": "Sources/AIMeterWidgetExtension",
}


def problems(root):
    project = root / "AppStore/AIMeterStore.xcodeproj/project.pbxproj"
    encoded = subprocess.run(["/usr/bin/plutil", "-convert", "json", "-o", "-", str(project)],
                             check=True, capture_output=True).stdout
    objects = json.loads(encoded)["objects"]
    targets = {item["name"]: item for item in objects.values() if item["isa"] == "PBXNativeTarget"}
    found = []
    for name, directory in TARGET_SOURCES.items():
        referenced = []
        for phase_id in targets[name]["buildPhases"]:
            phase = objects[phase_id]
            if phase["isa"] != "PBXSourcesBuildPhase":
                continue
            for build_id in phase["files"]:
                referenced.append(objects[objects[build_id]["fileRef"]]["path"])
        base = root / directory
        actual = {path.relative_to(base).as_posix() for path in base.rglob("*.swift")}
        found += [f"{name}: {directory}/{path} is not compiled by the project"
                  for path in sorted(actual - set(referenced))]
        found += [f"{name}: {directory}/{path} is referenced but missing"
                  for path in sorted(set(referenced) - actual)]
        found += [f"{name}: {path} is listed more than once"
                  for path in sorted({p for p in referenced if referenced.count(p) > 1})]
    return found


def main():
    found = problems(Path(__file__).resolve().parent.parent)
    for line in found:
        print(line, file=sys.stderr)
    if not found:
        print("Store project source references match.")
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main())
