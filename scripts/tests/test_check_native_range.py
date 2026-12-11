import importlib.util
from pathlib import Path
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "check-native-range.py"
SPEC = importlib.util.spec_from_file_location("check_native_range", SCRIPT)
CHECK = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECK)


class NativeRangeEvidenceTests(unittest.TestCase):
    def reading(self, limit, revision=None):
        return {
            "modelIdentifier": "Mac16,13", "macOSVersion": "27.0", "macOSBuild": "26A428",
            "powerSource": "external", "limit": limit,
            "native": {"state": "ready", "settableLimits": [80, 85, 90, 95], "currentLimit": limit,
                       "originalLimit": 80 if revision else None, "ownedLimit": limit if revision else None,
                       "hasRecoveryRecord": revision is not None, "revision": revision,
                       "canRestore": revision is not None},
        }

    def complete(self):
        return [self.reading(80), self.reading(85, "05d7129a-81a0-4fb9-8735-d727200b6001"),
                self.reading(95, "4da7c59f-e807-4625-8e17-d727200b6002"), self.reading(80)]

    def test_exact_verified_limit_changes_and_restore(self):
        result = CHECK.check(self.complete())
        self.assertTrue(result["observationsComplete"])
        self.assertEqual(result["limitsConfirmed"], [80, 85, 95, 80])
        self.assertFalse(result["invokeAllowed"])
        self.assertNotIn("05d7129a", str(result))

    def test_refuses_a_mismatch_between_powerui_and_pmset(self):
        samples = self.complete()
        samples[2]["limit"] = 85
        self.assertIn("set95LimitDisagrees", CHECK.check(samples)["failures"])

    def test_retained_recovery_record_and_repeated_revision_are_incomplete(self):
        samples = self.complete()
        samples[2]["native"]["revision"] = samples[1]["native"]["revision"]
        samples[3]["native"]["hasRecoveryRecord"] = True
        result = CHECK.check(samples)
        self.assertFalse(result["observationsComplete"])
        self.assertTrue({"recoveryRevisionNotChanged", "restoredHasUnexpectedRecovery"} <= set(result["failures"]))

    def test_different_host_or_battery_power_does_not_count_as_the_same_trial(self):
        samples = self.complete()
        samples[1]["macOSBuild"] = "26A429"
        samples[2]["powerSource"] = "battery"
        self.assertTrue({"set85HostMismatch", "set95NotOnAC"} <= set(CHECK.check(samples)["failures"]))


if __name__ == "__main__":
    unittest.main()
