import AppKit
import Foundation
import XCTest
@testable import PlimsollApp
@testable import PlimsollPresentation

final class PresentationTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000)
    private let revision = UUID(uuidString: "BD16B75F-8638-4AF5-B66C-B4720379BB56")!

    func testReadyStatusOffersAllFourValuesExposedByTheBackend() throws {
        let status = try status(native: "ready", values: "[95,80,85,90,85,82,105]", current: 85)
        XCTAssertEqual(status.settableLimits(at: now), [80, 85, 90, 95])
    }

    func testReadyStatusCanOfferOneHundredWhenTheBackendExposesIt() throws {
        let status = try status(native: "ready", values: "[80,85,90,95,100]", current: 100)
        XCTAssertEqual(status.settableLimits(at: now), [80, 85, 90, 95, 100])
    }

    func testReadyStatusDoesNotInventValuesMissingFromTheBackend() throws {
        let status = try status(native: "ready", values: "[80,90]")
        XCTAssertEqual(status.settableLimits(at: now), [80, 90])
    }

    func testReadyStatusCannotWriteWhenTheCurrentValueIsNotAdvertised() throws {
        let status = try status(native: "ready", values: "[80,85,90,95]", current: 100)
        XCTAssertEqual(status.settableLimits(at: now), [])
    }

    func testNewValuesStillRequireAReadyStatusWithACAndFreshData() throws {
        let ready = try status(native: "ready", values: "[80,85,90,95]", current: 95)
        let unplugged = try status(native: "ready", values: "[80,85,90,95]", power: "battery", current: 95)
        let recovering = try status(native: "recoveryRequired", values: "[80,85,90,95]", current: 95)
        XCTAssertEqual(ready.settableLimits(at: now.addingTimeInterval(31)), [])
        XCTAssertEqual(unplugged.settableLimits(at: now), [])
        XCTAssertEqual(recovering.settableLimits(at: now), [])
    }

    func testLimitAvailabilityDistinguishesUnsupportedFromUnconfirmed() throws {
        let ready = try status(native: "ready", values: "[80,85,90,95]")
        let unsupported = try status(native: "unsupported")
        let busy = try status(native: "busy")
        let unplugged = try status(native: "unplugged", power: "battery")
        let legacy = try status(native: nil)

        XCTAssertEqual(ready.chargeLimitAvailability(85, at: now), .available)
        XCTAssertEqual(ready.chargeLimitAvailability(100, at: now), .unknown)
        XCTAssertEqual(unsupported.chargeLimitAvailability(80, at: now), .unavailable)
        XCTAssertEqual(unsupported.chargeLimitAvailability(80, at: now.addingTimeInterval(31)), .unknown)
        XCTAssertEqual(busy.chargeLimitAvailability(80, at: now), .unknown)
        XCTAssertEqual(unplugged.chargeLimitAvailability(80, at: now), .unknown)
        XCTAssertEqual(legacy.chargeLimitAvailability(80, at: now), .unknown)
    }

    @MainActor
    func testNativePickerShowsReasonsWithoutSelectingAnUnconfirmedFullLimit() async {
        let control = NSSegmentedControl(labels: ["80%", "85%", "100%"], trackingMode: .selectOne,
                                         target: nil, action: nil)
        let view = LimitSegments(values: [80, 85, 100], current: 100, enabled: [80],
                                 availability: [80: .available, 85: .unavailable, 100: .unknown]) { _ in
            XCTFail("Updating segment state must not invoke a write")
        }
        view.configureSegments(in: control)
        XCTAssertTrue(control.isEnabled(forSegment: 0))
        XCTAssertNil(control.toolTip(forSegment: 0))
        XCTAssertFalse(control.isEnabled(forSegment: 1))
        XCTAssertEqual(control.toolTip(forSegment: 1), "This limit isn't available on this Mac.")
        XCTAssertFalse(control.isEnabled(forSegment: 2))
        XCTAssertEqual(control.toolTip(forSegment: 2), "Plimsoll couldn't confirm this limit on this Mac.")
        XCTAssertEqual(control.selectedSegment, -1)

        let verified = LimitSegments(values: [80, 85, 100], current: 100, enabled: [80, 85, 100],
                                     availability: [80: .available, 85: .available, 100: .available]) { _ in
            XCTFail("Updating segment state must not invoke a write")
        }
        verified.configureSegments(in: control)
        XCTAssertTrue(control.isEnabled(forSegment: 2))
        XCTAssertNil(control.toolTip(forSegment: 2))
        XCTAssertEqual(control.selectedSegment, 2)
    }

    func testRestoreCanConfirmTheNewOriginalValuesOnlyWhenTheBackendAuthorizesIt() throws {
        let ready = try status(native: "ready", original: "85", current: 95)
        let recovering = try status(native: "recoveryRequired", original: "95", current: 85)
        let conflict = try status(native: "conflict", original: "95", current: 90)
        XCTAssertEqual(ready.restoreConfirmation(at: now)?.originalLimit, 85)
        XCTAssertEqual(recovering.restoreConfirmation(at: now)?.originalLimit, 95)
        XCTAssertNil(conflict.restoreConfirmation(at: now))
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

    func testUnpluggedStatusDoesNotDescribeOneHundredAsAChargeLimit() throws {
        let atFull = try status(native: "unplugged", power: "battery", current: 100)
        let capped = try status(native: "unplugged", power: "battery", current: 95)
        XCTAssertNil(atFull.chargeLimitBelowFull)
        XCTAssertEqual(capped.chargeLimitBelowFull, 95)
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

    func testMissingOrInvalidRevisionPreventsOwnershipBasedRestoreAndRemoval() throws {
        for value in ["null", "\"invalid\""] {
            let status = try status(native: "ready", revisionField: value)
            XCTAssertFalse(status.canRestore(at: now))
            XCTAssertNil(status.removalConfirmation(at: now))
        }
        let older = try status(native: "ready", revisionField: "")
        XCTAssertFalse(older.canRestore(at: now))
    }

    func testSameOriginalValueDoesNotAuthorizeAReplacementRevision() throws {
        let before = try status(native: "ready")
        let changed = try status(native: "ready", revisionField: "\"830580AD-A89A-4594-A1CD-08DF213DC64C\"")
        let confirmation = try XCTUnwrap(before.restoreConfirmation(at: now))
        XCTAssertEqual(confirmation.revision, revision)
        XCTAssertEqual(confirmation.originalLimit, 80)
        XCTAssertNotEqual(changed.restoreConfirmation(at: now), confirmation)
        XCTAssertNotEqual(changed.removalConfirmation(at: now), before.removalConfirmation(at: now))
    }

    func testRemovalWithoutARecordOnlyAllowsLocalCleanup() throws {
        let empty = try status(native: "unsupported", original: "null", hasRecord: false, revisionField: "null")
        let busy = try status(native: "busy", original: "null", hasRecord: false, revisionField: "null")
        let inconsistent = try status(native: "ready", hasRecord: false)
        XCTAssertEqual(empty.removalConfirmation(at: now), .settingsOnly)
        XCTAssertNil(empty.removalConfirmation(at: now.addingTimeInterval(31)))
        XCTAssertNil(busy.removalConfirmation(at: now))
        XCTAssertNil(inconsistent.removalConfirmation(at: now))
    }

    func testOwnedRemovalRequiresCorroboratedRestoreAndNoRemainingRecord() throws {
        let empty = try status(native: "ready", original: "null", hasRecord: false, revisionField: "null", current: 80)
        let owned = try status(native: "ready")
        let restored = try result("restored", limit: 80)
        XCTAssertTrue(restored.confirmsRestore(original: 80, status: empty))
        XCTAssertFalse(restored.confirmsRestore(original: 80, status: owned))
        XCTAssertFalse(restored.confirmsRestore(original: 80, status: nil))
        XCTAssertFalse(try result("revisionMismatch", limit: 80).confirmsRestore(original: 80, status: empty))
        XCTAssertFalse(try result("noRecord", limit: 80).confirmsRestore(original: 80, status: empty))
    }

    func testStatusDoesNotInventDisplayAndHardwarePercentages() throws {
        let status = try status(native: nil)
        XCTAssertEqual(status.batteryPercent, 78)
        XCTAssertNil(status.displayedPercent)
        XCTAssertNil(status.hardwarePercent)
    }

    private func status(native: String?, values: String = "[80,90]", power: String = "external", original: String = "80", hasRecord: Bool = true, revisionField: String? = nil, current: Int = 90) throws -> AppStatus {
        let revisionValue = revisionField ?? "\"\(revision.uuidString)\""
        let revisionJSON = revisionValue.isEmpty ? "" : ",\"revision\":\(revisionValue)"
        let additional = native.map { state in
            ",\"native\":{\"state\":\"\(state)\",\"settableLimits\":\(values),\"originalLimit\":\(original),\"ownedLimit\":\(hasRecord ? "90" : "null"),\"currentLimit\":\(current),\"hasRecoveryRecord\":\(hasRecord),\"canRestore\":true\(revisionJSON)}"
        } ?? ""
        let json = "{\"percent\":78,\"limit\":90,\"powerSource\":\"\(power)\",\"isCharging\":true,\"state\":\"chargingTowardLimit\",\"stateLine\":\"Charging to 90%\"\(additional)}"
        return try AppStatus(data: Data(json.utf8), sampledAt: now)
    }

    private func result(_ name: String, limit: Int) throws -> AppCommandResult {
        let json = "{\"result\":\"\(name)\",\"currentLimit\":\(limit)}"
        return try JSONDecoder().decode(AppCommandResult.self, from: Data(json.utf8))
    }
}
