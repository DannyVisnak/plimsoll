import ChargeCore
import Foundation
import PlimsollPresentation
import XCTest
@testable import PlimsollApp

final class AutomationControlsTests: XCTestCase {
    @MainActor
    func testMissingCapabilityEvidenceStillAllowsDisablingSavedRules() async throws {
        let id = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        defaults.set(true, forKey: "chargeSuite.hold")
        defaults.set(true, forKey: "chargeSuite.heat")
        let controls = AutomationControls(store: LocalChargingStore(), defaults: defaults)
        XCTAssertEqual(controls.topUpAvailability, .unknown)
        XCTAssertEqual(controls.holdAvailability, .unknown)
        XCTAssertEqual(controls.heatAvailability, .unknown)
        XCTAssertTrue(controls.canEditHold)
        XCTAssertTrue(controls.canEditHeat)

        controls.setHold(false)
        controls.setHeat(false)
        XCTAssertFalse(defaults.bool(forKey: "chargeSuite.hold"))
        XCTAssertFalse(defaults.bool(forKey: "chargeSuite.heat"))
        XCTAssertFalse(controls.canEditHold)
        XCTAssertFalse(controls.canEditHeat)
        controls.setHold(true)
        controls.setHeat(true)
        XCTAssertFalse(controls.holdEnabled)
        XCTAssertFalse(controls.heatEnabled)
    }

    @MainActor
    func testCapabilityReportDistinguishesUnavailableAndMissingTemperature() async throws {
        let id = UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { try? FileManager.default.removeItem(at: folder) }
        let adapter = CapabilityAdapter()
        let controls = AutomationControls(store: LocalChargingStore(directory: folder), defaults: defaults,
                                          adapter: adapter)
        let data = Data("""
        {"percent":80,"powerSource":"external","isCharging":false,"state":"holdingAtLimit","stateLine":"fixture",
         "native":{"state":"ready","settableLimits":[80,90],"currentLimit":80,"hasRecoveryRecord":false,"canRestore":false}}
        """.utf8)

        await controls.observe(try AppStatus(data: data, sampledAt: Date()), writesApproved: true, keepHistory: false)
        XCTAssertEqual(controls.topUpAvailability, .unavailable)
        XCTAssertEqual(controls.holdAvailability, .available)
        XCTAssertEqual(controls.heatAvailability, .unknown)
        XCTAssertTrue(controls.canEditHold)
        XCTAssertFalse(controls.canEditHeat)

        adapter.temperature = 35
        await controls.observe(try AppStatus(data: data, sampledAt: Date()), writesApproved: true, keepHistory: false)
        XCTAssertEqual(controls.heatAvailability, .available)
        XCTAssertTrue(controls.canEditHeat)

        adapter.failsInspection = true
        await controls.observe(try AppStatus(data: data, sampledAt: Date()), writesApproved: true, keepHistory: false)
        XCTAssertEqual(controls.holdAvailability, .unknown)
        XCTAssertTrue(controls.checkRequired)
        adapter.failsInspection = false
        await controls.observe(try AppStatus(data: data, sampledAt: Date()), writesApproved: true, keepHistory: false)
        XCTAssertFalse(controls.checkRequired)
        XCTAssertTrue(controls.canEditHold)

        await controls.observe(try AppStatus(data: data, sampledAt: Date().addingTimeInterval(-60)),
                               writesApproved: true, keepHistory: false)
        XCTAssertEqual(controls.holdAvailability, .unknown)
        XCTAssertFalse(controls.canEditHold)
    }

    @MainActor
    private final class CapabilityAdapter: VerifiedAutomationAdapter {
        var temperature: Double?
        var failsInspection = false

        func inspect(_ status: AppStatus) async throws -> (ChargeAutomation.Capabilities, ChargeAutomation.Observation) {
            if failsInspection { throw CocoaError(.fileReadUnknown) }
            return (.init(chargeInhibit: true), .init(battery: BatterySnapshot(
                percent: 80, isCharging: false, externalPowerConnected: true,
                temperatureCelsius: temperature, timestamp: status.sampledAt
            ), inhibit: .released))
        }

        func execute(_ command: ChargeAutomation.Command) async -> ChargeAutomation.Outcome {
            XCTFail("Capability checks must never issue a charging command")
            return .declined
        }
    }
}
