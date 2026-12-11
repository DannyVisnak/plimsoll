import ChargeCore
import Foundation
import PlimsollPresentation
import SwiftUI

@MainActor
protocol VerifiedAutomationAdapter {
    func inspect(_ status: AppStatus) async throws -> (
        ChargeAutomation.Capabilities, ChargeAutomation.Observation
    )
    // The adapter must arbitrate with manual writers and revalidate host, AC,
    // lease and ownership under the machine lock before doing anything.
    func execute(_ command: ChargeAutomation.Command) async -> ChargeAutomation.Outcome
}

@MainActor
final class AutomationControls: ObservableObject {
    private struct CapabilityReport {
        let sampledAt: Date
        let capabilities: ChargeAutomation.Capabilities
        let hasTemperature: Bool
    }

    @Published private var reportedCapabilities: CapabilityReport?
    @Published private(set) var state: ChargeAutomation.State?
    @Published private(set) var isApplying = false
    @Published private(set) var checkRequired = false
    @Published private(set) var stateKnown = false
    @Published private(set) var pluggedIn = false
    @Published private(set) var holdEnabled = false
    @Published private(set) var heatEnabled = false
    @Published private(set) var departureEnabled = false
    @Published private(set) var holdLower = 75
    @Published private(set) var heatThreshold = 40
    @Published private(set) var departureTime = Date()
    @Published private(set) var departureDays: Set<Int> = [2, 3, 4, 5, 6]
    @Published var confirmsDeparture = false

    private let store: LocalChargingStore
    private let defaults: UserDefaults
    private let adapter: (any VerifiedAutomationAdapter)?
    private var schedule: DepartureSchedule?
    private var lastStatus: AppStatus?
    private var writesApproved = false
    private var historyEnabled: Bool { defaults.object(forKey: "keepChargingHistory") as? Bool ?? true }
    private var configurationRevision: UInt64 = 0

    init(store: LocalChargingStore, defaults: UserDefaults, adapter: (any VerifiedAutomationAdapter)? = nil) {
        self.store = store
        self.defaults = defaults
        self.adapter = adapter
        holdEnabled = defaults.bool(forKey: "chargeSuite.hold")
        heatEnabled = defaults.bool(forKey: "chargeSuite.heat")
        if let value = defaults.object(forKey: "chargeSuite.lower") as? Int, (20...94).contains(value) {
            holdLower = value
        }
        if let value = defaults.object(forKey: "chargeSuite.heatThreshold") as? Int, (30...50).contains(value) {
            heatThreshold = value
        }
        if let data = defaults.data(forKey: "chargeSuite.departure"),
           let saved = try? JSONDecoder().decode(DepartureSchedule.self, from: data), saved.isValid {
            schedule = saved
            departureEnabled = true
            departureDays = saved.weekdays
            departureTime = saved.dateForTimePicker(near: Date()) ?? Date()
        }
    }

    var canChangeLimit: Bool { stateKnown && !isApplying && !checkRequired && state?.requiresRecovery != true }

    private var currentReport: CapabilityReport? {
        guard let status = lastStatus, status.isFresh(at: Date()),
              reportedCapabilities?.sampledAt == status.sampledAt else { return nil }
        return reportedCapabilities
    }

    var topUpAvailability: AppStatus.ControlAvailability {
        guard let capabilities = currentReport?.capabilities else { return .unknown }
        guard capabilities.temporaryTopUp else { return .unavailable }
        guard let limit = configuredLimit else { return .unknown }
        return (1..<100).contains(limit) && capabilities.topUpBaselines.contains(limit) ? .available : .unavailable
    }

    var holdAvailability: AppStatus.ControlAvailability {
        guard let report = currentReport else { return .unknown }
        return report.capabilities.chargeInhibit ? .available : .unavailable
    }

    var heatAvailability: AppStatus.ControlAvailability {
        guard let report = currentReport else { return .unknown }
        guard report.capabilities.chargeInhibit else { return .unavailable }
        return report.hasTemperature ? .available : .unknown
    }

    private var canConfigureRules: Bool { stateKnown && !isApplying && !checkRequired && writesApproved && pluggedIn }
    var canTopUp: Bool { canChangeLimit && writesApproved && pluggedIn && topUpAvailability == .available }
    var canInhibit: Bool { canConfigureRules && holdAvailability == .available }
    var canHeat: Bool { canConfigureRules && heatAvailability == .available }
    var canEditHold: Bool { holdEnabled || canInhibit }
    var canEditHeat: Bool { heatEnabled || canHeat }

    var configuredLimit: Int? { lastStatus?.native?.currentLimit }

    var departureTimeZone: TimeZone {
        schedule.flatMap { TimeZone(identifier: $0.timeZoneIdentifier) } ?? .autoupdatingCurrent
    }

    func observe(_ status: AppStatus?, writesApproved: Bool) async {
        lastStatus = status
        self.writesApproved = writesApproved
        pluggedIn = status?.externalPower == true
        if !stateKnown {
            do {
                state = try await store.automationState()
                stateKnown = true
                checkRequired = state?.outcomeUncertain == true
            } catch {
                checkRequired = true
                return
            }
        }
        guard let status, status.isFresh(at: Date()), adapter != nil else {
            reportedCapabilities = nil
            return
        }
        await advance(.poll)
    }

    func startTopUp() async {
        guard canTopUp else { return }
        await advance(.startTopUp)
    }

    func cancelTopUp() async {
        guard state?.topUp != nil else { return }
        await advance(.cancelTopUp)
    }

    func setHold(_ value: Bool) {
        guard !value || (canInhibit && (configuredLimit ?? 0) > holdLower) else { return }
        configurationRevision &+= 1
        holdEnabled = value
        defaults.set(value, forKey: "chargeSuite.hold")
    }

    func setHeat(_ value: Bool) {
        guard !value || canHeat else { return }
        configurationRevision &+= 1
        heatEnabled = value
        defaults.set(value, forKey: "chargeSuite.heat")
    }

    func setHoldLower(_ value: Int) {
        guard (20..<min(configuredLimit ?? 80, 95)).contains(value) else { return }
        configurationRevision &+= 1
        holdLower = value
        defaults.set(value, forKey: "chargeSuite.lower")
    }

    func setHeatThreshold(_ value: Int) {
        guard (30...50).contains(value) else { return }
        configurationRevision &+= 1
        heatThreshold = value
        defaults.set(value, forKey: "chargeSuite.heatThreshold")
    }

    func setDepartureTime(_ time: Date) {
        configurationRevision &+= 1
        departureTime = time
        if departureEnabled { configureDeparture(enabled: true) }
    }

    func setDepartureDays(_ days: Set<Int>) {
        guard !days.isEmpty, days.allSatisfy({ (1...7).contains($0) }) else { return }
        configurationRevision &+= 1
        departureDays = days
        if departureEnabled { configureDeparture(enabled: true) }
    }

    func configureDeparture(enabled: Bool) {
        guard enabled else {
            configurationRevision &+= 1
            schedule = nil
            departureEnabled = false
            defaults.removeObject(forKey: "chargeSuite.departure")
            return
        }
        guard canTopUp else { return }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = departureTimeZone
        let dateParts = calendar.dateComponents([.hour, .minute], from: departureTime)
        guard let hour = dateParts.hour, let minute = dateParts.minute else { return }
        let next = DepartureSchedule(id: schedule?.id ?? UUID(), weekdays: departureDays, hour: hour, minute: minute,
                                     timeZoneIdentifier: calendar.timeZone.identifier,
                                     leadMinutes: 120, enabledAt: Date())
        guard next.isValid, let encoded = try? JSONEncoder().encode(next) else { return }
        configurationRevision &+= 1
        defaults.set(encoded, forKey: "chargeSuite.departure")
        schedule = next
        departureEnabled = true
    }

    private func advance(_ request: ChargeAutomation.Request) async {
        guard let adapter, !isApplying, let status = lastStatus, status.isFresh(at: Date()) else { return }
        isApplying = true
        defer { isApplying = false }
        do {
            let inspection = try await adapter.inspect(status)
            guard status.sampledAt == lastStatus?.sampledAt, status.isFresh(at: Date()) else { return }
            let temperature = inspection.1.battery?.temperatureCelsius
            let now = Date()
            let hasTemperature = inspection.1.battery.map {
                (0...120).contains(now.timeIntervalSince($0.timestamp)) && temperature?.isFinite == true
            } ?? false
            reportedCapabilities = CapabilityReport(sampledAt: status.sampledAt, capabilities: inspection.0,
                                                    hasTemperature: hasTemperature)
            let capabilities = writesApproved ? inspection.0 : ChargeAutomation.Capabilities()
            if let pending = state?.pending {
                // A restart may leave a written operation without a receipt. Use
                // the fresh observed state to resolve it. Never dispatch it again.
                let reconciled = try await store.resolveAutomation(
                    commandID: pending.id, outcome: .observed(inspection.1),
                    now: Date(), recordEvents: historyEnabled
                )
                state = reconciled.state
                checkRequired = reconciled.state.outcomeUncertain
                return
            }
            if request == .poll, !holdEnabled, !heatEnabled, schedule == nil, state?.requiresRecovery != true {
                state = try await store.automationState()
                checkRequired = state?.outcomeUncertain == true
                guard state?.requiresRecovery == true else { return }
            }

            // The chosen and observed cap is separate from an effective temporary state.
            guard let baseline = state?.topUp?.baseline ?? status.chargeLimitBelowFull else { return }
            let policy = ChargePolicy(upperLimit: baseline, lowerLimit: holdEnabled ? holdLower : nil,
                                      heatPauseCelsius: heatEnabled ? Double(heatThreshold) : nil)
            let admittedRevision = configurationRevision
            let admittedWriteApproval = writesApproved
            let next = try await store.evaluateAutomation(
                configuration: ChargeAutomation.Configuration(policy: policy, departure: schedule),
                capabilities: capabilities, observation: inspection.1,
                request: request, now: Date(), recordEvents: historyEnabled
            )
            state = next.state
            checkRequired = next.state.outcomeUncertain
            guard let command = next.command else { return }
            guard configurationRevision == admittedRevision, writesApproved == admittedWriteApproval,
                  lastStatus?.sampledAt == status.sampledAt, status.isFresh(at: Date()) else {
                // No hardware request was issued. A later evaluation must use fresh evidence.
                let declined = try await store.resolveAutomation(
                    commandID: command.id, outcome: .declined, now: Date(), recordEvents: historyEnabled
                )
                state = declined.state
                checkRequired = declined.state.outcomeUncertain
                return
            }
            // Only dispatch a new command returned after its state was persisted.
            let outcome = await adapter.execute(command)
            let resolved = try await store.resolveAutomation(commandID: command.id, outcome: outcome,
                                                              now: Date(), recordEvents: historyEnabled)
            state = resolved.state
            checkRequired = resolved.state.outcomeUncertain
        } catch {
            reportedCapabilities = nil
            checkRequired = true
        }
    }
}
