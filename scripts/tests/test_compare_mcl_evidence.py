import importlib.util
from pathlib import Path
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "compare-mcl-evidence.py"
SPEC = importlib.util.spec_from_file_location("compare_mcl_evidence", SCRIPT)
COMPARE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(COMPARE)


class ComparisonTests(unittest.TestCase):
    def sample(self, minute, phase, settings, raw, effective, charging=False):
        rows = [] if effective == 100 else [
            {"soc": effective, "reason": "manualChargeLimit", "terminated": False, "drain": True}
        ]
        return {
            "capturedAt": f"2026-12-11T22:{minute:02d}:00+00:00",
            "phase": phase, "macOS": "27.0", "macOSBuild": "26A428", "model": "Mac16,13",
            "settingsLimit": settings,
            "power": {"source": "ac", "percent": 80, "charging": charging},
            "powerUI": {"supported": True, "rawState": raw, "limit": effective,
                        "pmsetState": "entries" if rows else "noLimit", "pmsetEntries": rows},
            "topUpEvidence": {"verifiedHost": True, "activeConsoleUser": True, "acCorroborated": True,
                              "menuObservationBaselineReady": phase == "baseline",
                              "cappedReadbackCorroborated": effective == 80,
                              "prerequisiteFailures": [], "invokeAllowed": False},
        }

    def complete(self, saved_raw=3, temporary_raw=3):
        return [
            self.sample(0, "baseline", 80, 1, 80),
            self.sample(1, "saved-full", 100, saved_raw, 100),
            self.sample(2, "baseline", 80, 1, 80),
            self.sample(3, "temporary-top-up", 80, temporary_raw, 100, charging=True),
            self.sample(4, "restored", 80, 1, 80),
        ]

    def test_equal_observed_runtime_tuple_is_not_a_discriminator(self):
        report = COMPARE.compare(self.complete())
        self.assertTrue(report["observationsComplete"])
        self.assertFalse(report["observedRuntimeStatesDiffer"])
        self.assertFalse(report["invokeAllowed"])

    def test_different_observation_value_is_reported_without_granting_write_access(self):
        report = COMPARE.compare(self.complete(saved_raw=0, temporary_raw=3))
        self.assertTrue(report["observationsComplete"])
        self.assertTrue(report["observedRuntimeStatesDiffer"])
        self.assertFalse(report["invokeAllowed"])
        self.assertFalse(report["adapterOwnershipVerified"])

    def test_temporary_top_up_needs_ac_charging_and_a_distinct_saved_limit(self):
        samples = self.complete()
        samples[3]["power"]["charging"] = False
        samples[3]["settingsLimit"] = 100
        report = COMPARE.compare(samples)
        self.assertFalse(report["observationsComplete"])
        self.assertIn("temporaryTopUpNotCorroborated", report["failures"])
        self.assertIsNone(report["observedRuntimeStatesDiffer"])

    def test_unknown_active_policy_is_not_proof_of_no_cap(self):
        samples = self.complete()
        samples[1]["powerUI"]["pmsetState"] = "entries"
        samples[1]["powerUI"]["pmsetEntries"] = [{"soc": 80, "reason": None, "terminated": False}]
        self.assertIn("savedFullNotCorroborated", COMPARE.compare(samples)["failures"])

    def test_bad_chronology_host_and_missing_baseline_are_refused(self):
        samples = self.complete()
        samples[1]["capturedAt"] = samples[0]["capturedAt"]
        samples[2]["topUpEvidence"]["menuObservationBaselineReady"] = False
        samples[3]["macOSBuild"] = "26A429"
        report = COMPARE.compare(samples)
        self.assertFalse(report["observationsComplete"])
        self.assertTrue({"captureOrderInvalid", "hostMismatch", "baselineNotCorroborated"} <= set(report["failures"]))


if __name__ == "__main__":
    unittest.main()
