#!/usr/bin/env python3
import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import subprocess
import sys


def read(argv):
    result = subprocess.run(argv, capture_output=True, text=True, timeout=15, check=True)
    return result.stdout.strip()


def percent(value):
    return value if type(value) is int and 0 <= value <= 100 else None


def flag(value):
    return value if type(value) is bool else None


def power_state(output):
    source = re.match(r"Now drawing from '([^']+)'", output)
    reading = re.search(
        r"\b(\d{1,3})%;\s*(charging|not charging|discharging|charged|finishing charge)\b",
        output,
        re.IGNORECASE,
    )
    label = source.group(1) if source else None
    status = reading.group(2).lower() if reading else None
    return {
        "source": {"AC Power": "ac", "Battery Power": "battery"}.get(label, "unknown"),
        "percent": percent(int(reading.group(1))) if reading else None,
        "charging": status in {"charging", "finishing charge"} if status else None,
    }


def policy_entry(row):
    reason = row.get("reason")
    # Keep only identifier-shaped OS reasons. Never include the owner PID.
    return {
        "soc": percent(row.get("soc")),
        "reason": reason if isinstance(reason, str) and re.fullmatch(r"[A-Za-z0-9_]{1,48}", reason) else None,
        "terminated": flag(row.get("terminated")),
        "noChargeToFull": flag(row.get("noChargeToFull")),
        "drain": flag(row.get("drain")),
    }


def power_ui(output):
    report = json.loads(output)
    if not isinstance(report, dict):
        raise ValueError("Invalid lab JSON")
    state = report.get("state", report)
    entries = report.get("pmsetEntries")
    if not isinstance(state, dict) or type(state.get("supported")) is not bool:
        raise ValueError("Missing or invalid PowerUI state")
    if not isinstance(entries, list) or not all(isinstance(row, dict) for row in entries):
        raise ValueError("Missing or invalid active limit entries")
    pmset = state.get("pmset")
    if not isinstance(pmset, dict) or len(pmset) != 1:
        raise ValueError("Missing or invalid pmset state")
    label = next(iter(pmset))
    if label not in {"entries", "noLimit", "unreadable"}:
        raise ValueError("Unrecognized pmset state")
    raw = report.get("enabledRawUInt64")
    return {
        "supported": state["supported"],
        "rawState": raw if type(raw) is int and 0 <= raw < 1 << 64 else None,
        "enabled": flag(state.get("enabled")),
        "limit": percent(state.get("limit")),
        "pmsetState": label,
        "pmsetEntries": [policy_entry(row) for row in entries],
    }


def observed_abi(metadata):
    lines = metadata.splitlines()

    def encoding(selector):
        start = f"{selector} present encoding="
        matches = [line[len(start):] for line in lines if line.startswith(start)]
        if len(matches) == 1 and re.fullmatch(r"[BCQ0-9@:^]{1,48}", matches[0]):
            return matches[0]
        return None

    return {
        "clientPresent": "PowerUI framework loaded: true." in lines and
                         "PowerUISmartChargeClient present: true." in lines,
        "enabledEncoding": encoding("isMCLCurrentlyEnabled:"),
        "temporaryDisableEncoding": encoding("temporarilyDisableMCL:"),
    }


def optional_read(invoke, argv):
    try:
        return invoke(argv)
    except (OSError, subprocess.SubprocessError):
        return None


def top_up_report(snapshot, power_after, abi, console_uid, arm64, virtual_machine):
    failures = []
    verified_host = (
        (snapshot["model"], snapshot["macOS"], snapshot["macOSBuild"]) == ("Mac16,13", "27.0", "26A428")
        and arm64 == "1" and virtual_machine == "0"
    )
    active_console_user = console_uid == str(os.geteuid())
    ac_corroborated = snapshot["power"]["source"] == power_after["source"] == "ac"
    if not verified_host:
        failures.append("unverifiedHost")
    if not active_console_user:
        failures.append("inactiveConsoleUser")
    if not ac_corroborated:
        failures.append("acNotCorroborated")
    if not abi["clientPresent"] or (abi["enabledEncoding"], abi["temporaryDisableEncoding"]) != (
        "Q24@0:8^@16", "B24@0:8^@16"
    ):
        failures.append("unobservedABI")

    baseline = snapshot["settingsLimit"]
    state = snapshot["powerUI"]
    active_entries = [entry for entry in state["pmsetEntries"] if entry["terminated"] is not True]
    corroborated = (
        baseline in {80, 90} and state["supported"] and state["rawState"] == 1 and state["limit"] == baseline
        and state["pmsetState"] == "entries" and bool(active_entries)
        and all(row["soc"] == baseline and row["reason"] == "manualChargeLimit" and row["drain"] is not True
                for row in active_entries)
    )
    if snapshot["phase"] == "baseline":
        if not corroborated:
            failures.append("baselineNotCorroborated")
        elif not all(power["source"] == "ac" and power["charging"] is False and power["percent"] is not None
                     and power["percent"] >= baseline for power in (snapshot["power"], power_after)):
            failures.append("baselineNotHolding")
        baseline_ready = not failures
    else:
        baseline_ready = None

    return {
        "abi": abi,
        "verifiedHost": verified_host,
        "activeConsoleUser": active_console_user,
        "acCorroborated": ac_corroborated,
        "powerAfter": power_after,
        "cappedReadbackCorroborated": corroborated,
        "menuObservationBaselineReady": baseline_ready,
        "prerequisiteFailures": failures,
        "invokeAllowed": False,
        "mutationBlockers": [
            "appleMenuComparisonUnverified",
            "selectorEquivalenceUnverified",
            "overrideOwnershipUnverified",
            "overrideTerminationUnverified",
            "overrideRecoveryUnverified",
        ],
    }


def snapshot(binary, phase, settings_limit, invoke=read, *, top_up_evidence=False):
    if top_up_evidence and (os.geteuid() == 0 or os.getuid() != os.geteuid()):
        raise PermissionError("top-up evidence requires an unprivileged user")
    version = invoke(["/usr/bin/sw_vers", "-productVersion"])
    build = invoke(["/usr/bin/sw_vers", "-buildVersion"])
    model = invoke(["/usr/sbin/sysctl", "-n", "hw.model"])
    battery = invoke(["/usr/bin/pmset", "-g", "batt"])
    lab = invoke([str(binary), "mcl-read", "--json"])
    payload = {
        "capturedAt": datetime.now(timezone.utc).isoformat(),
        "phase": phase,
        "macOS": version,
        "macOSBuild": build,
        "model": model,
        "settingsLimit": settings_limit,
        "power": power_state(battery),
        "powerUI": power_ui(lab),
    }
    if top_up_evidence:
        power_after = power_state(invoke(["/usr/bin/pmset", "-g", "batt"]))
        abi = observed_abi(optional_read(invoke, [str(binary), "mcl-info"]) or "")
        console_uid = optional_read(invoke, ["/usr/bin/stat", "-f", "%u", "/dev/console"])
        arm64 = optional_read(invoke, ["/usr/sbin/sysctl", "-n", "hw.optional.arm64"])
        virtual_machine = optional_read(invoke, ["/usr/sbin/sysctl", "-n", "kern.hv_vmm_present"])
        payload["topUpEvidence"] = top_up_report(payload, power_after, abi, console_uid, arm64, virtual_machine)
    return payload

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--lab-binary", type=Path, required=True)
    parser.add_argument(
        "--phase", choices=("baseline", "saved-full", "temporary-top-up", "restored"), required=True
    )
    parser.add_argument("--settings-limit", type=int, choices=(80, 85, 90, 95, 100))
    parser.add_argument("--top-up-evidence", action="store_true")
    args = parser.parse_args()
    try:
        payload = snapshot(args.lab_binary.resolve(), args.phase, args.settings_limit, top_up_evidence=args.top_up_evidence)
    except (OSError, ValueError, subprocess.SubprocessError):
        print("Charge-state capture failed.", file=sys.stderr)
        return 1
    print(json.dumps(payload, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
