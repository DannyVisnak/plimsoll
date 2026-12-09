import Foundation
import XCTest
@testable import ChargeCore

final class ChargeStatusTests: XCTestCase {
    func testParsesObservedNoLimitOutput() {
        let reading = BatteryLimitReading.parse("No battery level limits set\n")
        XCTAssertEqual(reading, .noLimit)
        XCTAssertNil(reading.effectiveLimit)
    }

    func testParsesObservedLimitOutput() {
        let output = """
        Battery level limits:
        (
                {
                Terminated = 0;
                chargeSocLimitDrain = 1;
                chargeSocLimitIsEOC = 1;
                chargeSocLimitNoChargeToFull = 0;
                chargeSocLimitOwner = 466;
                chargeSocLimitReason = manualChargeLimit;
                chargeSocLimitSoc = 80;
            },
                {
                Terminated = 0;
                chargeSocLimitDrain = 1;
                chargeSocLimitIsEOC = 1;
                chargeSocLimitNoChargeToFull = 0;
                chargeSocLimitOwner = 0;
                chargeSocLimitReason = manualChargeLimit;
                chargeSocLimitSoc = 80;
            }
        )
        """
        let reading = BatteryLimitReading.parse(output)
        guard case .entries(let entries) = reading else { return XCTFail("Expected battery limit entries") }
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries.map(\.owner), [466, 0])
        for entry in entries {
            XCTAssertEqual(entry.soc, 80)
            XCTAssertEqual(entry.reason, "manualChargeLimit")
            XCTAssertEqual(entry.terminated, false)
            XCTAssertEqual(entry.noChargeToFull, false)
            XCTAssertEqual(entry.drain, true)
        }
        XCTAssertEqual(reading.effectiveLimit, 80)
    }

    func testOptionalFieldsAndLowestActiveLimit() {
        let reading = BatteryLimitReading.parse("""
        Battery level limits:
        ({ chargeSocLimitSoc = 85; },
         { chargeSocLimitSoc = 75; Terminated = 1; },
         { chargeSocLimitSoc = 80; ignored = { nested = 1; }; },
         { chargeSocLimitReason = "other (reason)"; })
        """)
        guard case .entries(let entries) = reading else { return XCTFail("Expected battery limit entries") }
        XCTAssertEqual(entries.count, 4)
        XCTAssertEqual(entries[0].soc, 85)
        XCTAssertNil(entries[0].terminated)
        XCTAssertNil(entries[0].owner)
        XCTAssertNil(entries[0].drain)
        XCTAssertEqual(entries[3].reason, "other (reason)")
        XCTAssertNil(entries[3].soc)
        XCTAssertEqual(reading.effectiveLimit, 80)
        XCTAssertNil(BatteryLimitReading.parse("Battery level limits: ({ Terminated = 1; chargeSocLimitSoc = 80; })").effectiveLimit)
        XCTAssertEqual(BatteryLimitReading.parse("Battery level limits: ()"), .entries([]))
    }

    func testMalformedOutputProducesUnreadableReading() {
        let malformed: [String] = [
            "", "unexpected text", "No battery level limits set. Something else",
            "Battery level limits: { chargeSocLimitSoc = 80; }",
            "Battery level limits: ({ chargeSocLimitSoc = 80 })",
            "Battery level limits: ({ chargeSocLimitSoc = nope; })",
            "Battery level limits: ({ chargeSocLimitSoc = 101; })",
            "Battery level limits: ({ chargeSocLimitSoc = -1; })",
            "Battery level limits: ({ Terminated = 2; })",
            "Battery level limits: ({ chargeSocLimitOwner = nope; })",
            "Battery level limits: (unexpected)",
            "Battery level limits: () unexpected",
            "Battery level limits: () ()"
        ]
        for output in malformed {
            let reading = BatteryLimitReading.parse(output)
            XCTAssertEqual(reading, .unreadable, output)
            XCTAssertNil(reading.effectiveLimit, output)
        }
    }

    func testHoldAssessmentIncludesBothEdgesOfTheHoldBand() {
        let cases: [(Int, Bool, HoldAssessment)] = [
            (74, false, .belowHoldNotCharging), (75, false, .holdingAtLimit),
            (76, false, .holdingAtLimit), (80, false, .holdingAtLimit),
            (81, false, .holdingAtLimit), (82, false, .holdingAtLimit),
            (83, false, .aboveLimitNotCharging), (100, false, .aboveLimitNotCharging),
            (74, true, .chargingTowardLimit), (75, true, .chargingTowardLimit),
            (80, true, .chargingTowardLimit), (81, true, .chargingTowardLimit),
            (82, true, .chargingTowardLimit), (83, true, .chargingPastLimit)
        ]
        for (percent, charging, expected) in cases {
            XCTAssertEqual(
                HoldAssessment.assess(percent: percent, limit: 80, externalPower: true, isCharging: charging),
                expected, "Percent \(percent), charging \(charging)"
            )
        }
    }

    func testMissingInputNoLimitAndBatteryPowerStates() {
        XCTAssertEqual(HoldAssessment.assess(percent: nil, limit: nil, externalPower: nil, isCharging: nil), .noLimitSet)
        XCTAssertEqual(HoldAssessment.assess(percent: 100, limit: 100, externalPower: true, isCharging: false), .noLimitSet)
        XCTAssertEqual(HoldAssessment.assess(percent: 93, limit: 80, externalPower: false, isCharging: true), .onBattery)
        XCTAssertEqual(
            HoldAssessment.assess(percent: nil, limit: 80, externalPower: nil, isCharging: nil),
            .unknown(reason: .batteryUnavailable)
        )
        XCTAssertEqual(
            HoldAssessment.assess(percent: 80, limit: 80, externalPower: true, isCharging: nil),
            .unknown(reason: .batteryUnavailable)
        )
        XCTAssertEqual(
            HoldAssessment.assess(percent: 101, limit: 80, externalPower: true, isCharging: true),
            .unknown(reason: .invalidPercent)
        )
        XCTAssertEqual(
            HoldAssessment.assess(percent: -1, limit: 80, externalPower: false, isCharging: false),
            .unknown(reason: .invalidPercent)
        )
        XCTAssertEqual(
            HoldAssessment.assess(percent: 80, limit: Int.min, externalPower: true, isCharging: true),
            .unknown(reason: .invalidLimit)
        )
        XCTAssertEqual(
            HoldAssessment.assess(percent: 80, limit: Int.max, externalPower: true, isCharging: true),
            .unknown(reason: .invalidLimit)
        )
        XCTAssertEqual(HoldAssessment.assess(percent: 0, limit: 0, externalPower: true, isCharging: false), .holdingAtLimit)
        XCTAssertEqual(HoldAssessment.assess(percent: 2, limit: 0, externalPower: true, isCharging: false), .holdingAtLimit)
        XCTAssertEqual(
            HoldAssessment.assess(percent: 3, limit: 0, externalPower: true, isCharging: false), .aboveLimitNotCharging
        )
        XCTAssertEqual(HoldAssessment.assess(percent: 100, limit: 99, externalPower: true, isCharging: true), .chargingTowardLimit)
    }

    func testOvershootPersistsAcrossBothAboveLimitStatesAndTracksThePeak() {
        var tracker = OvershootTracker()
        XCTAssertEqual(tracker.record(sample(0, .holdingAtLimit, 80, 80)), [])
        XCTAssertEqual(tracker.record(sample(10, .holdingAtLimit, 81, 80)), [])
        XCTAssertEqual(tracker.record(sample(20, .chargingPastLimit, 83, 80)), [
            .overshootStarted(percent: 83, limit: 80), .stateChanged
        ])
        XCTAssertEqual(tracker.record(sample(30, .chargingPastLimit, 88, 80)), [])
        XCTAssertEqual(tracker.record(sample(40, .aboveLimitNotCharging, 87, 80)), [.stateChanged])
        XCTAssertEqual(tracker.record(sample(50, .aboveLimitNotCharging, 90, 80)), [])
        XCTAssertEqual(tracker.record(sample(65, .holdingAtLimit, 82, 80)), [
            .overshootEnded(peakPercent: 90, durationSeconds: 45), .stateChanged
        ])
        XCTAssertEqual(tracker.record(sample(70, .onBattery, 82, 80)), [.stateChanged])
    }

    func testTrackerReportsLimitChangesEvenWhenAssessmentIsUnchanged() {
        var tracker = OvershootTracker()
        XCTAssertEqual(tracker.record(sample(0, .onBattery, 65, 80)), [])
        XCTAssertEqual(tracker.record(sample(10, .onBattery, 64, 85)), [.limitChanged(old: 80, new: 85)])
        XCTAssertEqual(tracker.record(sample(20, .noLimitSet, 63, nil)), [
            .limitChanged(old: 85, new: nil), .stateChanged
        ])
        XCTAssertEqual(tracker.record(sample(30, .noLimitSet, 62, nil)), [])
        XCTAssertEqual(tracker.record(sample(40, .onBattery, 61, 90)), [
            .limitChanged(old: nil, new: 90), .stateChanged
        ])
    }

    func testTrackerUsesTheFirstSampleAsBaselineAndRetainsReadingsThroughGaps() {
        var tracker = OvershootTracker()
        XCTAssertEqual(tracker.record(sample(0, .aboveLimitNotCharging, 85, 80)), [])
        XCTAssertEqual(tracker.record(sample(10, .unknown(reason: .limitUnavailable), 85, nil)), [.stateChanged])
        XCTAssertEqual(tracker.record(sample(20, .unknown(reason: .batteryUnavailable), nil, 80)), [.stateChanged])
        XCTAssertEqual(tracker.record(sample(30, .aboveLimitNotCharging, 86, 80)), [.stateChanged])
        XCTAssertEqual(tracker.record(sample(40, .holdingAtLimit, 86, 90)), [
            .limitChanged(old: 80, new: 90), .overshootEnded(peakPercent: 86, durationSeconds: 40), .stateChanged
        ])
        var initiallyUnavailable = OvershootTracker()
        XCTAssertEqual(initiallyUnavailable.record(sample(0, .unknown(reason: .limitUnavailable), 60, nil)), [])
        XCTAssertEqual(initiallyUnavailable.record(sample(10, .onBattery, 60, 80)), [.stateChanged])
    }

    func testTrackerResetsPeakAndDurationWhenAnOvershootEnds() {
        var tracker = OvershootTracker()
        XCTAssertEqual(tracker.record(sample(0, .aboveLimitNotCharging, 98, 80)), [])
        XCTAssertEqual(tracker.record(sample(10, .onBattery, 97, 80)), [
            .overshootEnded(peakPercent: 98, durationSeconds: 10), .stateChanged
        ])
        XCTAssertEqual(tracker.record(sample(40, .aboveLimitNotCharging, 84, 80)), [
            .overshootStarted(percent: 84, limit: 80), .stateChanged
        ])
        XCTAssertEqual(tracker.record(sample(50, .noLimitSet, 84, nil)), [
            .limitChanged(old: 80, new: nil), .overshootEnded(peakPercent: 84, durationSeconds: 10), .stateChanged
        ])
    }

    private func sample(
        _ seconds: TimeInterval, _ state: HoldAssessment, _ percent: Int?, _ limit: Int?
    ) -> OvershootTracker.Sample {
        OvershootTracker.Sample(
            timestamp: Date(timeIntervalSince1970: seconds), state: state, percent: percent, limit: limit
        )
    }
}
