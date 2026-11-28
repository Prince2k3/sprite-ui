#!/usr/bin/env python3
"""Build real SpriteUI consumer apps for Apple platforms; never claim runtime coverage."""

import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
EXAMPLE = ROOT / "Examples/PlatformSupport"
PLATFORMS = {
    "ios": ("SpriteUIPhone", "generic/platform=iOS Simulator", "iphonesimulator"),
    "ipados": ("SpriteUIPad", "generic/platform=iOS Simulator", "iphonesimulator"),
    "catalyst": ("SpriteUIPhone", "generic/platform=macOS,variant=Mac Catalyst", "maccatalyst"),
    "macos": ("SpriteUIMac", "platform=macOS", ""),
    "tvos": ("SpriteUITV", "generic/platform=tvOS Simulator", "appletvsimulator"),
    "visionos": ("SpriteUIVision", "generic/platform=visionOS Simulator", "xrsimulator"),
    "watchos": ("SpriteUIWatch", "generic/platform=watchOS Simulator", "watchsimulator"),
}


def check_build(platform, output, configuration, jobs, timeout, runner=subprocess.run):
    scheme, destination, suffix = PLATFORMS[platform]
    work = output / platform
    work.mkdir(parents=True, exist_ok=True)
    derived = work / "DerivedData"
    log = work / "build.log"
    command = ["xcodebuild", "-project", str(EXAMPLE / "PlatformSupport.xcodeproj"),
               "-scheme", scheme, "-configuration", configuration, "-destination", destination,
               "-derivedDataPath", str(derived), "-jobs", str(jobs), "CODE_SIGNING_ALLOWED=NO", "build"]
    result = {"platform": platform, "scheme": scheme, "command": command,
              "status": "failed", "log": str(log), "runtime_tested": False}
    try:
        with log.open("w", encoding="utf-8") as stream:
            process = runner(command, cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT,
                             text=True, timeout=timeout, check=False)
        result["exit_code"] = process.returncode
        if process.returncode != 0 or "** BUILD SUCCEEDED **" not in log.read_text(errors="replace"):
            result["error"] = "The build failed or did not report successful completion."
            return result
        products = derived / "Build/Products" / (configuration + ("-" + suffix if suffix else ""))
        app = products / (scheme + ".app")
        info = app / "Contents/Info.plist" if (app / "Contents/Info.plist").is_file() else app / "Info.plist"
        metadata = plistlib.loads(info.read_bytes())
        executable = metadata["CFBundleExecutable"]
        binary = app / "Contents/MacOS" / executable if info.parent.name == "Contents" else app / executable
        if not binary.is_file() or binary.stat().st_size == 0:
            raise ValueError("The built app has no executable.")
        if platform == "ipados" and metadata.get("UIDeviceFamily") != [2]:
            raise ValueError("The iPad consumer must target the iPad device family.")
        if platform == "watchos" and metadata.get("WKWatchOnly") and metadata.get("WKRunsIndependentlyOfCompanionApp"):
            raise ValueError("Watch-only apps cannot also declare independent companion-app operation.")
        result.update(status="passed", app=str(app),
                      sdk_platform=metadata.get("DTPlatformName"),
                      minimum_os=metadata.get("MinimumOSVersion", metadata.get("LSMinimumSystemVersion")),
                      device_families=metadata.get("UIDeviceFamily"))
    except (OSError, ValueError, KeyError, subprocess.TimeoutExpired) as error:
        result["error"] = str(error)
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--platform", action="append", choices=PLATFORMS,
                        help="Repeat for selected platforms; default is all seven.")
    parser.add_argument("--configuration", choices=["Debug", "Release"], default="Debug")
    parser.add_argument("--output", type=Path, default=ROOT / ".build/platform-validation")
    parser.add_argument("--jobs", type=int, default=2)
    parser.add_argument("--timeout", type=int, default=1200)
    args = parser.parse_args(argv)
    if args.jobs < 1 or args.timeout < 1:
        parser.error("--jobs and --timeout must be positive")
    for executable in ("xcodegen", "xcodebuild"):
        if not shutil.which(executable):
            parser.error(f"{executable} is required")
    output = args.output.expanduser().resolve()
    output.mkdir(parents=True, exist_ok=True)
    requested = list(dict.fromkeys(args.platform or PLATFORMS))
    report = {"format_version": 1, "created_at": datetime.now(timezone.utc).isoformat(),
              "scope": "Consumer compilation only; simulator execution and native services are separate checks.",
              "requested_platforms": requested, "passed": False, "checks": []}
    report_path = output / "report.json"
    report_path.write_text(json.dumps(report, indent=2) + "\n")
    generation = subprocess.run(["xcodegen", "generate"], cwd=EXAMPLE, check=False)
    if generation.returncode:
        report["error"] = "Consumer project generation failed."
        report_path.write_text(json.dumps(report, indent=2) + "\n")
        return generation.returncode
    for platform in requested:
        check = check_build(platform, output, args.configuration, args.jobs, args.timeout)
        report["checks"].append(check)
        report_path.write_text(json.dumps(report, indent=2) + "\n")
        print(f"{platform}: {check['status']} — {check['log']}", flush=True)
    report["passed"] = bool(report["checks"]) and all(c["status"] == "passed" for c in report["checks"])
    report_path.write_text(json.dumps(report, indent=2) + "\n")
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    sys.exit(main())
