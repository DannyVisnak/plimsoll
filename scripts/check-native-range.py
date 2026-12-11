#!/usr/bin/env python3
import argparse
import json
from pathlib import Path
from uuid import UUID


HOST = ("Mac16,13", "27.0", "26A428")
STEPS = (("baseline", 80), ("set85", 85), ("set95", 95), ("restored", 80))
LIMITS = [80, 85, 90, 95]


def owned_revision(native, limit):
    if (native.get("hasRecoveryRecord") is not True or native.get("canRestore") is not True
            or native.get("originalLimit") != 80 or native.get("ownedLimit") != limit):
        return None
    value = native.get("revision")
    try:
        return UUID(value) if isinstance(value, str) else None
    except ValueError:
        return None


def check(samples):
    if len(samples) != len(STEPS) or any(not isinstance(sample, dict) for sample in samples):
        raise ValueError("Invalid native range capture series")
    failures = []
    confirmed = []
    owned = []
    for (phase, limit), sample in zip(STEPS, samples):
        initial_failure_count = len(failures)
        if tuple(sample.get(field) for field in ("modelIdentifier", "macOSVersion", "macOSBuild")) != HOST:
            failures.append(phase + "HostMismatch")
        if sample.get("powerSource") != "external":
            failures.append(phase + "NotOnAC")

        native = sample.get("native")
        if not isinstance(native, dict):
            failures.append(phase + "NativeStatusMissing")
            continue
        if native.get("state") != "ready" or native.get("settableLimits") != LIMITS:
            failures.append(phase + "NativeControlNotReady")
        if sample.get("limit") != limit or native.get("currentLimit") != limit:
            failures.append(phase + "LimitDisagrees")

        if phase in ("set85", "set95"):
            revision = owned_revision(native, limit)
            if revision is None:
                failures.append(phase + "OwnedRecoveryMissing")
            else:
                owned.append(revision)
        elif (native.get("hasRecoveryRecord") is not False
              or any(native.get(key) is not None for key in ("originalLimit", "ownedLimit", "revision"))):
            failures.append(phase + "HasUnexpectedRecovery")
        if len(failures) == initial_failure_count:
            confirmed.append(limit)

    if len(owned) == 2 and owned[0] == owned[1]:
        failures.append("recoveryRevisionNotChanged")
    return {
        "observationsComplete": not failures,
        "limitsConfirmed": confirmed,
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
    parser.add_argument("baseline", type=Path)
    parser.add_argument("set85", type=Path)
    parser.add_argument("set95", type=Path)
    parser.add_argument("restored", type=Path)
    args = parser.parse_args()
    try:
        report = check([load(path) for path in (args.baseline, args.set85, args.set95, args.restored)])
    except (OSError, ValueError):
        report = {"observationsComplete": False, "limitsConfirmed": [],
                  "invokeAllowed": False, "failures": ["invalidCapture"]}
    print(json.dumps(report, indent=2, sort_keys=True))
    return 0 if report["observationsComplete"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
