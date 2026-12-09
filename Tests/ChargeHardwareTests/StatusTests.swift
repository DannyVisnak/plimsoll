import ChargeCore
import Foundation
import XCTest
@testable import ChargeHardware

final class StatusTests: XCTestCase {
    func testStatusUsesApprovedHoldingCopyAndMacOSLimitNote() {
        let status = ChargeStatus(
            battery: BatterySnapshot(
                percent: 81, isCharging: false, externalPowerConnected: true, adapterWatts: 67,
                timestamp: Date(timeIntervalSince1970: 0)
            ),
            reading: BatteryLimitReading.parse("Battery level limits: ({ chargeSocLimitSoc = 80; })")
        )
        XCTAssertEqual(status.stateLine, "Holding at 80%")
        XCTAssertEqual(status.text, """
        Holding at 80%

          Battery       81%
          Limit         80%, confirmed by macOS
          Power         Plugged in, 67 W adapter, not charging
          Note          The charge limit shown is the one macOS reports.

        """)
    }

    func testStatusDistinguishesUnavailableAndNoLimitWithNoBattery() throws {
        let redactor = Redactor(homeDirectories: [], userNames: [], hostNames: [], deviceIdentifiers: [])
        let noLimit = ChargeStatus(battery: nil, reading: .noLimit)
        XCTAssertEqual(noLimit.stateLine, "No charge limit")
        let unknown = ChargeStatus(battery: nil, reading: .unreadable)
        XCTAssertEqual(unknown.sample.state, .unknown(reason: .limitUnavailable))
        XCTAssertEqual(unknown.stateLine, "Charge limit unavailable")
        let data = try unknown.json(redactor: redactor)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertTrue(object["limit"] is NSNull)
        XCTAssertTrue(object["percent"] is NSNull)
        XCTAssertEqual(object["powerSource"] as? String, "unknown")
        XCTAssertEqual(object["state"] as? String, "unknown")
        XCTAssertEqual(object["stateLine"] as? String, unknown.stateLine)
        XCTAssertEqual(object["unknownReason"] as? String, "limitUnavailable")
    }

    func testStatusJSONRunsTheFinalRedactionPass() throws {
        let redactor = Redactor(homeDirectories: [], userNames: ["battery"], hostNames: [], deviceIdentifiers: [])
        let status = ChargeStatus(battery: nil, reading: .noLimit)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: status.json(redactor: redactor)) as? [String: Any])
        XCTAssertTrue(object["limit"] is NSNull)
        XCTAssertEqual(object["state"] as? String, "noLimitSet")
        let batteryStatus = ChargeStatus(
            battery: BatterySnapshot(
                percent: 68, isCharging: false, externalPowerConnected: false, timestamp: Date(timeIntervalSince1970: 0)
            ),
            reading: BatteryLimitReading.parse("Battery level limits: ({ chargeSocLimitSoc = 80; })")
        )
        let batteryData = try batteryStatus.json(redactor: redactor)
        let batteryObject = try XCTUnwrap(try JSONSerialization.jsonObject(with: batteryData) as? [String: Any])
        XCTAssertEqual(batteryObject["powerSource"] as? String, "battery")
        XCTAssertEqual(batteryObject["stateLine"] as? String, "On ***")
    }
}
