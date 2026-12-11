import ChargeCore
import Foundation
import XCTest
@testable import PlimsollPresentation

final class LocalChargingStoreTests: XCTestCase {
    private let baseline = Date(timeIntervalSince1970: 1_800_000_000)

    func testPresetsStartUnsetAndRequireAdvertisedCurrentCapability() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LocalChargingStore(directory: folder)
        let ready = try status(at: 0, limits: [80, 85, 90, 95])
        let unset = try await store.presetLimit(.dock)
        let refused = try await store.savePreset(.travel, limit: 100, status: ready, at: baseline)
        let saved = try await store.savePreset(.travel, limit: 95, status: ready, at: baseline)
        XCTAssertNil(unset)
        XCTAssertFalse(refused)
        XCTAssertTrue(saved)

        let reopened = LocalChargingStore(directory: folder)
        let stored = try await reopened.presetLimit(.travel)
        let approved = try await reopened.preparePreset(.travel, status: ready, at: baseline)
        let stale = try await reopened.preparePreset(.travel, status: ready, at: baseline.addingTimeInterval(31))
        let onBattery = try await reopened.preparePreset(.travel, status: status(at: 0, power: "battery"), at: baseline)
        let capabilityChanged = try await reopened.preparePreset(.travel, status: status(at: 0, limits: [80, 90]), at: baseline)
        XCTAssertEqual(stored, 95)
        XCTAssertEqual(approved?.limit, 95)
        XCTAssertNil(stale)
        XCTAssertNil(onBattery)
        XCTAssertNil(capabilityChanged)
    }

    func testTimelineRecordsTransitionsAcrossRestartWithoutReplayingStaleOrDuplicateSamples() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LocalChargingStore(directory: folder)
        try await store.record(status(at: 0), at: baseline)
        try await store.record(status(at: 1, charging: true, state: "chargingTowardLimit"), at: baseline.addingTimeInterval(1))
        try await store.record(status(at: 2, charging: true, state: "chargingPastLimit", percent: 86), at: baseline.addingTimeInterval(2))
        try await store.record(status(at: 3, charging: true, state: "chargingPastLimit", percent: 87), at: baseline.addingTimeInterval(3))

        let reopened = LocalChargingStore(directory: folder)
        try await reopened.record(status(at: 3, state: "holdingAtLimit"), at: baseline.addingTimeInterval(3))
        try await reopened.record(status(at: 1, power: "battery", limit: nil), at: baseline.addingTimeInterval(4))
        try await reopened.record(status(at: 4, limit: 90, percent: 87), at: baseline.addingTimeInterval(4))
        let events = try await reopened.timeline(at: baseline.addingTimeInterval(4))
        XCTAssertEqual(events.map(\.kind), [.chargingStarted, .aboveLimitObserved, .chargingStopped, .limitChanged, .aboveLimitCleared])
        XCTAssertEqual(events.filter { $0.kind == .aboveLimitObserved }.first?.cause, .unknown)
        XCTAssertEqual(events.filter { $0.kind == .limitChanged }.first?.previousLimit, 80)
        XCTAssertEqual(events.filter { $0.kind == .limitChanged }.first?.limit, 90)
    }

    func testUnavailableAndBatteryOnlySamplesDoNotInventLimitChangesOrEndAnOvershoot() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LocalChargingStore(directory: folder)
        try await store.record(status(at: 0, state: "aboveLimitNotCharging", percent: 87), at: baseline)
        try await store.record(status(at: 1, power: "unknown", state: "unknown", limit: nil), at: baseline.addingTimeInterval(1))
        try await store.record(status(at: 2, power: "battery", state: "noLimitSet", limit: nil, percent: 87), at: baseline.addingTimeInterval(2))
        try await store.record(status(at: 3, power: "external", state: "unknown", limit: nil, percent: 87), at: baseline.addingTimeInterval(3))
        try await store.record(status(at: 4, state: "aboveLimitNotCharging", percent: 87), at: baseline.addingTimeInterval(4))
        let events = try await store.timeline(at: baseline.addingTimeInterval(4))
        XCTAssertEqual(events.map(\.kind), [.aboveLimitObserved, .powerDisconnected, .powerConnected])
    }

    func testNoActiveLimitDoesNotCreateAPermanentOneHundredPercentHistoryEntry() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LocalChargingStore(directory: folder)
        try await store.record(status(at: 0), at: baseline)
        let next = baseline.addingTimeInterval(1)
        try await store.record(status(at: 1, charging: true, state: "noLimitSet", limit: 100), at: next)
        let events = try await store.timeline(at: next)
        XCTAssertEqual(events.map(\.kind), [.chargingStarted])
        XCTAssertNil(events.first?.limit)
    }

    func testExportFromMissingStoreDoesNotCreateDirectoryOrLock() throws {
        let folder = temporaryFolder()
        let data = try LocalChargingStore.exportHistoryJSON(from: folder, at: baseline)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, 1)
        XCTAssertEqual((object["events"] as? [Any])?.count, 0)
        XCTAssertEqual((object["automation"] as? [Any])?.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testExportDoesNotModifyTheArchiveOrIncludePresetConfiguration() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LocalChargingStore(directory: folder)
        let ready = try status(at: 0)
        _ = try await store.savePreset(.travel, limit: 95, status: ready, at: baseline)
        try await store.record(ready, at: baseline)
        try await store.record(status(at: 1, power: "battery"), at: baseline.addingTimeInterval(1))
        let archive = folder.appendingPathComponent("local-charging.json")
        let before = try Data(contentsOf: archive)
        let data = try LocalChargingStore.exportHistoryJSON(from: folder, at: baseline.addingTimeInterval(1))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let events = try XCTUnwrap(object["events"] as? [[String: Any]])
        XCTAssertEqual(events.compactMap { $0["kind"] as? String }, ["powerDisconnected"])
        XCTAssertNil(object["presets"])
        XCTAssertEqual(try Data(contentsOf: archive), before)
    }

    func testRetentionBoundsReadbackAndClearingHistoryPreservesPresets() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LocalChargingStore(directory: folder, retention: .init(maximumAge: 20, maximumEvents: 2))
        let initial = try status(at: 0)
        _ = try await store.savePreset(.dock, limit: 80, status: initial, at: baseline)
        try await store.record(initial, at: baseline)
        for second in 1...4 {
            let power = second.isMultiple(of: 2) ? "external" : "battery"
            try await store.record(status(at: second, power: power), at: baseline.addingTimeInterval(Double(second)))
        }
        let readback = try await store.timelineJSON(at: baseline.addingTimeInterval(5))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: readback) as? [String: Any])
        let events = try XCTUnwrap(object["events"] as? [[String: Any]])
        XCTAssertEqual(Set(object.keys), ["schemaVersion", "events"])
        XCTAssertEqual(events.compactMap { $0["kind"] as? String }, ["powerDisconnected", "powerConnected"])
        let later = try await store.timeline(at: baseline.addingTimeInterval(30))
        XCTAssertTrue(later.isEmpty)

        try await store.clearTimeline(at: baseline.addingTimeInterval(30))
        try await store.record(status(at: 29, power: "battery"), at: baseline.addingTimeInterval(30))
        let afterClear = try await store.timeline(at: baseline.addingTimeInterval(30))
        let preset = try await store.presetLimit(.dock)
        XCTAssertEqual(afterClear, [])
        XCTAssertEqual(preset, 80)
    }

    func testResettingCheckpointKeepsHistoryWithoutInferringTransitionsAcrossAGap() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LocalChargingStore(directory: folder)
        try await store.record(status(at: 0), at: baseline)
        try await store.record(status(at: 1, power: "battery"), at: baseline.addingTimeInterval(1))
        try await store.resetObservationCheckpoint(at: baseline.addingTimeInterval(2))
        try await store.record(status(at: 2), at: baseline.addingTimeInterval(3))
        try await store.record(status(at: 3), at: baseline.addingTimeInterval(3))
        try await store.record(status(at: 4, power: "battery"), at: baseline.addingTimeInterval(4))
        let events = try await store.timeline(at: baseline.addingTimeInterval(4))
        XCTAssertEqual(events.map(\.kind), [.powerDisconnected, .powerDisconnected])
    }

    func testVerifiedPresetRequiresAppliedAndFreshMatchingReadbackAndDeduplicatesGenericObservation() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LocalChargingStore(directory: folder)
        let before = try status(at: 0)
        try await store.record(before, at: baseline)
        _ = try await store.savePreset(.travel, limit: 95, status: before, at: baseline)
        let prepared = try await store.preparePreset(.travel, status: before, at: baseline)
        let request = try XCTUnwrap(prepared)
        let result = try JSONDecoder().decode(AppCommandResult.self, from: Data(#"{"result":"applied","currentLimit":95}"#.utf8))
        let unchanged = try JSONDecoder().decode(AppCommandResult.self, from: Data(#"{"result":"unchanged","currentLimit":95}"#.utf8))
        let after = try status(at: 1, charging: true, limit: 95)
        let observedAt = baseline.addingTimeInterval(1)
        let mismatch = try await store.recordVerifiedPreset(request, result: result, status: before, at: observedAt)
        let unchangedRecorded = try await store.recordVerifiedPreset(request, result: unchanged, status: after, at: observedAt)
        let recorded = try await store.recordVerifiedPreset(request, result: result, status: after, at: observedAt)
        let duplicate = try await store.recordVerifiedPreset(request, result: result, status: after, at: observedAt)
        try await store.record(after, at: observedAt)
        let events = try await store.timeline(at: observedAt)
        XCTAssertFalse(mismatch)
        XCTAssertFalse(unchangedRecorded)
        XCTAssertTrue(recorded)
        XCTAssertFalse(duplicate)
        XCTAssertEqual(events.map(\.kind), [.chargingStarted, .presetApplied])
        XCTAssertEqual(events.first?.cause, .unknown)
        XCTAssertEqual(events.last?.preset, .travel)
        XCTAssertEqual(events.last?.cause, .manualPreset)
        XCTAssertEqual(events.last?.limit, 95)
    }

    func testHistoryInterleavesBatteryAndAutomationWithoutShowingProposals() async throws {
        let folder = temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LocalChargingStore(directory: folder)
        let empty = try await store.history(at: baseline)
        XCTAssertTrue(empty.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))

        try await store.record(status(at: 0), at: baseline)
        let first = baseline.addingTimeInterval(1)
        try await store.record(status(at: 1, charging: true), at: first)
        let decision = try await store.evaluateAutomation(
            configuration: .init(policy: ChargePolicy(upperLimit: 80)),
            capabilities: .init(temporaryTopUp: true, topUpBaselines: [80]),
            observation: .init(
                battery: BatterySnapshot(percent: 80, isCharging: true, externalPowerConnected: true, timestamp: first),
                topUp: .inactive(configuredLimit: 80), inhibit: .unknown
            ),
            request: .startTopUp, now: first
        )
        let command = try XCTUnwrap(decision.command)
        let second = baseline.addingTimeInterval(2)
        _ = try await store.resolveAutomation(commandID: command.id, outcome: .declined, now: second)
        let archive = folder.appendingPathComponent("local-charging.json")
        let before = try Data(contentsOf: archive)
        let history = try await store.history(at: second)
        XCTAssertEqual(history.map(\.occurredAt), [second, first])
        XCTAssertEqual(history.first?.content, .automation(.commandDeclined))
        guard case .timeline(let event) = history.last?.content else {
            return XCTFail("Expected battery observation")
        }
        XCTAssertEqual(event.kind, .chargingStarted)
        XCTAssertEqual(try Data(contentsOf: archive), before)
    }

    private func temporaryFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    private func status(at seconds: Int, power: String = "external", charging: Bool = false,
                        state: String = "holdingAtLimit", limit: Int? = 80, percent: Int = 80,
                        limits: [Int] = [80, 85, 90, 95]) throws -> AppStatus {
        let payload: [String: Any] = [
            "percent": percent, "limit": limit.map { $0 as Any } ?? NSNull(),
            "powerSource": power, "isCharging": charging, "state": state, "stateLine": "fixture",
            "native": ["state": "ready", "currentLimit": limit.map { $0 as Any } ?? NSNull(),
                       "settableLimits": limits, "hasRecoveryRecord": false, "canRestore": false]
        ]
        return try AppStatus(data: JSONSerialization.data(withJSONObject: payload),
                             sampledAt: baseline.addingTimeInterval(Double(seconds)))
    }
}
