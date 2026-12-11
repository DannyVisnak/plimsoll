#!/usr/bin/env python3
import argparse
from datetime import datetime
import json
from pathlib import Path


PHASES = ("baseline", "saved-full", "baseline", "temporary-top-up", "restored")
QUALIFIED_HOST = ("Mac16,13", "27.0", "26A428")


def capture_time(sample):
    try:
        time = datetime.fromisoformat(sample.get("capturedAt", ""))
        return time if time.utcoffset() is not None else None
    except (TypeError, ValueError):
        return None


def runtime_signature(sample):
    state = sample.get("powerUI")
    if not isinstance(state, dict) or state.get("supported") is not True:
        return None
    rows = state.get("pmsetEntries")
    raw = state.get("rawState")
    limit = state.get("limit")
    if not isinstance(rows, list) or type(raw) is not int or not 0 <= raw < 1 << 64:
        return None
    if type(limit) is not int or not 80 <= limit <= 100:
        return None
    if state.get("pmsetState") == "noLimit" and rows:
        return None
    if state.get("pmsetState") not in ("entries", "noLimit"):
        return None

    manual_limits = []
    for row in rows:
        if not isinstance(row, dict):
            return None
        if row.get("terminated") is True:
            continue
        if row.get("terminated") is not False:
            return None
        reason = row.get("reason")
        if reason == "optimizedBatteryCharging":
            continue
        if reason != "manualChargeLimit":
            return None
        value = row.get("soc")
        if type(value) is not int or not 80 <= value <= 100:
            return None
        manual_limits.append(value)
    return raw, limit, tuple(sorted(set(manual_limits)))


def compare(samples):
    failures = []
    if len(samples) != len(PHASES) or any(not isinstance(sample, dict) for sample in samples):
        raise ValueError("Invalid capture series")
    if tuple(sample.get("phase") for sample in samples) != PHASES:
        failures.append("phaseOrderInvalid")
    times = [capture_time(sample) for sample in samples]
    if any(time is None for time in times) or any(a >= b for a, b in zip(times, times[1:])):
        failures.append("captureOrderInvalid")
    if any((sample.get("model"), sample.get("macOS"), sample.get("macOSBuild")) != QUALIFIED_HOST
           for sample in samples):
        failures.append("hostMismatch")

    gates = [sample.get("topUpEvidence", {}) for sample in samples]
    if any(not isinstance(gate, dict) or gate.get("invokeAllowed") is not False
           or gate.get("prerequisiteFailures") != []
           or not all(gate.get(field) is True for field in ("verifiedHost", "activeConsoleUser", "acCorroborated"))
           for gate in gates):
        failures.append("readOnlyScopeNotCorroborated")
    if any(not isinstance(sample.get("power"), dict) or sample["power"].get("source") != "ac"
           for sample in samples):
        failures.append("acNotCorroborated")

    baseline = samples[0].get("settingsLimit")
    baseline_signature = (1, baseline, (baseline,))
    before, saved, before_top_up, temporary, restored = [runtime_signature(sample) for sample in samples]
    if (type(baseline) is not int or baseline not in {80, 90} or samples[2].get("settingsLimit") != baseline
            or before != baseline_signature or before_top_up != baseline_signature
            or any(not isinstance(gates[index], dict) or gates[index].get("menuObservationBaselineReady") is not True
                   for index in (0, 2))):
        failures.append("baselineNotCorroborated")
    if samples[1].get("settingsLimit") != 100 or saved is None or saved[1:] != (100, ()):
        failures.append("savedFullNotCorroborated")
    power = samples[3].get("power")
    if (samples[3].get("settingsLimit") != baseline or temporary is None or temporary[1:] != (100, ())
            or not isinstance(power, dict) or power.get("charging") is not True):
        failures.append("temporaryTopUpNotCorroborated")
    if samples[4].get("settingsLimit") != baseline or restored != baseline_signature:
        failures.append("restoreNotCorroborated")

    return {
        "observationsComplete": not failures,
        "observedRuntimeStatesDiffer": saved != temporary if not failures else None,
        "adapterOwnershipVerified": False,
        "invokeAllowed": False,
        "failures": failures,
    }


def load(path):
    with path.open("rb") as file:
        data = file.read(65537)
    if len(data) > 65536:
        raise ValueError("Capture too large")
    return json.loads(data)


def main():
    parser = argparse.ArgumentParser()
    for arg in ("baseline", "saved-full", "baseline-after-restore", "temporary-top-up", "restored"):
        parser.add_argument(f"--{arg}", type=Path, required=True)
    args = parser.parse_args()
    files = (args.baseline, args.saved_full, args.baseline_after_restore, args.temporary_top_up, args.restored)
    try:
        report = compare([load(path) for path in files])
    except (OSError, ValueError):
        report = {"observationsComplete": False, "observedRuntimeStatesDiffer": None,
                  "adapterOwnershipVerified": False, "invokeAllowed": False, "failures": ["invalidCapture"]}
    print(json.dumps(report, indent=2, sort_keys=True))
    return 0 if report["observationsComplete"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
