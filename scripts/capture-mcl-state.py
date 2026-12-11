#!/usr/bin/env python3
import argparse
from datetime import datetime, timezone
import json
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


def snapshot(binary, phase, settings_limit, invoke=read):
    version = invoke(["/usr/bin/sw_vers", "-productVersion"])
    build = invoke(["/usr/bin/sw_vers", "-buildVersion"])
    model = invoke(["/usr/sbin/sysctl", "-n", "hw.model"])
    battery = invoke(["/usr/bin/pmset", "-g", "batt"])
    lab = invoke([str(binary), "mcl-read", "--json"])
    return {
        "capturedAt": datetime.now(timezone.utc).isoformat(),
        "phase": phase,
        "macOS": version,
        "macOSBuild": build,
        "model": model,
        "settingsLimit": settings_limit,
        "power": power_state(battery),
        "powerUI": power_ui(lab),
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--lab-binary", type=Path, required=True)
    parser.add_argument(
        "--phase", choices=("baseline", "saved-full", "temporary-top-up", "restored"), required=True
    )
    parser.add_argument("--settings-limit", type=int, choices=(80, 85, 90, 95, 100))
    args = parser.parse_args()
    try:
        payload = snapshot(args.lab_binary.resolve(), args.phase, args.settings_limit)
    except (OSError, ValueError, subprocess.SubprocessError):
        print("Charge-state capture failed.", file=sys.stderr)
        return 1
    print(json.dumps(payload, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
