import importlib.util
import inspect
import json
from pathlib import Path
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[1] / "capture-mcl-state.py"
SPEC = importlib.util.spec_from_file_location("capture_mcl_state", SCRIPT)
CAPTURE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CAPTURE)


class CaptureTopUpEvidenceTests(unittest.TestCase):
    info = (
        "PowerUI framework loaded: true.\n"
        "PowerUISmartChargeClient present: true.\n"
        "isMCLCurrentlyEnabled: present encoding=Q24@0:8^@16\n"
        "temporarilyDisableMCL: present encoding=B24@0:8^@16\n"
    )
    on_ac = "Now drawing from 'AC Power'\n -InternalBattery 80%; not charging; 0:00 remaining"
    on_battery = "Now drawing from 'Battery Power'\n -InternalBattery 80%; discharging; 2:00 remaining"

    def setUp(self):
        self.calls = []
        self.power = iter([self.on_ac, self.on_ac])
        self.metadata = self.info
        self.console_user = "501"
        self.virtual_machine = "0"
        self.build = "26A428"
        self.limit_rows = [
            {"soc": 80, "reason": "manualChargeLimit", "terminated": False},
            {"soc": 80, "reason": "manualChargeLimit", "terminated": False},
        ]

    def invoke(self, argv):
        self.calls.append(argv)
        if argv == ["/usr/bin/pmset", "-g", "batt"]:
            return next(self.power)
        if argv == ["/fixture/plimsoll-lab", "mcl-read", "--json"]:
            payload = {"supported": True, "enabledRawUInt64": 1, "limit": 80,
                       "pmset": {"entries": {}}, "pmsetEntries": self.limit_rows}
            return json.dumps(payload)
        return {
            ("/usr/bin/sw_vers", "-productVersion"): "27.0",
            ("/usr/bin/sw_vers", "-buildVersion"): self.build,
            ("/usr/sbin/sysctl", "-n", "hw.model"): "Mac16,13",
            ("/usr/sbin/sysctl", "-n", "hw.optional.arm64"): "1",
            ("/usr/sbin/sysctl", "-n", "kern.hv_vmm_present"): self.virtual_machine,
            ("/usr/bin/stat", "-f", "%u", "/dev/console"): self.console_user,
            ("/fixture/plimsoll-lab", "mcl-info"): self.metadata,
        }[tuple(argv)]

    def evidence(self, phase="baseline", settings=80, uid=501):
        with patch.object(CAPTURE.os, "getuid", return_value=uid), patch.object(CAPTURE.os, "geteuid", return_value=uid):
            snapshot = CAPTURE.snapshot(Path("/fixture/plimsoll-lab"), phase, settings,
                                        invoke=self.invoke, top_up_evidence=True)
        return snapshot["topUpEvidence"]

    def test_explicit_read_only_opt_in_exists(self):
        self.assertIn("top_up_evidence", inspect.signature(CAPTURE.snapshot).parameters)

    def test_exact_paired_baseline_only_qualifies_for_an_apple_menu_observation(self):
        evidence = self.evidence()
        self.assertTrue(evidence["menuObservationBaselineReady"])
        self.assertFalse(evidence["invokeAllowed"])
        self.assertEqual(evidence["prerequisiteFailures"], [])
        self.assertIn("overrideOwnershipUnverified", evidence["mutationBlockers"])
        self.assertIn("overrideTerminationUnverified", evidence["mutationBlockers"])
        self.assertEqual(evidence["abi"]["enabledEncoding"], "Q24@0:8^@16")
        self.assertEqual(evidence["abi"]["temporaryDisableEncoding"], "B24@0:8^@16")
        self.assertEqual([command[1] for command in self.calls if command[0].endswith("plimsoll-lab")],
                         ["mcl-read", "mcl-info"])

    def test_drain_policy_flag_does_not_contradict_an_observed_hold(self):
        for row in self.limit_rows:
            row["drain"] = True
        evidence = self.evidence()
        self.assertTrue(evidence["menuObservationBaselineReady"])
        self.assertFalse(evidence["invokeAllowed"])

    def test_not_charging_far_above_cap_is_not_a_hold_for_the_menu_test(self):
        high = self.on_ac.replace("80%", "100%")
        self.power = iter([high, high])
        self.assertIn("baselineNotHolding", self.evidence()["prerequisiteFailures"])

    def test_duplicate_or_compatible_but_unobserved_abi_is_refused(self):
        self.metadata = self.info.replace("B24@0:8^@16", "B24@0:8^@16, B24@0:8^@16")
        self.assertIn("unobservedABI", self.evidence()["prerequisiteFailures"])
        self.power = iter([self.on_ac, self.on_ac])
        self.metadata = self.info.replace("Q24@0:8^@16", "B24@0:8^@16")
        self.assertIn("unobservedABI", self.evidence()["prerequisiteFailures"])

    def test_no_scope_inference_from_virtual_host_wrong_console_or_power_change(self):
        self.power = iter([self.on_ac, self.on_battery])
        self.console_user = "502"
        self.virtual_machine = "1"
        self.build = "26A429"
        evidence = self.evidence()
        self.assertFalse(evidence["menuObservationBaselineReady"])
        self.assertEqual(set(evidence["prerequisiteFailures"]),
                         {"unverifiedHost", "inactiveConsoleUser", "acNotCorroborated", "baselineNotHolding"})
        self.assertNotIn("502", json.dumps(evidence))

    def test_manual_100_or_divergent_active_rows_never_count_as_a_baseline(self):
        self.assertIn("baselineNotCorroborated", self.evidence(settings=100)["prerequisiteFailures"])
        self.power = iter([self.on_ac, self.on_ac])
        self.limit_rows[1]["soc"] = 90
        self.assertIn("baselineNotCorroborated", self.evidence()["prerequisiteFailures"])

    def test_top_up_sample_is_still_collected_without_classifying_it_as_a_baseline(self):
        evidence = self.evidence(phase="temporary-top-up")
        self.assertIsNone(evidence["menuObservationBaselineReady"])
        self.assertFalse(evidence["invokeAllowed"])

    def test_root_is_refused_before_any_children_start(self):
        with self.assertRaises(PermissionError):
            self.evidence(uid=0)
        self.assertEqual(self.calls, [])

    def test_existing_capture_retains_its_output_and_invocations_without_opt_in(self):
        response = CAPTURE.snapshot(Path("/fixture/plimsoll-lab"), "baseline", 80, invoke=self.invoke)
        self.assertNotIn("topUpEvidence", response)
        self.assertEqual(self.calls[-1], ["/fixture/plimsoll-lab", "mcl-read", "--json"])
        self.assertEqual(len(self.calls), 5)


if __name__ == "__main__":
    unittest.main()
