"""The simulator bridge changes native key delivery, never the app or assertions."""
import importlib.util
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location("collection_keyboard", Path(__file__).resolve().parents[1] / "test-collection-keyboard.py")
keyboard = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(keyboard)


class KeyboardConfigurationTests(unittest.TestCase):
    def target(self):
        return {"BlueprintName": "EntityCollectionsPhoneTests", "IsUITestBundle": True,
                "EnvironmentVariables": {"KEEP": "runner"},
                "UITargetAppEnvironmentVariables": {"KEEP": "app"}}

    def test_environment_is_private_to_one_runner_and_preserves_the_input(self):
        target = self.target()
        original = {"EntityCollectionsPhoneTests": target, "__xctestrun_metadata__": {"FormatVersion": 1}}
        result = keyboard.with_keyboard_environment(original, Path("/tmp/keyboard-test"))
        self.assertNotIn(keyboard.ENVIRONMENT_KEY, original["EntityCollectionsPhoneTests"]["EnvironmentVariables"])
        updated = result["EntityCollectionsPhoneTests"]
        self.assertEqual(updated["EnvironmentVariables"], {"KEEP": "runner", keyboard.ENVIRONMENT_KEY: "/tmp/keyboard-test"})
        self.assertEqual(updated["UITargetAppEnvironmentVariables"], {"KEEP": "app"})
        self.assertEqual(result["__xctestrun_metadata__"], original["__xctestrun_metadata__"])

    def test_version_two_configuration_is_supported(self):
        original = {"TestConfigurations": [{"TestTargets": [self.target()]}]}
        result = keyboard.with_keyboard_environment(original, Path("/tmp/keyboard-test"))
        self.assertEqual(result["TestConfigurations"][0]["TestTargets"][0]["EnvironmentVariables"][keyboard.ENVIRONMENT_KEY], "/tmp/keyboard-test")

    def test_missing_or_ambiguous_runner_is_rejected(self):
        for targets in [[], [self.target(), self.target()]]:
            with self.assertRaises(ValueError):
                keyboard.with_keyboard_environment({"TestConfigurations": [{"TestTargets": targets}]}, Path("/tmp/keyboard-test"))

    @patch.object(keyboard.subprocess, "run")
    def test_requests_only_deliver_supported_keys_to_the_explicit_device(self, run):
        run.return_value = subprocess.CompletedProcess([], 0, "delivered", "")
        keyboard.deliver_request({"key": "down"}, Path("/tmp/helper"), "/Xcode/Developer", "explicit-device")
        self.assertEqual(run.call_args.args[0], ["/tmp/helper", "/Xcode/Developer", "explicit-device", "81"])
        for request in [{"key": "lock"}, {"key": "down", "device": "other"}, {"key": []}, ["down"]]:
            with self.assertRaises((ValueError, TypeError)):
                keyboard.deliver_request(request, Path("/tmp/helper"), "/Xcode/Developer", "explicit-device")
        self.assertEqual(run.call_count, 1)

    @patch.object(keyboard.subprocess, "run")
    def test_transport_errors_are_reported_to_xctest(self, run):
        run.return_value = subprocess.CompletedProcess([], 1, "", "HID unavailable")
        with self.assertRaisesRegex(RuntimeError, "HID unavailable"):
            keyboard.deliver_request({"key": "space"}, Path("/tmp/helper"), "/Xcode/Developer", "explicit-device")


if __name__ == "__main__":
    unittest.main()
