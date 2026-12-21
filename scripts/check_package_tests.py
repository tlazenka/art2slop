#!/usr/bin/env python3
"""Check that Swift unit tests are owned by packages, without resolving dependencies."""

import argparse
import json
from pathlib import Path
import re
import subprocess
import sys


ROOT = Path(__file__).resolve().parent.parent
IMPORT = re.compile(
    r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*"
    r"(?:(?:public|package|internal|fileprivate|private)\s+)?import\s+"
    r"(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?(\w+)",
    re.MULTILINE,
)
APP_MODULES = {"art2slop", "art2slopShare", "art2slopStudio"}


def repository_files():
    result = subprocess.run(
        ["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"],
        cwd=ROOT, check=True, capture_output=True, text=True,
    )
    return sorted({ROOT / name for name in result.stdout.split("\0") if name and (ROOT / name).is_file()})


def is_inside(path, directory):
    return path == directory or directory in path.parents


def check(project=None):
    files = repository_files()
    errors = []
    for spec in files:
        if not is_inside(spec, ROOT / "Demos") or spec.suffix not in {".yml", ".yaml"}:
            continue
        # Inspect every app spec, including future XcodeGen include files.
        content = "\n".join(line.split("#", 1)[0] for line in spec.read_text().splitlines())
        if re.search(r"\bbundle\.unit-test\b|\b(?:TEST_HOST|BUNDLE_LOADER)\b", content):
            errors.append(f"{spec.relative_to(ROOT)} declares a hosted/project unit-test target or setting")

    manifests = [path for path in files if path.name == "Package.swift"]
    owned_tests = set()
    test_targets = 0
    for manifest in manifests:
        package_root = manifest.parent
        result = subprocess.run(
            ["swift", "package", "--package-path", str(package_root), "describe", "--type", "json"],
            cwd=ROOT, capture_output=True, text=True,
        )
        if result.returncode:
            errors.append(f"{manifest.relative_to(ROOT)} cannot be evaluated:\n{result.stderr.strip()}")
            continue
        package = json.loads(result.stdout)
        for target in package["targets"]:
            if target["type"] != "test":
                continue
            test_targets += 1
            directory = (package_root / target["path"]).resolve()
            if not is_inside(directory, package_root) or is_inside(directory, ROOT / "Demos"):
                errors.append(f"{target['name']} must keep its sources inside its package, outside Demos")
                continue
            if not directory.is_dir():
                errors.append(f"{target['name']} has no source directory: {directory}")
                continue
            # Ask SwiftPM for actual compiled sources. Do not reimplement its
            # handling of explicit sources, excludes, dot folders or resources.
            members = {(directory / entry).resolve() for entry in target.get("sources", [])
                       if entry.endswith(".swift")}
            for member in members:
                if not is_inside(member, directory) or not is_inside(member, package_root):
                    errors.append(f"{target['name']} has a source outside its package target: {member}")
            duplicate = owned_tests.intersection(members)
            if duplicate:
                errors.append(f"{target['name']} duplicates test sources: {sorted(str(p.relative_to(ROOT)) for p in duplicate)}")
            owned_tests.update(members)

    detected_tests = 0
    for source in files:
        if source.suffix != ".swift":
            continue
        text = source.read_text()
        imports = set(IMPORT.findall(text))
        if imports.intersection({"XCTest", "Testing"}):
            detected_tests += 1
            if source.resolve() not in owned_tests:
                errors.append(f"{source.relative_to(ROOT)} imports a test framework outside a SwiftPM test target")
        if source.resolve() in owned_tests and imports.intersection(APP_MODULES):
            errors.append(f"{source.relative_to(ROOT)} imports an Xcode app executable")

    if project:
        pbxproj = project / "project.pbxproj"
        if not pbxproj.is_file():
            errors.append(f"Generated project not found: {pbxproj}")
        elif "com.apple.product-type.bundle.unit-test" in pbxproj.read_text():
            errors.append(f"{pbxproj} contains a project unit-test bundle")

    if errors:
        for error in errors:
            print(f"error: {error}", file=sys.stderr)
        return 1
    print(f"Package test ownership verified: {len(manifests)} packages, {test_targets} test targets, "
          f"{len(owned_tests)} Swift test/support files ({detected_tests} importing test frameworks); "
          "no Xcode project unit-test targets.")
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", type=Path, help="Also inspect a generated .xcodeproj")
    args = parser.parse_args()
    try:
        return check(args.project)
    except (OSError, subprocess.CalledProcessError, json.JSONDecodeError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
