import ChargeCore
import Dispatch
import Foundation
import PlimsollPresentation
import XCTest
@testable import plimsoll

final class NativeAutomationInterlockTests: XCTestCase {
    private typealias Automation = ChargeAutomation
    private let baseline = Date(timeIntervalSince1970: 1_800_000_000)
    private let capabilities = ChargeAutomation.Capabilities(temporaryTopUp: true, topUpBaselines: [80])
    private let configuration = ChargeAutomation.Configuration(policy: ChargePolicy(upperLimit: 80))

    func testNativeInterlockBlocksUntilAnotherActorResolvesAutomation() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("archive", isDirectory: true)
        let shared = root.appendingPathComponent("machine.lock")
        let planner = LocalChargingStore(directory: directory, machineLockURL: shared)
        let resolver = LocalChargingStore(directory: directory, machineLockURL: shared)

        try nativeInterlock(shared, directory: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        let proposal = try await planner.evaluateAutomation(configuration: configuration, capabilities: capabilities,
                                                            observation: observation(.inactive(configuredLimit: 80)),
                                                            request: .startTopUp, now: baseline)
        let start = try XCTUnwrap(proposal.command)
        assertRecoveryRequired(shared, directory: directory)

        _ = try await resolver.resolveAutomation(commandID: start.id, outcome: .unknown, now: baseline)
        assertRecoveryRequired(shared, directory: directory)
        let active = observation(.active(configuredLimit: 80, owner: start.id))
        _ = try await resolver.resolveAutomation(commandID: start.id, outcome: .observed(active), now: baseline)
        assertRecoveryRequired(shared, directory: directory)
        let cancellation = try await planner.evaluateAutomation(configuration: configuration, capabilities: capabilities,
                                                                observation: active, request: .cancelTopUp, now: baseline)
        let end = try XCTUnwrap(cancellation.command)
        assertRecoveryRequired(shared, directory: directory)

        _ = try await resolver.resolveAutomation(commandID: end.id,
                                                 outcome: .observed(observation(.inactive(configuredLimit: 80))), now: baseline)
        try nativeInterlock(shared, directory: directory)
    }

    func testAutomationActorCannotAnnounceWhileTheNativeActorOwnsTheLock() async throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("archive", isDirectory: true)
        let shared = root.appendingPathComponent("machine.lock")
        let store = LocalChargingStore(directory: directory, machineLockURL: shared)
        let acquired = expectation(description: "native lock acquired")
        let release = DispatchSemaphore(value: 0)
        let nativeActor = Task.detached {
            try NativeLimitMachineLock.withLock(at: shared) { _ in
                acquired.fulfill()
                return release.wait(timeout: .now() + 10) == .success
            }
        }
        defer { release.signal() }
        await fulfillment(of: [acquired], timeout: 5)

        do {
            _ = try await store.evaluateAutomation(configuration: configuration, capabilities: capabilities,
                                                   observation: observation(.inactive(configuredLimit: 80)),
                                                   request: .startTopUp, now: baseline)
            XCTFail("Expected automation to refuse the native actor's lock")
        } catch LocalChargingStore.Failure.busy {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        release.signal()
        let released = try await nativeActor.value
        XCTAssertTrue(released)
    }

    func testUnreadableArchiveRefusesNativeInterlockWithoutReplacingIt() throws {
        let directory = try workspace()
        defer { try? FileManager.default.removeItem(at: directory) }
        let shared = directory.appendingPathComponent("machine.lock")
        let archive = directory.appendingPathComponent("local-charging.json")
        let corrupt = Data("invalid journal".utf8)
        try corrupt.write(to: archive)

        assertRecoveryRequired(shared, directory: directory)
        XCTAssertEqual(try Data(contentsOf: archive), corrupt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("local-charging.lock").path))
    }

    private func assertRecoveryRequired(_ lock: URL, directory: URL, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try nativeInterlock(lock, directory: directory), file: file, line: line) { error in
            XCTAssertEqual(error as? NativeLimitResult, .recoveryRequired, file: file, line: line)
        }
    }

    private func nativeInterlock(_ lock: URL, directory: URL) throws {
        try NativeLimitMachineLock.withLock(at: lock) { machine in
            try machine.requireAutomationIdle(from: directory)
        }
    }

    private func workspace() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        return directory
    }

    private func observation(_ topUp: Automation.TopUpReadback) -> Automation.Observation {
        Automation.Observation(battery: BatterySnapshot(percent: 80, isCharging: false,
                                                        externalPowerConnected: true, timestamp: baseline), topUp: topUp)
    }
}
