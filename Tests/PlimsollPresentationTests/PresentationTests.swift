import Foundation
import XCTest
@testable import PlimsollPresentation

final class PresentationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000)

    func testReadyStatusOnlyOffersVerifiedConstrainedValues() throws {
        let status = try status(native: "ready", values: "[100,90,80,85,80]")
        XCTAssertEqual(status.settableLimits(at: now), [80, 90])
    }

    func testOlderStatusResponseKeepsTelemetryAndDisablesControls() throws {
        let status = try status(native: nil)
        XCTAssertEqual(status.batteryPercent, 78)
        XCTAssertEqual(status.settableLimits(at: now), [])
        XCTAssertFalse(status.canRestore(at: now))
    }

    func testFreshBatteryOnlyStatusNeverEnablesWrites() throws {
        let status = try status(native: "ready", power: "battery")
        XCTAssertEqual(status.settableLimits(at: now), [])
        XCTAssertFalse(status.canRestore(at: now))
    }

    func testExpiredStatusNeverEnablesWrites() throws {
        let status = try status(native: "ready")
        let later = now.addingTimeInterval(60)
        XCTAssertEqual(status.settableLimits(at: later), [])
        XCTAssertFalse(status.canRestore(at: later))
    }

    func testRecoveryRequiredOnlyLeavesBackendAuthorizedRestoreAvailable() throws {
        let status = try status(native: "recoveryRequired")
        XCTAssertEqual(status.settableLimits(at: now), [])
        XCTAssertTrue(status.canRestore(at: now))
    }

    func testMissingOriginalValueDoesNotOfferRestore() throws {
        let status = try status(native: "ready", original: "null")
        XCTAssertFalse(status.canRestore(at: now))
    }

    func testSetRequiresAnExplicitResultAndMatchingValue() throws {
        XCTAssertTrue(try result("applied", limit: 90).confirmsSet(90))
        XCTAssertTrue(try result("unchanged", limit: 90).confirmsSet(90))
        XCTAssertFalse(try result("applied", limit: 80).confirmsSet(90))
        XCTAssertFalse(try result("notConfirmed", limit: 90).confirmsSet(90))
    }

    func testRestoreRequiresAConfirmedExpectedLimit() throws {
        XCTAssertEqual(try result("restored", limit: 80).restoreOutcome(original: 80), .restored(80))
        XCTAssertEqual(try result("restored", limit: 90).restoreOutcome(original: 80), .unconfirmed)
        XCTAssertEqual(try result("unchanged", limit: 90).restoreOutcome(original: 80), .unconfirmed)
        XCTAssertEqual(try result("externalChange", limit: 90).restoreOutcome(original: 80), .unconfirmed)
    }

    func testRemovalOnlyContinuesAfterProvingThereIsNoRecoveryRecord() throws {
        let empty = try status(native: "unsupported", hasRecord: false)
        let owned = try status(native: "ready")
        let noRecord = try result("noRecord", limit: 0)
        XCTAssertTrue(noRecord.confirmsRemoval(original: nil, status: empty))
        XCTAssertFalse(noRecord.confirmsRemoval(original: nil, status: owned))
        XCTAssertFalse(noRecord.confirmsRemoval(original: nil, status: nil))
        XCTAssertFalse(try result("externalChange", limit: 90).confirmsRemoval(original: 80, status: empty))
    }

    func testStatusDoesNotInventDisplayAndHardwarePercentages() throws {
        let status = try status(native: nil)
        XCTAssertEqual(status.batteryPercent, 78)
        XCTAssertNil(status.displayedPercent)
        XCTAssertNil(status.hardwarePercent)
    }

    private func status(native: String?, values: String = "[80,90]", power: String = "external", original: String = "80", hasRecord: Bool = true) throws -> AppStatus {
        let additional = native.map { state in
            ",\"native\":{\"state\":\"\(state)\",\"settableLimits\":\(values),\"originalLimit\":\(original),\"ownedLimit\":90,\"currentLimit\":90,\"hasRecoveryRecord\":\(hasRecord),\"canRestore\":true}"
        } ?? ""
        let json = "{\"percent\":78,\"limit\":90,\"powerSource\":\"\(power)\",\"isCharging\":true,\"state\":\"chargingTowardLimit\",\"stateLine\":\"Charging to 90%\"\(additional)}"
        return try AppStatus(data: Data(json.utf8), sampledAt: now)
    }

    private func result(_ name: String, limit: Int) throws -> AppCommandResult {
        let json = "{\"result\":\"\(name)\",\"currentLimit\":\(limit)}"
        return try JSONDecoder().decode(AppCommandResult.self, from: Data(json.utf8))
    }
}
