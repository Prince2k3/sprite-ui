#!/usr/bin/env python3
"""Run collection UI checks using real Xcode 27 simulator keyboard events.

The bridge runs on the Mac, targets one explicit booted simulator, and never
communicates with the game app. XCTest still observes every focus/selection result.
"""
import argparse
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import threading
import uuid

ROOT = Path(__file__).resolve().parents[1]
ENVIRONMENT_KEY = "SPRITEUI_NATIVE_KEYBOARD_DIRECTORY"
KEYS = {"space": 44, "down": 81, "up": 82}


def with_keyboard_environment(data, directory):
    """Copy a test-run configuration; expose the bridge only to the UI-test runner."""
    result = plistlib.loads(plistlib.dumps(data))
    if "TestConfigurations" in result:
        targets = [target for config in result["TestConfigurations"] for target in config.get("TestTargets", [])]
    else:
        targets = [value for value in result.values() if isinstance(value, dict)]
    matched = 0
    for target in targets:
        if target.get("BlueprintName") == "EntityCollectionsPhoneTests" and target.get("IsUITestBundle"):
            target.setdefault("EnvironmentVariables", {})[ENVIRONMENT_KEY] = str(directory)
            matched += 1
    if matched != 1:
        raise ValueError("Expected exactly one collection Phone UI-test runner")
    return result


def deliver_request(request, helper, developer, device):
    if not isinstance(request, dict) or set(request) != {"key"} or request["key"] not in KEYS:
        raise ValueError("Unsupported native keyboard request")
    completed = subprocess.run([str(helper), developer, device, str(KEYS[request["key"]])],
                               capture_output=True, text=True, timeout=15)
    if completed.returncode:
        raise RuntimeError(completed.stderr.strip() or "Native HID delivery failed")


def serve(directory, helper, developer, device, stop):
    while not stop.wait(0.02):
        for path in directory.glob("*.request.json"):
            try:
                if path.is_symlink():
                    raise ValueError("Keyboard requests must be regular files")
                uuid.UUID(path.name.removesuffix(".request.json"))
                request = json.loads(path.read_text())
                deliver_request(request, helper, developer, device)
                response = {"delivered": True}
            except Exception as error:
                response = {"delivered": False, "error": str(error)}
            response_path = path.with_name(path.name.replace(".request.json", ".response.json"))
            temporary = response_path.with_suffix(".tmp")
            temporary.write_text(json.dumps(response))
            temporary.replace(response_path)
            path.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--device", required=True, help="Explicit disposable simulator UUID")
    parser.add_argument("--derived-data", type=Path, default=ROOT / ".build/collection-keyboard")
    parser.add_argument("--result-bundle", type=Path, default=ROOT / ".build/collection-keyboard.xcresult")
    parser.add_argument("--only-testing", action="append", default=[])
    args = parser.parse_args()
    try:
        uuid.UUID(args.device)
    except ValueError:
        parser.error("--device must be a simulator UUID")
    derived = args.derived_data.resolve()
    result = args.result_bundle.resolve()
    if result.exists():
        parser.error("The result bundle already exists; choose a new path")
    developer = subprocess.check_output(["xcode-select", "-p"], text=True).strip()
    developer = os.environ.get("DEVELOPER_DIR", developer)
    subprocess.run(["xcodegen", "generate", "--spec", str(ROOT / "Examples/EntityCollections/project.yml")], check=True)
    command = ["xcodebuild", "-project", str(ROOT / "Examples/EntityCollections/EntityCollections.xcodeproj"),
               "-scheme", "EntityCollectionsPhone", "-destination", f"platform=iOS Simulator,id={args.device}",
               "-derivedDataPath", str(derived), "-jobs", "2", "CODE_SIGNING_ALLOWED=NO", "build-for-testing"]
    derived.mkdir(parents=True, exist_ok=True)
    build_log = derived / "native-keyboard-build.log"
    print(f"Building collection tests: {build_log}", flush=True)
    with build_log.open("w") as stream:
        subprocess.run(command, cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT, check=True)
    runs = list((derived / "Build/Products").glob("EntityCollectionsPhone_*.xctestrun"))
    if not runs:
        raise RuntimeError("No generated Phone test-run configuration")
    # Generic and device-specific architectures can coexist in reused build data.
    generated = max(runs, key=lambda path: path.stat().st_mtime_ns)
    with tempfile.TemporaryDirectory(prefix="spriteui-native-keyboard-") as temporary:
        directory = Path(temporary)
        helper = directory / "simulator-keyboard"
        subprocess.run(["xcrun", "clang", "-fobjc-arc", "-fblocks", "-Wall", "-Werror", "-framework", "Foundation",
                        "-o", str(helper), str(ROOT / "Tools/simulator-keyboard.m")], check=True)
        subprocess.run([str(helper), developer, args.device, "0"], check=True)
        data = with_keyboard_environment(plistlib.loads(generated.read_bytes()), directory)
        configured = generated.with_name(f"NativeKeyboard-{uuid.uuid4()}.xctestrun")
        configured.write_bytes(plistlib.dumps(data))
        stop = threading.Event()
        server = threading.Thread(target=serve, args=(directory, helper, developer, args.device, stop), daemon=True)
        server.start()
        try:
            test = ["xcodebuild", "test-without-building", "-xctestrun", str(configured),
                    "-destination", f"platform=iOS Simulator,id={args.device}", "-parallel-testing-enabled", "NO",
                    "-resultBundlePath", str(result), "-jobs", "2"]
            test += [f"-only-testing:{item}" for item in args.only_testing]
            return subprocess.run(test, cwd=ROOT).returncode
        finally:
            stop.set()
            server.join(timeout=17)
            configured.unlink(missing_ok=True)


if __name__ == "__main__":
    raise SystemExit(main())
