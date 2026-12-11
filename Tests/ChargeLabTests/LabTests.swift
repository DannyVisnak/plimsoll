import Foundation
import XCTest
@testable import ChargeLab

final class LabTests: XCTestCase {
    func testEncodingStripperOnlyRemovesOffsetsAfterWholeTypes() {
        XCTAssertEqual(MCLEncoding.stripOffsets("B24@0:8C16^@20"), "B@:C^@")
        XCTAssertEqual(MCLEncoding.stripOffsets("c24@0:8Q16^@"), "c@:Q^@")
        XCTAssertEqual(MCLEncoding.stripOffsets("B24@0:8[12c]16^@20"), "B24@0:8[12c]16^@20")
        XCTAssertEqual(MCLEncoding.stripOffsets("B24@0:8^0@"), "B24@0:8^0@")
    }

    func testAllowListIsExactAndSelectorSpecific() {
        for integer in ["c", "C", "s", "S", "i", "I", "q", "Q"] {
            XCTAssertTrue(MCLEncoding.allows(integer + "@:^@", for: .getLimit))
            for result in ["B", "c", "v"] {
                XCTAssertTrue(MCLEncoding.allows(result + "@:" + integer + "^@", for: .setLimit))
            }
        }
        XCTAssertTrue(MCLEncoding.allows("B24@0:8C16^@20", for: .setLimit))
        XCTAssertTrue(MCLEncoding.allows("c24@0:8Q16^@", for: .setLimit))
        XCTAssertTrue(MCLEncoding.allows("@24@0:8^@16", for: .getLimit))
        XCTAssertTrue(MCLEncoding.allows("B16@0:8", for: .isSupported))
        XCTAssertTrue(MCLEncoding.allows("c24@0:8^@16", for: .isEnabled))
        XCTAssertTrue(MCLEncoding.allows("v24@0:8^@16", for: .disable))
        XCTAssertTrue(MCLEncoding.allows("@16@0:8", for: .plainInit))
        XCTAssertTrue(MCLEncoding.allows("@24@0:8@16", for: .namedInit))

        for encoding in ["B@:B^@", "B@:^@", "B@:C^i", "B@:C^0@", "B@:C^@i",
                         "B@:C^\"NSError\"", "B@:C^\"NSError2\"", "B@:Cr^@", "b8@:C^@",
                         "8B@:C^@", "B@:C^@ ", "B@:C^@?"] {
            XCTAssertFalse(MCLEncoding.allows(encoding, for: .setLimit), encoding)
        }
        XCTAssertFalse(MCLEncoding.allows("v@:^@", for: .isEnabled))
        XCTAssertFalse(MCLEncoding.allows("B@:^@", for: .isSupported))
        XCTAssertFalse(MCLEncoding.allows("B@:^@", for: .enable))
        XCTAssertFalse(MCLEncoding.allows("B@:^@", for: .currentLimit))
    }

    func testReadOnlyEnabledDiagnosticAllowsOnlyObservedUInt64Signature() {
        XCTAssertTrue(MCLEncoding.allowsReadOnlyEnabledDiagnostic("Q24@0:8^@16"))
        XCTAssertFalse(MCLEncoding.allows("Q24@0:8^@16", for: .isEnabled))
        XCTAssertFalse(MCLEncoding.allowsReadOnlyEnabledDiagnostic("Q24@0:8^@16 "))
        XCTAssertFalse(MCLEncoding.allowsReadOnlyEnabledDiagnostic("Q24@0:8^@16i"))
        XCTAssertFalse(MCLEncoding.allowsReadOnlyEnabledDiagnostic("B24@0:8^@16"))
    }

    func testArgumentsAndPercentBounds() throws {
        XCTAssertEqual(try LabCommand.parse(["--help"]), .help)
        XCTAssertEqual(try LabCommand.parse(["smc-read", "--json"]), .smcRead(json: true))
        XCTAssertEqual(try LabCommand.parse(["smc-hold", "--yes"]), .smcHold(seconds: 120))
        XCTAssertEqual(try LabCommand.parse(["smc-hold", "--seconds", "30", "--yes"]), .smcHold(seconds: 30))
        XCTAssertEqual(try LabCommand.parse(["smc-hold", "--yes", "--seconds", "600"]), .smcHold(seconds: 600))
        XCTAssertEqual(try LabCommand.parse(["smc-hold", "--json", "--yes"]), .smcHold(seconds: 120, json: true))
        XCTAssertEqual(try LabCommand.parse(["smc-hold", "--seconds", "30", "--yes", "--json"]),
                       .smcHold(seconds: 30, json: true))
        XCTAssertEqual(try LabCommand.parse(["smc-restore"]), .smcRestore)
        XCTAssertEqual(try LabCommand.parse(["mcl-info"]), .mclInfo)
        XCTAssertEqual(try LabCommand.parse(["mcl-read", "--json"]), .mclRead(json: true))
        XCTAssertEqual(try LabCommand.parse(["mcl-set", "80", "--yes"]), .mclSet(percent: 80))
        XCTAssertEqual(try LabCommand.parse(["mcl-set", "100", "--yes"]), .mclSet(percent: 100))
        XCTAssertEqual(try LabCommand.parse(["mcl-restore", "--yes"]), .mclRestore)
        for percent in ["79", "101", "80.0", "NaN", "-80", "+80", " 80"] {
            XCTAssertThrowsError(try LabCommand.parse(["mcl-set", percent, "--yes"]), percent)
        }
        for args in [[], ["unknown"], ["--help", "--json"], ["smc-read", "--json", "--json"],
                     ["smc-hold", "--seconds", "29", "--yes"], ["smc-hold", "--seconds", "601", "--yes"],
                     ["smc-hold", "--seconds", "--yes"], ["smc-hold", "--yes", "--yes"],
                     ["smc-hold", "--seconds", "--yes", "60"],
                     ["smc-hold", "--json", "--json", "--yes"], ["smc-hold", "--json", "--seconds", "30"],
                     ["smc-hold", "--seconds", "30", "--seconds", "60", "--yes"],
                     ["mcl-restore", "--yes", "--yes"], ["mcl-set", "80", "--yes", "81"]] {
            XCTAssertThrowsError(try LabCommand.parse(args), "\(args)")
        }
        XCTAssertThrowsError(try LabCommand.parse(["smc-hold"])) { error in
            XCTAssertEqual((error as? LabUsageError)?.exitStatus, 4)
        }
        XCTAssertThrowsError(try LabCommand.parse(["mcl-set", "80"]))
    }

    func testHoldEvidenceSeparatesCompleteObservationFromRestoreAndHostIdentification() throws {
        let host = SMCHoldEvidence.Host(modelIdentifier: "MacBookAir10,1", macOSVersion: "15.4.1",
                                        macOSBuild: "24E263", isVirtualMachine: false)
        let restore = SMCRestoreResult(verified: true, recordRemoved: true, diagnostics: ["private diagnostics"])
        let timed = HoldResult(stop: .timeUp, chargingStopped: true, chargingResumed: true, restore: restore)
        let evidence = SMCHoldEvidence(host: host, requestedSeconds: 30, result: timed)
        let data = try JSONEncoder().encode(evidence)
        let value = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(value["schemaVersion"] as? Int, 1)
        XCTAssertEqual(value["requestedSeconds"] as? Int, 30)
        XCTAssertEqual(value["observationsComplete"] as? Bool, true)
        XCTAssertEqual(value["stopReason"] as? String, "timeUp")
        let machine = try XCTUnwrap(value["host"] as? [String: Any])
        XCTAssertEqual(machine["macOSBuild"] as? String, "24E263")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("private diagnostics"))

        let interrupted = HoldResult(stop: .signal, chargingStopped: true, chargingResumed: true, restore: restore)
        XCTAssertFalse(SMCHoldEvidence(host: host, requestedSeconds: 30, result: interrupted).observationsComplete)
        let noResume = HoldResult(stop: .timeUp, chargingStopped: true, chargingResumed: false, restore: restore)
        XCTAssertFalse(SMCHoldEvidence(host: host, requestedSeconds: 30, result: noResume).observationsComplete)
        let unidentified = SMCHoldEvidence.Host(modelIdentifier: "MacBookAir10,1", macOSVersion: "15.4.1",
                                                macOSBuild: nil, isVirtualMachine: false)
        XCTAssertFalse(SMCHoldEvidence(host: unidentified, requestedSeconds: 30, result: timed).observationsComplete)
    }

    func testNativeLimitCommandsRefuseEffectiveUIDZero() throws {
        for arguments in [["mcl-read"], ["mcl-read", "--json"], ["mcl-set", "80", "--yes"],
                          ["mcl-restore", "--yes"], ["mcl-set"]] {
            XCTAssertThrowsError(try LabCommand.parse(arguments, effectiveUID: 0)) { error in
                let refusal = error as? LabUsageError
                XCTAssertEqual(refusal?.exitStatus, 4)
                XCTAssertEqual(refusal?.errorDescription, "\(arguments[0]) must run without sudo.")
            }
        }
        XCTAssertEqual(try LabCommand.parse(["mcl-read"], effectiveUID: 501), .mclRead(json: false))
        XCTAssertEqual(try LabCommand.parse(["mcl-set", "80", "--yes"], effectiveUID: 501), .mclSet(percent: 80))
        XCTAssertEqual(try LabCommand.parse(["mcl-restore", "--yes"], effectiveUID: 501), .mclRestore)
        XCTAssertEqual(try LabCommand.parse(["mcl-info"], effectiveUID: 0), .mclInfo)
        XCTAssertEqual(try LabCommand.parse(["smc-restore"], effectiveUID: 0), .smcRestore)
    }

    func testWatchdogDecisionForEveryParentDeadlineAndRecordCombination() {
        for parentAlive in [true, false] {
            for deadlineReached in [true, false] {
                XCTAssertEqual(WatchdogAction.decide(parentAlive: parentAlive, deadlineReached: deadlineReached,
                                                     recordPresent: false), .exit)
            }
        }
        XCTAssertEqual(WatchdogAction.decide(parentAlive: true, deadlineReached: false, recordPresent: true), .wait)
        XCTAssertEqual(WatchdogAction.decide(parentAlive: false, deadlineReached: false, recordPresent: true), .restore)
        XCTAssertEqual(WatchdogAction.decide(parentAlive: true, deadlineReached: true, recordPresent: true), .restore)
        XCTAssertEqual(WatchdogAction.decide(parentAlive: false, deadlineReached: true, recordPresent: true), .restore)
    }

    func testNativeBaselineRequiresRestorableAndConsistentEvidence() {
        XCTAssertTrue(nativeState(enabled: true, limit: 85, pmset: .entries([85])).isRecoverable)
        XCTAssertTrue(nativeState(enabled: false, limit: 90, pmset: .noLimit).isRecoverable)
        XCTAssertFalse(nativeState(enabled: true, limit: 79, pmset: .entries([79])).isRecoverable)
        XCTAssertFalse(nativeState(enabled: true, limit: 85, pmset: .entries([80])).isRecoverable)
        XCTAssertFalse(nativeState(enabled: true, limit: 85, pmset: .entries([85, 90])).isRecoverable)
        XCTAssertFalse(nativeState(enabled: true, limit: 85, pmset: .entries([85, nil])).isRecoverable)
        XCTAssertFalse(nativeState(enabled: false, limit: nil, pmset: .unreadable).isRecoverable)
        XCTAssertFalse(nativeState(enabled: false, limit: 80, pmset: .entries([80])).isRecoverable)
    }

    func testObservedUnsignedPowerUIStatesRequireCorroboratingLimitAndPMSetEvidence() {
        XCTAssertEqual(MCLState.enabledFromObservedRaw(
            1, supported: true, limit: 80, pmset: .entries([80, 80])
        ), true)
        XCTAssertEqual(MCLState.enabledFromObservedRaw(
            1, supported: true, limit: 99, pmset: .entries([99, 99, 99])
        ), true)
        XCTAssertEqual(MCLState.enabledFromObservedRaw(
            3, supported: true, limit: 100, pmset: .noLimit
        ), false)

        typealias InvalidObservedState = (raw: UInt64, supported: Bool, limit: Int?, pmset: MCLPMSet)
        let invalidValues: [InvalidObservedState] = [
            (UInt64(1), true, Optional(80), MCLPMSet.entries([80, 80, 81])),
            (UInt64(1), true, Optional(80), MCLPMSet.entries([80, nil])),
            (UInt64(1), true, Optional(80), MCLPMSet.entries([])),
            (UInt64(1), true, Optional(80), MCLPMSet.entries([nil])),
            (UInt64(1), false, Optional(80), MCLPMSet.entries([80])),
            (UInt64(1), true, Optional(100), MCLPMSet.noLimit),
            (UInt64(3), true, Optional(80), MCLPMSet.entries([80, 80])),
            (UInt64(3), true, Optional(100), MCLPMSet.entries([100, 100])),
            (UInt64(0), true, Optional(80), MCLPMSet.entries([80])),
            (UInt64(2), true, Optional(80), MCLPMSet.entries([80])),
            (UInt64(4), true, Optional(100), MCLPMSet.noLimit),
        ]
        for (raw, supported, limit, pmset) in invalidValues {
            XCTAssertNil(MCLState.enabledFromObservedRaw(raw, supported: supported, limit: limit, pmset: pmset))
        }
    }

    func testNativeReadbackDistinguishesDisabledAndHundredPercentFallback() {
        let disabled = nativeState(enabled: false, limit: 85, pmset: .noLimit)
        let capped = nativeState(enabled: true, limit: 85, pmset: .entries([85]))
        let fallback = nativeState(enabled: true, limit: 100, pmset: .entries([100]))
        XCTAssertTrue(disabled.matchesDisabled)
        XCTAssertFalse(fallback.matchesDisabled)
        XCTAssertTrue(fallback.matchesLimit(100))
        XCTAssertTrue(capped.matchesLimit(85))
        XCTAssertTrue(nativeState(enabled: true, limit: 85, pmset: .entries([85, 85])).matchesLimit(85))
        XCTAssertFalse(capped.matchesLimit(100))
        XCTAssertFalse(nativeState(enabled: false, limit: 85, pmset: .entries([85])).matchesLimit(85))
        XCTAssertFalse(nativeState(enabled: true, limit: 85, pmset: .entries([85, 90])).matchesLimit(85))
    }

    func testWriteWrapperRejectsKeySizeAndValueBeforeBackendWrites() throws {
        let backend = FakeSMC()
        let guarded = GuardedSMC(backend: backend)
        let invalid: [(String, UInt32, UInt8)] = [
            ("CH0I", 1, 0), ("ch0b", 1, 0), ("CH0B", 2, 0), ("CH0B", 0, 0), ("CH0C", 1, 1)
        ]
        for (key, size, value) in invalid {
            XCTAssertThrowsError(try guarded.write(key: key, size: size, value: value))
        }
        backend.sizes[.ch0b] = 2
        XCTAssertThrowsError(try guarded.write(key: "CH0B", size: 1, value: 2))
        backend.sizes[.ch0b] = nil
        XCTAssertThrowsError(try guarded.write(key: "CH0B", size: 1, value: 2))
        XCTAssertTrue(backend.writes.isEmpty)
        try guarded.write(key: "CH0C", size: 1, value: 2)
        XCTAssertEqual(backend.writes, ["CH0C=2"])
    }

    func testHoldRestoresOnTimeUpAndClassifiesPostGraceSamples() throws {
        let fixture = HoldFixture()
        let result = try fixture.run()
        XCTAssertEqual(result.stop, .timeUp)
        XCTAssertEqual(result.qualificationExitStatus, 0)
        XCTAssertTrue(result.chargingStopped)
        XCTAssertTrue(result.chargingResumed)
        XCTAssertTrue(result.restore.verified)
        XCTAssertTrue(result.restore.recordRemoved)
        XCTAssertEqual(fixture.elapsed, [5, 10, 15, 20, 25])
        XCTAssertEqual(fixture.backend.writes, ["CH0B=2", "CH0C=2", "CH0B=0", "CH0C=0"])
        XCTAssertEqual(fixture.events, ["record", "arm", "remove"])
        XCTAssertFalse(fixture.removedBeforeVerified)
    }

    func testHoldRestoresOnSignalAndDoesNotWaitForNextSample() throws {
        let fixture = HoldFixture()
        fixture.clock.signalAt = 12
        let result = try fixture.run()
        XCTAssertEqual(result.stop, .signal)
        XCTAssertEqual(result.qualificationExitStatus, 4)
        XCTAssertEqual(fixture.elapsed, [5, 10])
        XCTAssertEqual(fixture.backend.releaseTimes, [12, 12])
        XCTAssertFalse(result.chargingStopped)
        XCTAssertTrue(result.restore.verified)
    }

    func testHoldRejectsAnAlreadyPausedBaselineBeforeAnyWrite() {
        let fixture = HoldFixture()
        fixture.initialCharging = false
        XCTAssertThrowsError(try fixture.run()) { error in
            guard let error = error as? SMCHoldError, case .chargingBaselineRequired = error else {
                return XCTFail("Expected qualification to require a charging baseline")
            }
        }
        XCTAssertTrue(fixture.backend.writes.isEmpty)
        XCTAssertTrue(fixture.events.isEmpty)
    }

    func testHoldDoesNotQualifyWhenChargeNeverResumes() throws {
        let fixture = HoldFixture()
        fixture.resumesCharging = false
        let result = try fixture.run()
        XCTAssertTrue(result.restore.verified)
        XCTAssertTrue(result.chargingStopped)
        XCTAssertFalse(result.chargingResumed)
        XCTAssertEqual(result.qualificationExitStatus, 4)
    }

    func testRecoveryTextIsPrintedBeforeFirstHardwareWrite() throws {
        let fixture = HoldFixture()
        _ = try fixture.run()
        XCTAssertEqual(Array(fixture.backend.events.prefix(3)), [
            "sudo plimsoll-lab smc-restore", "restart the Mac if that fails", "CH0B=2"
        ])
    }

    func testHoldRefusesToWriteWhenWatchdogIsUnavailable() {
        let fixture = HoldFixture()
        fixture.watchdogFails = true
        XCTAssertThrowsError(try fixture.run())
        XCTAssertTrue(fixture.backend.writes.isEmpty)
        XCTAssertEqual(fixture.events, ["record", "arm"])
    }

    func testHoldRestoresOnWallClockGapEvenIfMonotonicDeadlinePassed() throws {
        let fixture = HoldFixture()
        fixture.clock.extraWallTimeOnNextWait = 40
        fixture.clock.extraMonotonicTimeOnNextWait = 35
        let result = try fixture.run()
        XCTAssertEqual(result.stop, .clockGap)
        XCTAssertEqual(fixture.backend.releaseTimes, [40, 40])
        XCTAssertTrue(fixture.elapsed.isEmpty)
        XCTAssertTrue(result.restore.verified)
        XCTAssertTrue(result.restore.recordRemoved)
        XCTAssertFalse(fixture.removedBeforeVerified)
    }

    func testHoldRestoresOnWallClockGapWhileMonotonicClockBarelyMoves() throws {
        let fixture = HoldFixture()
        fixture.clock.extraWallTimeOnNextWait = 16
        let result = try fixture.run()
        XCTAssertEqual(result.stop, .clockGap)
        XCTAssertEqual(fixture.backend.releaseTimes, [5, 5])
        XCTAssertTrue(fixture.elapsed.isEmpty)
        XCTAssertTrue(result.restore.verified)
    }

    func testHoldRestoresOnInitialReadbackMismatch() throws {
        let fixture = HoldFixture()
        fixture.backend.ignoreInhibit = true
        let result = try fixture.run()
        XCTAssertEqual(result.stop, .failure("CH0B expected 02 but read 00."))
        XCTAssertEqual(fixture.backend.writes, ["CH0B=2", "CH0C=2", "CH0B=0", "CH0C=0"])
        XCTAssertTrue(result.restore.verified)
        XCTAssertEqual(fixture.elapsed, [])
        XCTAssertFalse(fixture.removedBeforeVerified)
    }

    func testSecondInhibitFailureRestoresBothKeys() throws {
        let fixture = HoldFixture()
        fixture.backend.throwOnSecondInhibit = true
        let result = try fixture.run()
        guard case .failure = result.stop else { return XCTFail("Expected a write failure") }
        XCTAssertTrue(result.restore.verified)
        XCTAssertEqual(fixture.backend.writes, ["CH0B=2", "CH0C=2", "CH0B=0", "CH0C=0"])
        XCTAssertEqual(Array(fixture.backend.events.suffix(3)), ["end inhibit writes", "CH0B=0", "CH0C=0"])
        XCTAssertFalse(fixture.removedBeforeVerified)
    }

    func testHoldKeepsRecordAfterAllRestoreAttemptsFailVerification() throws {
        let fixture = HoldFixture()
        fixture.backend.ignoreRelease = true
        let result = try fixture.run()
        XCTAssertFalse(result.restore.verified)
        XCTAssertFalse(result.restore.recordRemoved)
        XCTAssertEqual(fixture.events, ["record", "arm"])
        XCTAssertEqual(fixture.backend.writes.filter { $0 == "CH0B=0" }.count, 4)
        XCTAssertEqual(fixture.backend.writes.filter { $0 == "CH0C=0" }.count, 4)
    }

    func testHoldRetriesBeforeDeletingRecord() throws {
        let fixture = HoldFixture()
        fixture.backend.releaseFailuresRemaining = 2
        let result = try fixture.run()
        XCTAssertTrue(result.restore.verified)
        XCTAssertEqual(fixture.backend.writes.filter { $0 == "CH0B=0" }.count, 2)
        XCTAssertEqual(fixture.backend.writes.filter { $0 == "CH0C=0" }.count, 2)
        XCTAssertEqual(fixture.events, ["record", "arm", "remove"])
        XCTAssertFalse(fixture.removedBeforeVerified)
    }

    func testHoldPreflightRefusesBeforeArmingOrWriting() {
        let fixture = HoldFixture()
        fixture.backend.bytes[.ch0b] = 2
        XCTAssertThrowsError(try fixture.run())
        XCTAssertTrue(fixture.events.isEmpty)
        XCTAssertTrue(fixture.backend.writes.isEmpty)
    }

    func testHoldDoesNotWriteWhenRecordCreationFails() {
        let fixture = HoldFixture()
        XCTAssertThrowsError(try fixture.hold.run(
            seconds: 30,
            announceRecovery: { _ in },
            prepareInhibit: { throw FakeError.writeFailed },
            removeRecord: { XCTFail("Unexpected record removal") },
            sample: { _, _ in XCTFail("Unexpected sample") }
        ))
        XCTAssertTrue(fixture.backend.writes.isEmpty)
    }

    func testManualRestoreStillReleasesPresentKeyWhenOtherIsMissing() {
        let fixture = HoldFixture()
        fixture.backend.sizes[.ch0b] = nil
        fixture.backend.bytes[.ch0c] = 2
        let result = fixture.hold.restore(removeRecord: { XCTFail("Unexpected record removal") })
        XCTAssertFalse(result.verified)
        XCTAssertEqual(fixture.backend.bytes[.ch0c], 0)
        XCTAssertFalse(fixture.backend.writes.contains("CH0B=0"))
    }

    func testWatchdogCanVerifyReleaseWithoutRemovingRecordWhileAnInhibitWriteMayBeInFlight() {
        let fixture = HoldFixture()
        fixture.backend.bytes = [.ch0b: 2, .ch0c: 2]
        let result = fixture.hold.restore(removeRecord: nil)
        XCTAssertTrue(result.verified)
        XCTAssertFalse(result.recordRemoved)
        XCTAssertEqual(fixture.backend.writes, ["CH0B=0", "CH0C=0"])
        XCTAssertTrue(fixture.hold.releaseIsVerified())
        fixture.backend.bytes[.ch0c] = 2
        XCTAssertFalse(fixture.hold.releaseIsVerified())
    }
}

private func nativeState(enabled: Bool, limit: Int?, pmset: MCLPMSet) -> MCLState {
    MCLState(supported: true, enabled: enabled, limit: limit, pmset: pmset)
}

private enum FakeError: Error {
    case writeFailed
}

private final class FakeSMC: SMCBackend {
    var sizes: [SMCKey: UInt32] = [.ch0b: 1, .ch0c: 1]
    var bytes: [SMCKey: UInt8] = [.ch0b: 0, .ch0c: 0]
    var writes: [String] = []
    var events: [String] = []
    var readsAfterLastWrite: Set<SMCKey> = []
    var releaseTimes: [TimeInterval] = []
    var now: () -> TimeInterval = { 0 }
    var ignoreInhibit = false
    var ignoreRelease = false
    var releaseFailuresRemaining = 0
    var throwOnSecondInhibit = false

    func read(_ key: SMCKey) throws -> SMCKeyReading? {
        guard let size = sizes[key], let byte = bytes[key] else { return nil }
        readsAfterLastWrite.insert(key)
        return SMCKeyReading(size: size, type: "hex_", bytes: [byte])
    }

    func write(_ key: SMCKey, value: SMCByte) throws {
        let event = "\(key.rawValue)=\(value.rawValue)"
        writes.append(event)
        events.append(event)
        readsAfterLastWrite.removeAll()
        if value == .inhibit {
            if key == .ch0c && throwOnSecondInhibit { throw FakeError.writeFailed }
            if ignoreInhibit { return }
        }
        if value == .release {
            releaseTimes.append(now())
            if ignoreRelease { return }
            if releaseFailuresRemaining > 0 {
                releaseFailuresRemaining -= 1
                return
            }
        }
        bytes[key] = value.rawValue
    }
}

private final class FakeClock: HoldClock {
    var now: TimeInterval = 0
    var wallNow: TimeInterval = 0
    var signalAt: TimeInterval?
    var extraWallTimeOnNextWait: TimeInterval = 0
    var extraMonotonicTimeOnNextWait: TimeInterval = 0
    var interrupted: Bool { signalAt.map { now >= $0 } ?? false }

    func wait(seconds: TimeInterval, interruptible: Bool) {
        let previous = now
        if interruptible, let signalAt = signalAt {
            now = max(now, min(signalAt, now + seconds))
        } else {
            now += seconds
        }
        wallNow += now - previous + extraWallTimeOnNextWait
        now += extraMonotonicTimeOnNextWait
        extraWallTimeOnNextWait = 0
        extraMonotonicTimeOnNextWait = 0
    }
}

private final class HoldFixture {
    let backend = FakeSMC()
    let clock = FakeClock()
    var events: [String] = []
    var elapsed: [Int] = []
    var removedBeforeVerified = false
    var watchdogFails = false
    var initialCharging = true
    var resumesCharging = true
    lazy var hold = SMCHold(backend: backend, clock: clock, battery: { [unowned self] in
        let charging = self.backend.bytes.values.allSatisfy { $0 == 0 }
            && (self.clock.now == 0 ? self.initialCharging : self.resumesCharging)
        return HoldBattery(percent: 42, externalPowerConnected: true, isCharging: charging,
                           amperage: charging ? 100 : 0)
    })

    init() {
        backend.now = { [weak self] in self?.clock.now ?? 0 }
    }

    func run() throws -> HoldResult {
        try hold.run(
            seconds: 30,
            announceRecovery: { self.backend.events.append(contentsOf: $0) },
            prepareInhibit: {
                self.events.append("record")
                self.events.append("arm")
                if self.watchdogFails { throw FakeError.writeFailed }
                return { self.backend.events.append("end inhibit writes") }
            },
            removeRecord: {
                self.removedBeforeVerified = self.backend.readsAfterLastWrite != Set(SMCKey.allCases)
                    || self.backend.bytes.values.contains { $0 != 0 }
                self.events.append("remove")
            },
            sample: { seconds, _ in self.elapsed.append(seconds) }
        )
    }
}
