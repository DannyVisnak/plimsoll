import Foundation
import XCTest
@testable import ChargeCore

final class ChargeAutomationTests: XCTestCase {
    private typealias Automation = ChargeAutomation
    private let now = Date(timeIntervalSince1970: 1_767_600_000)
    private let capabilities = ChargeAutomation.Capabilities(temporaryTopUp: true, chargeInhibit: true, topUpBaselines: [80, 85, 90, 95])
    private let normal = ChargeAutomation.Configuration(policy: ChargePolicy(upperLimit: 80))

    func testTopUpRequiresCapabilityFreshObservationAndProvenBaseline() {
        let empty = Automation.State()
        let safe = observation(80, topUp: .inactive(configuredLimit: 80))
        let defaultResult = evaluate(empty, request: .startTopUp, observation: safe, capabilities: .init())
        XCTAssertEqual(defaultResult.events, [.refused(.topUpUnavailable)])
        XCTAssertNil(defaultResult.command)
        XCTAssertEqual(evaluate(empty, request: .startTopUp, observation: observation(80, age: 121)).events,
                       [.refused(.staleObservation)])
        XCTAssertEqual(evaluate(empty, request: .startTopUp, observation: observation(80, age: -1)).events,
                       [.refused(.staleObservation)])
        XCTAssertEqual(evaluate(empty, request: .startTopUp, observation: observation(80, plugged: false)).events,
                       [.refused(.notPluggedIn)])
        let ambiguous = evaluate(empty, request: .startTopUp, observation: observation(80))
        XCTAssertEqual(ambiguous.events, [.refused(.readbackUnavailable)])
        XCTAssertNil(ambiguous.command)
        let outside = observation(80, topUp: .inactive(configuredLimit: 85))
        XCTAssertEqual(evaluate(empty, request: .startTopUp, observation: outside).events,
                       [.refused(.externalChange)])
    }

    func testTopUpEndsAfterFullReadbackAndConfirmsOriginalLimit() throws {
        let started = evaluate(Automation.State(), request: .startTopUp,
                               observation: observation(80, topUp: .inactive(configuredLimit: 80)))
        let start = try XCTUnwrap(started.command)
        guard case .startTopUp(let baseline, let expiresAt) = start.action else { return XCTFail("Expected top-up") }
        XCTAssertEqual(baseline, 80)
        XCTAssertEqual(expiresAt, now.addingTimeInterval(6 * 3600))
        let active = Automation.resolve(
            state: started.state, commandID: start.id,
            outcome: .observed(observation(82, topUp: .active(configuredLimit: 80, owner: start.id))), now: now
        )
        XCTAssertEqual(active.events, [.commandConfirmed(start.id)])
        let ended = evaluate(active.state, observation: observation(100, topUp: .active(configuredLimit: 80, owner: start.id)))
        let end = try XCTUnwrap(ended.command)
        XCTAssertEqual(end.action, .endTopUp(baseline: 80, owner: start.id))
        XCTAssertTrue(ended.events.contains(.topUpEnding(.full)))
        let verified = Automation.resolve(
            state: ended.state, commandID: end.id,
            outcome: .observed(observation(100, topUp: .inactive(configuredLimit: 80))), now: now
        )
        XCTAssertEqual(verified.events, [.commandConfirmed(end.id), .topUpFinished(.full)])
        XCTAssertNil(verified.state.topUp)
    }

    func testLossOfPowerQueuesEndAndRefusesToOverwriteAnExternalSetting() throws {
        let started = evaluate(Automation.State(), request: .startTopUp,
                               observation: observation(80, topUp: .inactive(configuredLimit: 80)))
        let start = try XCTUnwrap(started.command)
        let own = Automation.TopUpReadback.active(configuredLimit: 80, owner: start.id)
        let active = Automation.resolve(state: started.state, commandID: start.id,
                                        outcome: .observed(observation(82, topUp: own)), now: now).state
        let unplugged = evaluate(active, observation: observation(82, plugged: false, topUp: own))
        XCTAssertEqual(unplugged.events, [.topUpEnding(.unplugged), .refused(.notPluggedIn)])
        XCTAssertNil(unplugged.command)
        let external = evaluate(unplugged.state, observation: observation(82, topUp: .inactive(configuredLimit: 85)))
        XCTAssertEqual(external.events, [.refused(.externalChange)])
        XCTAssertNil(external.command)
        XCTAssertNil(external.state.topUp)
        let reconnected = evaluate(unplugged.state, observation: observation(82, topUp: own))
        XCTAssertEqual(reconnected.command?.action, .endTopUp(baseline: 80, owner: start.id))
    }

    func testPendingOrUncertainCommandIsNeverReplayedAfterRestart() throws {
        let started = evaluate(Automation.State(), request: .startTopUp,
                               observation: observation(80, topUp: .inactive(configuredLimit: 80)))
        let command = try XCTUnwrap(started.command)
        let restored = try roundTrip(started.state)
        let tick = evaluate(restored, observation: observation(80, topUp: .inactive(configuredLimit: 80)))
        XCTAssertEqual(tick.events, [.refused(.commandInFlight)])
        XCTAssertNil(tick.command)
        let unsure = Automation.resolve(state: restored, commandID: command.id, outcome: .unknown, now: now)
        XCTAssertEqual(unsure.events, [.commandUncertain(command.id)])
        let restarted = evaluate(try roundTrip(unsure.state), request: .startTopUp,
                                 observation: observation(80, topUp: .inactive(configuredLimit: 80)))
        XCTAssertEqual(restarted.events, [.refused(.uncertainOutcome)])
        XCTAssertNil(restarted.command)
        let staleID = Automation.resolve(state: unsure.state, commandID: Automation.Command.ID(namespace: UUID(), sequence: 1),
                                         outcome: .declined, now: now)
        XCTAssertEqual(staleID.events, [.refused(.unexpectedCommand)])
        XCTAssertEqual(staleID.state, unsure.state)
    }

    func testCancelDuringPendingTopUpWaitsForProofThenEndsIt() throws {
        let planned = evaluate(.init(), request: .startTopUp,
                               observation: observation(80, topUp: .inactive(configuredLimit: 80)))
        let command = try XCTUnwrap(planned.command)
        let cancel = evaluate(planned.state, request: .cancelTopUp,
                              observation: observation(80, topUp: .inactive(configuredLimit: 80)))
        XCTAssertEqual(cancel.events, [.topUpEnding(.cancelled), .refused(.commandInFlight)])
        XCTAssertNil(cancel.command)
        let unreadable = Automation.resolve(
            state: cancel.state, commandID: command.id,
            outcome: .observed(observation(80, topUp: .active(configuredLimit: 80, owner: nil))), now: now
        )
        XCTAssertEqual(unreadable.events, [.commandUncertain(command.id)])
        let owned = observation(80, topUp: .active(configuredLimit: 80, owner: command.id))
        let proved = Automation.resolve(state: unreadable.state, commandID: command.id, outcome: .observed(owned), now: now)
        let ending = evaluate(proved.state, observation: owned)
        XCTAssertEqual(ending.command?.action, .endTopUp(baseline: 80, owner: command.id))
    }

    func testExpiredUnconfirmedTopUpNeedsFreshReadbackOfOriginalLimit() throws {
        let planned = evaluate(.init(), request: .startTopUp,
                               observation: observation(80, topUp: .inactive(configuredLimit: 80)))
        let command = try XCTUnwrap(planned.command)
        let pending = Automation.resolve(state: planned.state, commandID: command.id, outcome: .unknown, now: now)
        let restarted = try roundTrip(pending.state)
        let expiryOffset: TimeInterval = 6 * 3600
        let expiry = now.addingTimeInterval(expiryOffset)
        for sample in [
            observation(80, age: -expiryOffset + 1, topUp: .inactive(configuredLimit: 80)),
            observation(80, age: -expiryOffset, topUp: .inactive(configuredLimit: 85)),
            observation(80, age: -expiryOffset, topUp: .unknown),
        ] {
            let unresolved = Automation.resolve(state: restarted, commandID: command.id, outcome: .observed(sample), now: expiry)
            XCTAssertTrue(unresolved.state.requiresRecovery)
            XCTAssertNil(unresolved.command)
        }
        let restored = observation(80, age: -expiryOffset, topUp: .inactive(configuredLimit: 80))
        let finished = Automation.resolve(state: restarted, commandID: command.id, outcome: .observed(restored), now: expiry)
        XCTAssertFalse(finished.state.requiresRecovery)
        XCTAssertEqual(finished.events, [.expiredLeaseCleared(command.id)])
        XCTAssertNil(finished.command)
    }

    func testExpiredUnconfirmedInhibitRenewalClearsOldOwnershipOnlyWhenReadbackIsReleased() throws {
        let configuration = Automation.Configuration(policy: ChargePolicy(upperLimit: 80, lowerLimit: 75))
        let start = evaluate(.init(), configuration: configuration, observation: observation(82, inhibit: .released))
        let first = try XCTUnwrap(start.command)
        let owned = Automation.InhibitReadback.held(owner: first.id)
        let active = Automation.resolve(state: start.state, commandID: first.id,
                                        outcome: .observed(observation(82, inhibit: owned)), now: now)
        let renewal = Automation.evaluate(state: active.state, configuration: configuration, capabilities: capabilities,
                                          observation: observation(82, age: -90, inhibit: owned),
                                          now: now.addingTimeInterval(90))
        let command = try XCTUnwrap(renewal.command)
        let expiryOffset: TimeInterval = 210
        let expiry = now.addingTimeInterval(expiryOffset)
        let foreign = observation(82, age: -expiryOffset, inhibit: .held(owner: nil))
        let blocked = Automation.resolve(state: renewal.state, commandID: command.id, outcome: .observed(foreign), now: expiry)
        XCTAssertTrue(blocked.state.requiresRecovery)
        XCTAssertNil(blocked.command)

        let released = observation(82, age: -expiryOffset, inhibit: .released)
        let cleared = Automation.resolve(state: try roundTrip(blocked.state), commandID: command.id,
                                         outcome: .observed(released), now: expiry)
        XCTAssertFalse(cleared.state.requiresRecovery)
        XCTAssertEqual(cleared.events, [.expiredLeaseCleared(command.id)])
        XCTAssertNil(cleared.command)
    }

    func testExpiredTopUpEndsEvenBeforeTheBatteryIsFull() throws {
        let planned = evaluate(.init(), request: .startTopUp,
                               observation: observation(80, topUp: .inactive(configuredLimit: 80)))
        let command = try XCTUnwrap(planned.command)
        let readback = Automation.TopUpReadback.active(configuredLimit: 80, owner: command.id)
        let active = Automation.resolve(state: planned.state, commandID: command.id,
                                        outcome: .observed(observation(82, topUp: readback)), now: now)
        let later = now.addingTimeInterval(6 * 3600)
        let fresh = observation(90, age: -6 * 3600, topUp: readback)
        let ending = Automation.evaluate(state: active.state, configuration: normal, capabilities: capabilities,
                                         observation: fresh, now: later)
        XCTAssertEqual(ending.command?.action, .endTopUp(baseline: 80, owner: command.id))
        XCTAssertTrue(ending.events.contains(.topUpEnding(.expired)))
    }

    func testThermalHysteresisIsIndependentOfTheHoldBand() throws {
        let configuration = Automation.Configuration(policy: ChargePolicy(upperLimit: 80, lowerLimit: 75, heatPauseCelsius: 40))
        let started = evaluate(Automation.State(), configuration: configuration,
                               observation: observation(80, temperature: 36, inhibit: .released))
        let command = try XCTUnwrap(started.command)
        let owned = Automation.InhibitReadback.held(owner: command.id)
        let held = Automation.resolve(state: started.state, commandID: command.id,
                                      outcome: .observed(observation(80, temperature: 36, inhibit: owned)), now: now).state
        let withinBand = evaluate(held, configuration: configuration,
                                  observation: observation(78, temperature: 39, inhibit: owned))
        XCTAssertNil(withinBand.command)
        let atLower = evaluate(withinBand.state, configuration: configuration,
                               observation: observation(75, temperature: 39, inhibit: owned))
        XCTAssertEqual(atLower.command?.action, .releaseCharging(owner: command.id))
        let hot = evaluate(Automation.State(), configuration: configuration,
                           observation: observation(70, temperature: 40, inhibit: .released))
        let hotCommand = try XCTUnwrap(hot.command)
        let hotOwned = Automation.InhibitReadback.held(owner: hotCommand.id)
        let hotState = Automation.resolve(state: hot.state, commandID: hotCommand.id,
                                          outcome: .observed(observation(70, temperature: 40, inhibit: hotOwned)), now: now).state
        XCTAssertNil(evaluate(hotState, configuration: configuration,
                              observation: observation(70, temperature: 38.1, inhibit: hotOwned)).command)
        XCTAssertEqual(evaluate(hotState, configuration: configuration,
                                observation: observation(70, temperature: 38, inhibit: hotOwned)).command?.action,
                       .releaseCharging(owner: hotCommand.id))
    }

    func testHoldRulesNeverTurnIntoLimitWritesWithoutAProvenInhibitRoute() {
        let configuration = Automation.Configuration(policy: ChargePolicy(upperLimit: 80, lowerLimit: 75, heatPauseCelsius: 40))
        let result = evaluate(Automation.State(), configuration: configuration,
                              observation: observation(82, temperature: 42), capabilities: .init())
        XCTAssertEqual(result.events, [.refused(.chargeInhibitUnavailable)])
        XCTAssertNil(result.command)
        let noTemperature = evaluate(Automation.State(), configuration: configuration,
                                     observation: observation(82, inhibit: .released))
        XCTAssertEqual(noTemperature.events, [.refused(.temperatureUnavailable)])
        XCTAssertNil(noTemperature.command)
    }

    func testDepartureConsumesOccurrenceOnceAcrossRestartAndRecordsMissedWindow() throws {
        let schedule = DepartureSchedule(weekdays: [2], hour: 10, minute: 0, timeZoneIdentifier: "UTC",
                                         leadMinutes: 120, enabledAt: now.addingTimeInterval(-3600))
        let departure = try XCTUnwrap(schedule.occurrence(near: now)?.departure)
        let configuration = Automation.Configuration(policy: ChargePolicy(upperLimit: 80), departure: schedule)
        let safe = observation(80, topUp: .inactive(configuredLimit: 80))
        let planned = evaluate(Automation.State(), configuration: configuration, observation: safe)
        let command = try XCTUnwrap(planned.command)
        XCTAssertEqual(command.action, .startTopUp(baseline: 80, expiresAt: departure))
        let declined = Automation.resolve(state: planned.state, commandID: command.id, outcome: .declined, now: now)
        let retryTime = now.addingTimeInterval(121)
        let retrySample = observation(80, age: -121, topUp: .inactive(configuredLimit: 80))
        let restarted = Automation.evaluate(state: try roundTrip(declined.state), configuration: configuration,
                                            capabilities: capabilities, observation: retrySample, now: retryTime)
        XCTAssertNil(restarted.command)
        let withoutSample = Automation.evaluate(state: restarted.state, configuration: configuration,
                                                capabilities: capabilities, observation: safe, now: departure)
        XCTAssertTrue(withoutSample.events.isEmpty)
        let deadlineSample = observation(80, age: now.timeIntervalSince(departure), topUp: .inactive(configuredLimit: 80))
        let missed = Automation.evaluate(state: withoutSample.state, configuration: configuration, capabilities: capabilities,
                                         observation: deadlineSample, request: .poll, now: departure)
        XCTAssertEqual(missed.events.count, 1)
        guard case .some(.departureMissed) = missed.events.first else { return XCTFail("Expected a missed departure") }
        XCTAssertNil(missed.command)
        let repeated = Automation.evaluate(state: try roundTrip(missed.state), configuration: configuration,
                                           capabilities: capabilities, observation: deadlineSample, request: .poll, now: departure)
        XCTAssertTrue(repeated.events.isEmpty)
    }

    func testExpiredScheduleIDsFreeCapacityWithoutEvictingNearbyDepartures() throws {
        let day: TimeInterval = 24 * 60 * 60
        let schedules = (0...32).map { _ in
            DepartureSchedule(weekdays: Set(1...7), hour: 8, minute: 0, timeZoneIdentifier: "UTC",
                              leadMinutes: 120, enabledAt: now.addingTimeInterval(-day))
        }
        let sample = observation(100, topUp: .inactive(configuredLimit: 80))
        var state = Automation.State()
        for schedule in schedules.prefix(32) {
            let result = evaluate(state, configuration: .init(policy: normal.policy, departure: schedule),
                                  observation: sample)
            XCTAssertEqual(result.events, [.departureSatisfied(try XCTUnwrap(schedule.occurrence(near: now)))])
            state = result.state
        }
        let next = try XCTUnwrap(schedules.last)
        let nextConfiguration = Automation.Configuration(policy: normal.policy, departure: next)
        XCTAssertEqual(evaluate(state, configuration: nextConfiguration, observation: sample).events,
                       [.refused(.scheduleLimitReached)])

        let later = now.addingTimeInterval(8 * day)
        let lateSample = observation(100, age: -8 * day, topUp: .inactive(configuredLimit: 80))
        let advanced = Automation.evaluate(state: try roundTrip(state), configuration: nextConfiguration,
                                           capabilities: capabilities, observation: lateSample, now: later)
        XCTAssertEqual(advanced.events, [.departureSatisfied(try XCTUnwrap(next.occurrence(near: later)))])
        let repeated = Automation.evaluate(state: try roundTrip(advanced.state), configuration: nextConfiguration,
                                           capabilities: capabilities, observation: lateSample, now: later)
        XCTAssertTrue(repeated.events.isEmpty)
    }

    func testDeparturePickerPreservesStoredWallTimeEvenOnSpringForwardDay() throws {
        let iso = ISO8601DateFormatter()
        let springForward = try XCTUnwrap(iso.date(from: "2026-03-08T12:00:00Z"))
        let schedule = DepartureSchedule(weekdays: [1], hour: 2, minute: 30, timeZoneIdentifier: "America/New_York",
                                         leadMinutes: 120, enabledAt: springForward.addingTimeInterval(-86400))
        let editDate = try XCTUnwrap(schedule.dateForTimePicker(near: springForward))
        XCTAssertEqual(iso.string(from: editDate), "2026-03-09T06:30:00Z")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: schedule.timeZoneIdentifier))
        XCTAssertEqual(calendar.component(.hour, from: editDate), 2)
        XCTAssertEqual(calendar.component(.minute, from: editDate), 30)
    }

    func testCalendarUsesConfiguredZoneAndFirstOccurrenceOnRepeatedHour() throws {
        let formatter = ISO8601DateFormatter()
        let enabled = try XCTUnwrap(formatter.date(from: "2026-10-31T12:00:00Z"))
        let now = try XCTUnwrap(formatter.date(from: "2026-11-01T04:30:00Z"))
        let expected = try XCTUnwrap(formatter.date(from: "2026-11-01T05:30:00Z"))
        let schedule = DepartureSchedule(weekdays: [1], hour: 1, minute: 30, timeZoneIdentifier: "America/New_York",
                                         leadMinutes: 120, enabledAt: enabled)
        XCTAssertEqual(schedule.occurrence(near: now)?.departure, expected)
    }

    func testCalendarMovesSkippedTimeForwardWithoutBackfillingBeforeEnabledDate() throws {
        let formatter = ISO8601DateFormatter()
        let enabled = try XCTUnwrap(formatter.date(from: "2026-03-07T12:00:00Z"))
        let now = try XCTUnwrap(formatter.date(from: "2026-03-08T06:30:00Z"))
        let expected = try XCTUnwrap(formatter.date(from: "2026-03-08T07:30:00Z"))
        let schedule = DepartureSchedule(weekdays: [1], hour: 2, minute: 30, timeZoneIdentifier: "America/New_York",
                                         leadMinutes: 120, enabledAt: enabled)
        XCTAssertEqual(schedule.occurrence(near: now)?.departure, expected)
        let late = DepartureSchedule(weekdays: [1], hour: 2, minute: 30, timeZoneIdentifier: "America/New_York",
                                      leadMinutes: 120, enabledAt: expected.addingTimeInterval(1))
        XCTAssertNil(late.occurrence(near: expected.addingTimeInterval(60)))
    }

    func testHoldLeaseRenewsOnlyWithEvidenceOfExistingOwnership() throws {
        let configuration = Automation.Configuration(policy: ChargePolicy(upperLimit: 80, lowerLimit: 75))
        let planned = evaluate(.init(), configuration: configuration, observation: observation(80, inhibit: .released))
        let command = try XCTUnwrap(planned.command)
        XCTAssertEqual(command.action, .holdCharging(expiresAt: now.addingTimeInterval(120), replacing: nil))
        let own = Automation.InhibitReadback.held(owner: command.id)
        let held = Automation.resolve(state: planned.state, commandID: command.id,
                                      outcome: .observed(observation(80, inhibit: own)), now: now)
        let later = now.addingTimeInterval(100)
        let renewal = Automation.evaluate(state: held.state, configuration: configuration, capabilities: capabilities,
                                          observation: observation(78, age: -100, inhibit: own), now: later)
        XCTAssertEqual(renewal.command?.action,
                       .holdCharging(expiresAt: later.addingTimeInterval(120), replacing: command.id))
        let outside = Automation.evaluate(state: held.state, configuration: configuration, capabilities: capabilities,
                                          observation: observation(78, age: -100, inhibit: .held(owner: nil)), now: later)
        XCTAssertEqual(outside.events, [.refused(.externalChange)])
        XCTAssertNil(outside.command)
    }

    private func evaluate(_ state: Automation.State, configuration: Automation.Configuration? = nil,
                          request: Automation.Request = .poll, observation: Automation.Observation,
                          capabilities: Automation.Capabilities? = nil) -> Automation.Transition {
        Automation.evaluate(state: state, configuration: configuration ?? normal,
                            capabilities: capabilities ?? self.capabilities, observation: observation,
                            request: request, now: now)
    }

    private func observation(_ percent: Int, temperature: Double? = nil, age: TimeInterval = 0, plugged: Bool = true,
                             topUp: Automation.TopUpReadback = .unknown,
                             inhibit: Automation.InhibitReadback = .unknown) -> Automation.Observation {
        let battery = BatterySnapshot(percent: percent, isCharging: percent < 100, externalPowerConnected: plugged,
                                      temperatureCelsius: temperature, timestamp: now.addingTimeInterval(-age))
        return Automation.Observation(battery: battery, topUp: topUp, inhibit: inhibit)
    }

    private func roundTrip(_ state: Automation.State) throws -> Automation.State {
        try JSONDecoder().decode(Automation.State.self, from: JSONEncoder().encode(state))
    }
}
