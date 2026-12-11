import ChargeCore
import Foundation
import XCTest
@testable import PlimsollPresentation

final class LocalAutomationJournalTests: XCTestCase {
    private typealias Automation = ChargeAutomation
    private let baseline = Date(timeIntervalSince1970: 1_800_000_000)
    private let topUp = ChargeAutomation.Capabilities(temporaryTopUp: true, topUpBaselines: [80])
    private let configuration = ChargeAutomation.Configuration(policy: ChargePolicy(upperLimit: 80))

    func testProposalIsPersistedBeforeReturnAndCannotReplayFromAnotherStore() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = makeStore(at: folder)
        let proposed = try await store.evaluateAutomation(configuration: configuration, capabilities: topUp,
                                                           observation: observation(at: baseline), request: .startTopUp,
                                                           now: baseline)
        let command = try XCTUnwrap(proposed.command)
        let reopened = makeStore(at: folder)
        let stored = try await reopened.automationState()
        XCTAssertEqual(stored?.pending, command)
        let next = baseline.addingTimeInterval(1)
        let repeated = try await reopened.evaluateAutomation(configuration: configuration, capabilities: topUp,
                                                             observation: observation(at: next), request: .startTopUp,
                                                             now: next)
        XCTAssertNil(repeated.command)
        XCTAssertEqual(repeated.state.pending?.id, command.id)
        XCTAssertEqual(repeated.events, [.refused(.commandInFlight)])
    }

    func testAutomationHistoryExportOmitsCommandOwnership() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = makeStore(at: folder)
        let proposed = try await store.evaluateAutomation(configuration: configuration, capabilities: topUp,
                                                           observation: observation(at: baseline), request: .startTopUp,
                                                           now: baseline)
        let command = try XCTUnwrap(proposed.command)
        let archived = folder.appendingPathComponent("local-charging.json")
        let before = try Data(contentsOf: archived)
        let data = try LocalChargingStore.exportHistoryJSON(from: folder, at: baseline)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let automation = try XCTUnwrap(object["automation"] as? [[String: Any]])
        XCTAssertEqual(automation.compactMap { $0["kind"] as? String }, ["commandProposed"])
        XCTAssertNil(object["state"])
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(command.id.namespace.uuidString))
        XCTAssertEqual(try Data(contentsOf: archived), before)
    }

    func testUncertainOutcomeSurvivesHistoryDeletionAndBlocksFullClear() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = makeStore(at: folder)
        let proposed = try await store.evaluateAutomation(configuration: configuration, capabilities: topUp,
                                                           observation: observation(at: baseline), request: .startTopUp,
                                                           now: baseline)
        let command = try XCTUnwrap(proposed.command)
        let next = baseline.addingTimeInterval(1)
        _ = try await store.resolveAutomation(commandID: command.id, outcome: .unknown, now: next)
        try await store.clearTimeline(at: next)
        let reopened = makeStore(at: folder)
        let history = try await reopened.automationEvents(at: next)
        let state = try await reopened.automationState()
        XCTAssertEqual(history, [])
        XCTAssertEqual(state?.pending?.id, command.id)
        XCTAssertEqual(state?.outcomeUncertain, true)
        do {
            try await reopened.clear()
            XCTFail("Expected pending recovery to prevent full clear")
        } catch LocalChargingStore.Failure.automationRecoveryRequired {}
        let repeated = try await reopened.evaluateAutomation(configuration: configuration, capabilities: topUp,
                                                             observation: observation(at: next), request: .startTopUp,
                                                             now: next)
        XCTAssertEqual(repeated.events, [.refused(.uncertainOutcome)])
        XCTAssertNil(repeated.command)
    }

    func testOwnedInhibitLeaseBlocksFullClearEvenWithNoPendingCommand() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = makeStore(at: folder)
        let policy = Automation.Configuration(policy: ChargePolicy(upperLimit: 80, lowerLimit: 75))
        let caps = Automation.Capabilities(chargeInhibit: true)
        let held = try await store.evaluateAutomation(configuration: policy, capabilities: caps,
                                                      observation: observation(at: baseline, inhibit: .released), now: baseline)
        let command = try XCTUnwrap(held.command)
        let active = try await store.resolveAutomation(
            commandID: command.id, outcome: .observed(observation(at: baseline, inhibit: .held(owner: command.id))), now: baseline
        )
        XCTAssertNil(active.state.pending)
        do {
            try await store.clear()
            XCTFail("Expected lease ownership to prevent full clear")
        } catch LocalChargingStore.Failure.automationRecoveryRequired {}

        let next = baseline.addingTimeInterval(1)
        let finishing = try await store.evaluateAutomation(configuration: policy, capabilities: caps,
                                                           observation: observation(at: next, percent: 75, inhibit: .held(owner: command.id)), now: next)
        let release = try XCTUnwrap(finishing.command)
        _ = try await store.resolveAutomation(commandID: release.id,
                                             outcome: .observed(observation(at: next, percent: 75, inhibit: .released)), now: next)
        try await store.clear()
        let after = try await store.automationState()
        XCTAssertNil(after)
    }

    func testDuplicateUncertainRepliesAndRefusalsAreDeduplicatedAndHistoryIsBounded() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = makeStore(at: folder, retention: .init(maximumAge: 20, maximumEvents: 2))
        let proposed = try await store.evaluateAutomation(configuration: configuration, capabilities: topUp,
                                                           observation: observation(at: baseline), request: .startTopUp,
                                                           now: baseline)
        let command = try XCTUnwrap(proposed.command)
        for second in 1...4 {
            let now = baseline.addingTimeInterval(Double(second))
            _ = try await store.resolveAutomation(commandID: command.id, outcome: .unknown, now: now)
            _ = try await store.evaluateAutomation(configuration: configuration, capabilities: topUp,
                                                  observation: observation(at: now), request: .startTopUp, now: now)
        }
        let history = try await store.automationEvents(at: baseline.addingTimeInterval(4))
        XCTAssertEqual(history.map(\.event), [.commandUncertain(command.id), .refused(.uncertainOutcome)])
        XCTAssertEqual(history.map(\.occurredAt), [baseline.addingTimeInterval(1), baseline.addingTimeInterval(1)])
        let expiredHistory = try await store.automationEvents(at: baseline.addingTimeInterval(25))
        let pending = try await store.automationState()
        XCTAssertTrue(expiredHistory.isEmpty)
        XCTAssertEqual(pending?.pending?.id, command.id)
    }

    func testLoggingOptOutStillPersistsPendingState() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let store = makeStore(at: folder)
        let planned = try await store.evaluateAutomation(configuration: configuration, capabilities: topUp,
                                                          observation: observation(at: baseline), request: .startTopUp,
                                                          now: baseline, recordEvents: false)
        let command = try XCTUnwrap(planned.command)
        let history = try await store.automationEvents(at: baseline)
        let state = try await store.automationState()
        XCTAssertTrue(history.isEmpty)
        XCTAssertEqual(state?.pending?.id, command.id)
    }

    private func temporaryFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root.appendingPathComponent("archive", isDirectory: true)
    }

    private func makeStore(at folder: URL, retention: LocalChargingStore.Retention = .init()) -> LocalChargingStore {
        let lock = folder.deletingLastPathComponent().appendingPathComponent("machine.lock")
        return LocalChargingStore(directory: folder, retention: retention, machineLockURL: lock)
    }

    private func observation(at now: Date, percent: Int = 80, inhibit: Automation.InhibitReadback = .unknown) -> Automation.Observation {
        Automation.Observation(
            battery: BatterySnapshot(percent: percent, isCharging: false, externalPowerConnected: true, timestamp: now),
            topUp: .inactive(configuredLimit: 80), inhibit: inhibit
        )
    }
}
