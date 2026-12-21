#!/usr/bin/env python3
"""Run standalone iOS package tests with Xcode, without an application test host."""

import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys


ROOT = Path(__file__).resolve().parent.parent
PACKAGES = {"Art2SlopModules": 17}


def simulator_destination(minimum):
    devices = json.loads(subprocess.check_output(
        ["xcrun", "simctl", "list", "devices", "available", "--json"], text=True,
    ))["devices"]
    candidates = []
    for runtime, values in devices.items():
        if ".iOS-" not in runtime:
            continue
        version = tuple(map(int, re.findall(r"\d+", runtime.split(".iOS-", 1)[1])))
        if version < (minimum,):
            continue
        for device in values:
            if device.get("isAvailable") and device["name"].startswith("iPhone"):
                candidates.append((version, device["name"], device["udid"]))
    if not candidates:
        raise RuntimeError(f"Install an iOS {minimum} or newer iPhone simulator, or pass --destination.")
    version, name, udid = max(candidates)
    print(f"Using {name}, iOS {'.'.join(map(str, version))} ({udid})", flush=True)
    return f"platform=iOS Simulator,id={udid}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--package", choices=["all", *PACKAGES], default="all")
    parser.add_argument("--destination", default=os.environ.get("IOS_TEST_DESTINATION"),
                        help="xcodebuild destination; defaults to the newest suitable installed iPhone simulator")
    parser.add_argument("--configuration", choices=["Debug", "Release"], default="Debug")
    parser.add_argument("--results-dir", type=Path, default=ROOT / ".build" / "app-package-tests",
                        help="Parent directory for a new timestamped result bundle directory")
    args = parser.parse_args()
    if not shutil.which("xcodebuild") or not shutil.which("xcrun"):
        parser.error("These UIKit packages require Xcode and an iOS simulator; Linux swift test cannot run them.")
    packages = list(PACKAGES) if args.package == "all" else [args.package]
    destination = args.destination or simulator_destination(max(PACKAGES[name] for name in packages))
    run_directory = args.results_dir.resolve() / datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%fZ")
    run_directory.mkdir(parents=True)
    for name in packages:
        command = [
            "xcodebuild", "test", "-scheme", f"{name}-Package",
            "-configuration", args.configuration, "-destination", destination,
            "-derivedDataPath", str(ROOT / ".build" / "app-package-derived-data" / name),
            "-resultBundlePath", str(run_directory / f"{name}.xcresult"),
            "-parallel-testing-enabled", "NO", "CODE_SIGNING_ALLOWED=NO",
        ]
        print(f"Testing {name} as a standalone package", flush=True)
        subprocess.run(command, cwd=ROOT / name, check=True)
    print(f"Package test results: {run_directory}", flush=True)


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.CalledProcessError, json.JSONDecodeError) as error:
        print(f"error: {error}", file=sys.stderr)
        sys.exit(1)
