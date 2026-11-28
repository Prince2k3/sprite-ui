"""Build evidence must represent a completed, usable platform consumer."""

import importlib.util
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest

SPEC = importlib.util.spec_from_file_location("platform_support", Path(__file__).resolve().parents[1] / "check-platform-support.py")
platforms = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(platforms)


class PlatformEvidenceTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)

    def run_build(self, *, platform="ipados", code=0, output="** BUILD SUCCEEDED **", app=True, families=None, metadata=None):
        def runner(command, **kwargs):
            kwargs["stdout"].write(output)
            if app:
                scheme, _, suffix = platforms.PLATFORMS[platform]
                product = self.root / platform / "DerivedData/Build/Products" / ("Debug" + ("-" + suffix if suffix else "")) / (scheme + ".app")
                product.mkdir(parents=True, exist_ok=True)
                info = {"CFBundleExecutable": scheme, "UIDeviceFamily": [2] if families is None else families}
                info.update(metadata or {})
                (product / "Info.plist").write_bytes(plistlib.dumps(info))
                (product / scheme).write_bytes(b"consumer executable")
            return subprocess.CompletedProcess(command, code)
        return platforms.check_build(platform, self.root, "Debug", 2, 10, runner=runner)

    def test_success_requires_a_built_consumer_and_keeps_runtime_unverified(self):
        result = self.run_build()
        self.assertEqual(result["status"], "passed")
        self.assertFalse(result["runtime_tested"])
        self.assertEqual(result["device_families"], [2])

    def test_failure_and_missing_success_markers_are_not_accepted(self):
        for code, output in ((1, "** BUILD SUCCEEDED **"), (0, ""), (0, "** BUILD FAILED **")):
            with self.subTest(code=code, output=output):
                self.assertEqual(self.run_build(code=code, output=output)["status"], "failed")

    def test_missing_app_does_not_count_as_a_successful_consumer(self):
        self.assertEqual(self.run_build(app=False)["status"], "failed")

    def test_ipad_check_requires_the_ipad_device_family(self):
        self.assertEqual(self.run_build(families=[1])["status"], "failed")

    def test_watch_app_metadata_must_be_installable(self):
        self.assertEqual(self.run_build(platform="watchos", metadata={"WKWatchOnly": True})["status"], "passed")
        result = self.run_build(platform="watchos", metadata={"WKWatchOnly": True, "WKRunsIndependentlyOfCompanionApp": True})
        self.assertEqual(result["status"], "failed")
        self.assertIn("Watch-only", result["error"])

    def test_command_timeout_or_missing_tool_fails_the_check(self):
        for error in (FileNotFoundError("xcodebuild"), subprocess.TimeoutExpired("xcodebuild", 1)):
            def runner(*args, **kwargs): raise error
            with self.subTest(error=error):
                result = platforms.check_build("watchos", self.root, "Debug", 2, 1, runner=runner)
                self.assertEqual(result["status"], "failed")
                self.assertIn("error", result)

    def test_catalyst_is_an_independent_mac_abi_destination(self):
        result = self.run_build(platform="catalyst")
        self.assertIn("generic/platform=macOS,variant=Mac Catalyst", result["command"])
        self.assertNotEqual(platforms.PLATFORMS["catalyst"], platforms.PLATFORMS["ios"])


if __name__ == "__main__":
    unittest.main()
