import Foundation
import XCTest
@testable import ChargeCore

final class ChargeCoreTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testUpperLimitHoldsAtAndAboveTheLimit() {
        let policy = ChargePolicy(upperLimit: 80)

        XCTAssertEqual(decision(79, policy), .allowCharging)
        XCTAssertEqual(decision(80, policy), .holdAtLimit)
        XCTAssertEqual(decision(81, policy), .holdAtLimit)
        XCTAssertEqual(decision(79, policy, previous: .holdAtLimit), .allowCharging)
    }

    func testHoldBandOnlyAppliesAfterHoldingAndReleasesAtLowerLimit() {
        let policy = ChargePolicy(upperLimit: 80, lowerLimit: 75)
        let percentages = [77, 80, 79, 76, 75, 76, 80]
        var previous: ChargeDecision?
        let decisions = percentages.map { percent -> ChargeDecision in
            let current = decision(percent, policy, previous: previous)
            previous = current
            return current
        }

        XCTAssertEqual(decisions, [
            .allowCharging, .holdAtLimit, .holdAtLimit, .holdAtLimit,
            .allowCharging, .allowCharging, .holdAtLimit
        ])
        XCTAssertEqual(decision(74, policy, previous: .holdAtLimit), .allowCharging)
        XCTAssertEqual(decision(77, policy, previous: .unknown(reason: "stale telemetry")), .allowCharging)
    }

    func testHeatPausesAtThresholdAndReleasesTwoDegreesBelow() {
        let policy = ChargePolicy(upperLimit: 80, heatPauseCelsius: 40)

        XCTAssertEqual(decision(60, policy, temperature: 39.9), .allowCharging)
        XCTAssertEqual(decision(60, policy, temperature: 40), .holdAtLimit)
        XCTAssertEqual(decision(60, policy, temperature: 41), .holdAtLimit)
        XCTAssertEqual(decision(60, policy, temperature: 38.1, previous: .holdAtLimit), .holdAtLimit)
        XCTAssertEqual(decision(60, policy, temperature: 38, previous: .holdAtLimit), .allowCharging)
        XCTAssertEqual(decision(60, policy, temperature: 37.9, previous: .holdAtLimit), .allowCharging)
        XCTAssertEqual(decision(60, policy, previous: .holdAtLimit), .allowCharging)
        XCTAssertEqual(decision(80, policy, temperature: 37, previous: .holdAtLimit), .holdAtLimit)
    }

    func testAnEarlierLimitHoldAlsoKeepsChargingPausedInTheHeatReleaseBand() {
        let policy = ChargePolicy(upperLimit: 80, lowerLimit: 75, heatPauseCelsius: 40)
        let earlier = decision(80, policy, temperature: 37)
        XCTAssertEqual(earlier, .holdAtLimit)
        XCTAssertEqual(decision(78, policy, temperature: 37, previous: earlier), .holdAtLimit)
        XCTAssertEqual(decision(75, policy, temperature: 39, previous: earlier), .holdAtLimit)
        XCTAssertEqual(decision(75, policy, temperature: 38, previous: earlier), .allowCharging)
    }

    func testFullOnceOverridesTheLimitButPausesForHeat() {
        let policy = ChargePolicy(
            upperLimit: 80, lowerLimit: 75, heatPauseCelsius: 40, fullOnceRequested: true
        )
        XCTAssertEqual(decision(0, policy), .allowCharging)
        XCTAssertEqual(decision(80, policy, temperature: 37, previous: .holdAtLimit), .allowCharging)
        let heatHold = decision(99, policy, temperature: 40)
        XCTAssertEqual(heatHold, .holdAtLimit)
        XCTAssertEqual(decision(99, policy, temperature: 38.1, previous: heatHold), .holdAtLimit)
        XCTAssertEqual(decision(99, policy, temperature: 38, previous: heatHold), .allowCharging)
        XCTAssertEqual(decision(100, policy), .holdAtLimit)
    }

    func testTelemetryOlderThan120SecondsReturnsUnknownEvenDuringFullOnce() {
        XCTAssertEqual(decision(60, ChargePolicy(upperLimit: 80), age: 120), .allowCharging)
        XCTAssertEqual(
            decision(60, ChargePolicy(upperLimit: 80), age: 120.5, previous: .holdAtLimit),
            .unknown(reason: "stale telemetry")
        )
        XCTAssertEqual(
            decision(99, ChargePolicy(upperLimit: 80, fullOnceRequested: true), age: 121),
            .unknown(reason: "stale telemetry")
        )
        XCTAssertEqual(
            PolicyEngine.decide(
                snapshot: BatterySnapshot(
                    percent: 80, isCharging: true, externalPowerConnected: true,
                    timestamp: Date(timeIntervalSince1970: 0)
                ),
                policy: ChargePolicy(upperLimit: 80),
                previous: nil
            ),
            .unknown(reason: "stale telemetry")
        )
    }

    func testPolicyValidationIncludesUpperAndHeatBoundaries() throws {
        try ChargePolicy(upperLimit: 50, lowerLimit: 49, heatPauseCelsius: 30).validate()
        try ChargePolicy(upperLimit: 100, lowerLimit: 99, heatPauseCelsius: 50).validate()
        try ChargePolicy(upperLimit: 80).validate()
        try ChargePolicy(upperLimit: 80, lowerLimit: 0).validate()

        for upper in [49, 101] {
            assertValidationError(ChargePolicy(upperLimit: upper), .upperLimitOutOfRange)
        }
        for lower in [80, 81] {
            assertValidationError(ChargePolicy(upperLimit: 80, lowerLimit: lower), .lowerLimitNotBelowUpper)
        }
        let invalidTemperatures: [Double] = [29.9, 50.1, Double.nan, Double.infinity]
        for heat in invalidTemperatures {
            assertValidationError(ChargePolicy(upperLimit: 80, heatPauseCelsius: heat), .heatPauseOutOfRange)
        }
    }

    func testPolicyInitializerClampsLowerLimitAndValidationStillRequiresItToBeBelowUpper() throws {
        let negative = ChargePolicy(upperLimit: 80, lowerLimit: -1)
        XCTAssertEqual(negative.lowerLimit, 0)
        try negative.validate()
        let tooHigh = ChargePolicy(upperLimit: 80, lowerLimit: 81)
        XCTAssertEqual(tooHigh.lowerLimit, 80)
        assertValidationError(tooHigh, .lowerLimitNotBelowUpper)

        let encoded = Data(#"{"upperLimit":80,"lowerLimit":-1,"fullOnceRequested":false}"#.utf8)
        let decoded = try JSONDecoder().decode(ChargePolicy.self, from: encoded)
        assertValidationError(decoded, .lowerLimitOutOfRange)
    }

    func testSnapshotAndPolicyRoundTripThroughCodable() throws {
        let snapshot = BatterySnapshot(
            percent: 72, isCharging: true, externalPowerConnected: true,
            temperatureCelsius: 32.5, cycleCount: 123, designCapacity: 5_000,
            maxCapacity: 4_800, adapterWatts: 60, timestamp: now
        )
        let policy = ChargePolicy(
            upperLimit: 80, lowerLimit: 75, heatPauseCelsius: 40, fullOnceRequested: true
        )
        XCTAssertEqual(try JSONDecoder().decode(BatterySnapshot.self, from: JSONEncoder().encode(snapshot)), snapshot)
        XCTAssertEqual(try JSONDecoder().decode(ChargePolicy.self, from: JSONEncoder().encode(policy)), policy)

        let minimal = BatterySnapshot(percent: 0, isCharging: false, externalPowerConnected: false, timestamp: now)
        XCTAssertEqual(try JSONDecoder().decode(BatterySnapshot.self, from: JSONEncoder().encode(minimal)), minimal)
        let basicPolicy = ChargePolicy(upperLimit: 50)
        XCTAssertEqual(try JSONDecoder().decode(ChargePolicy.self, from: JSONEncoder().encode(basicPolicy)), basicPolicy)
    }

    func testSnapshotPercentageStaysInRangeAndRejectsAnInvalidJSONValue() throws {
        let below = BatterySnapshot(percent: -1, isCharging: false, externalPowerConnected: false, timestamp: now)
        let above = BatterySnapshot(percent: 101, isCharging: false, externalPowerConnected: false, timestamp: now)
        XCTAssertEqual(below.percent, 0)
        XCTAssertEqual(above.percent, 100)

        let data = Data(#"{"percent":101,"isCharging":false,"externalPowerConnected":false,"timestamp":0}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(BatterySnapshot.self, from: data))
    }

    private func decision(
        _ percent: Int,
        _ policy: ChargePolicy,
        temperature: Double? = nil,
        age: TimeInterval = 0,
        previous: ChargeDecision? = nil
    ) -> ChargeDecision {
        let snapshot = BatterySnapshot(
            percent: percent, isCharging: false, externalPowerConnected: false,
            temperatureCelsius: temperature, timestamp: now.addingTimeInterval(-age)
        )
        return PolicyEngine.decide(snapshot: snapshot, policy: policy, previous: previous, now: now)
    }

    private func assertValidationError(
        _ policy: ChargePolicy,
        _ expected: ChargePolicy.ValidationError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try policy.validate(), file: file, line: line) { error in
            XCTAssertEqual(error as? ChargePolicy.ValidationError, expected, file: file, line: line)
        }
    }
}
