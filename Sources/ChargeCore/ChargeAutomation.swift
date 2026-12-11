import Foundation

/// Plans bounded, verified-capability operations without accessing charging hardware.
public enum ChargeAutomation {
    public struct Configuration: Codable, Equatable {
        public let policy: ChargePolicy
        public let departure: DepartureSchedule?

        public init(policy: ChargePolicy, departure: DepartureSchedule? = nil) {
            self.policy = policy
            self.departure = departure
        }
    }

    public struct Capabilities: Equatable {
        public let temporaryTopUp: Bool
        public let chargeInhibit: Bool
        public let topUpBaselines: Set<Int>

        /// These contracts require ownership-aware readback and independent expiry.
        /// A delayed command must be refused once its lease deadline is reached.
        public init(temporaryTopUp: Bool = false, chargeInhibit: Bool = false, topUpBaselines: Set<Int> = []) {
            self.temporaryTopUp = temporaryTopUp
            self.chargeInhibit = chargeInhibit
            self.topUpBaselines = topUpBaselines
        }
    }

    public enum TopUpReadback: Equatable {
        case unknown
        case inactive(configuredLimit: Int)
        case active(configuredLimit: Int, owner: Command.ID?)
    }

    public enum InhibitReadback: Equatable {
        case unknown
        case released
        case held(owner: Command.ID?)
    }

    public struct Observation: Equatable {
        public let battery: BatterySnapshot?
        public let topUp: TopUpReadback
        public let inhibit: InhibitReadback

        /// The snapshot time represents a paired observation of all supplied fields.
        public init(battery: BatterySnapshot?, topUp: TopUpReadback = .unknown, inhibit: InhibitReadback = .unknown) {
            self.battery = battery
            self.topUp = topUp
            self.inhibit = inhibit
        }
    }

    public enum Request: Equatable { case poll, startTopUp, cancelTopUp }

    public enum EndReason: String, Codable, Equatable {
        case full, expired, unplugged, cancelled, nativeCompleted, safetyConditionsChanged
    }

    public enum Refusal: String, Codable, Equatable {
        case invalidPolicy, invalidSchedule, scheduleLimitReached, clockWentBack
        case topUpUnavailable, chargeInhibitUnavailable, staleObservation, notPluggedIn
        case readbackUnavailable, temperatureUnavailable, waitingForCooling, alreadyFull, noTopUp, alreadyActive
        case externalChange, commandInFlight, uncertainOutcome, unexpectedCommand, coolingDown, commandLimitReached
    }

    public enum Action: Codable, Equatable {
        case startTopUp(baseline: Int, expiresAt: Date)
        case endTopUp(baseline: Int, owner: Command.ID)
        case holdCharging(expiresAt: Date, replacing: Command.ID?)
        case releaseCharging(owner: Command.ID)
    }

    public struct Command: Codable, Equatable {
        public struct ID: Codable, Equatable {
            public let namespace: UUID
            public let sequence: UInt64

            public init(namespace: UUID, sequence: UInt64) {
                self.namespace = namespace
                self.sequence = sequence
            }
        }

        public let id: ID
        public let action: Action
        public let issuedAt: Date
    }

    public enum Event: Codable, Equatable {
        case refused(Refusal)
        case commandProposed(Command)
        case commandConfirmed(Command.ID)
        case commandDeclined(Command.ID)
        case commandUncertain(Command.ID)
        case expiredLeaseCleared(Command.ID)
        case topUpEnding(EndReason)
        case topUpFinished(EndReason)
        case departureMissed(DepartureSchedule.Occurrence)
        case departureSatisfied(DepartureSchedule.Occurrence)
    }

    public enum Outcome: Equatable {
        case observed(Observation)
        /// Use only when the adapter knows no hardware action occurred.
        case declined
        case unknown
    }

    public struct TopUp: Codable, Equatable {
        public let owner: Command.ID
        public let baseline: Int
        public let expiresAt: Date
        public fileprivate(set) var endReason: EndReason? = nil
    }

    fileprivate struct Hold: Codable, Equatable {
        let owner: Command.ID
        let expiresAt: Date
    }

    public struct State: Codable, Equatable {
        public let namespace: UUID
        public fileprivate(set) var topUp: TopUp?
        public fileprivate(set) var pending: Command?
        public fileprivate(set) var outcomeUncertain = false
        fileprivate var commandSequence: UInt64 = 0
        fileprivate var hold: Hold?
        fileprivate var holdingInBand = false
        fileprivate var thermallyPaused = false
        fileprivate var bandUpper: Int?
        fileprivate var bandLower: Int?
        fileprivate var thermalThreshold: Double?
        fileprivate var completedDepartures: [UUID: Date] = [:]
        fileprivate var attemptedDepartures: [UUID: Date]?
        fileprivate var observedTime: Date?
        fileprivate var replyDeadline: Date?
        fileprivate var retryNotBefore: Date?
        fileprivate var stopAfterStart: EndReason?

        public var requiresRecovery: Bool {
            topUp != nil || hold != nil || pending != nil || outcomeUncertain
        }

        public init(namespace: UUID = UUID()) { self.namespace = namespace }
    }

    public struct Transition: Equatable {
        public let state: State
        public let events: [Event]
        /// Returned only for a new decision. Persist state before dispatching once.
        public let command: Command?
    }

    public static func evaluate(state: State, configuration: Configuration, capabilities: Capabilities,
                                observation: Observation, request: Request = .poll, now: Date) -> Transition {
        var evaluation = Evaluation(state: state)
        guard now.timeIntervalSinceReferenceDate.isFinite, state.observedTime.map({ now >= $0 }) ?? true else {
            return evaluation.refuse(.clockWentBack)
        }
        evaluation.state.observedTime = now
        if let pending = state.pending {
            if case .startTopUp(_, let expiresAt) = pending.action, state.stopAfterStart == nil {
                let stop: EndReason?
                if request == .cancelTopUp { stop = .cancelled }
                else if now >= expiresAt { stop = .expired }
                else if freshBattery(observation, now: now)?.externalPowerConnected == false { stop = .unplugged }
                else { stop = nil }
                if let stop = stop {
                    evaluation.state.stopAfterStart = stop
                    evaluation.events.append(.topUpEnding(stop))
                }
            }
            if !state.outcomeUncertain && now >= (state.replyDeadline ?? now) {
                evaluation.state.outcomeUncertain = true
                evaluation.events.append(.commandUncertain(pending.id))
            }
            return evaluation.refuse(evaluation.state.outcomeUncertain ? .uncertainOutcome : .commandInFlight)
        }

        let policyValid = (try? configuration.policy.validate()) != nil
        let scheduleValid = configuration.departure?.isValid != false
        let scheduleOccurrence = scheduleValid ? configuration.departure?.occurrence(near: now) : nil
        evaluation.discardExpiredDepartureRecords(at: now)
        var departure: DepartureSchedule.Occurrence?
        if let occurrence = scheduleOccurrence,
           evaluation.state.completedDepartures[occurrence.scheduleID].map({ $0 < occurrence.departure }) ?? true {
            let attempted = evaluation.state.attemptedDepartures?[occurrence.scheduleID]
            let knownSchedules = Set(evaluation.state.completedDepartures.keys)
                .union(evaluation.state.attemptedDepartures?.keys.map { $0 } ?? [])
            if !knownSchedules.contains(occurrence.scheduleID) && knownSchedules.count >= 32 {
                evaluation.events.append(.refused(.scheduleLimitReached))
            } else if now >= occurrence.departure {
                if let battery = freshBattery(observation, now: now) {
                    evaluation.recordDeparture(occurrence)
                    evaluation.events.append(battery.percent == 100 ? .departureSatisfied(occurrence) : .departureMissed(occurrence))
                }
            } else if attempted.map({ $0 < occurrence.departure }) ?? true {
                departure = occurrence
            }
        }
        if !scheduleValid { evaluation.events.append(.refused(.invalidSchedule)) }

        let policy = configuration.policy
        let hasHoldRules = policy.lowerLimit != nil || policy.heatPauseCelsius != nil
        if state.topUp == nil && state.hold == nil && !hasHoldRules && departure == nil && request == .poll {
            return policyValid ? evaluation.transition : evaluation.refuse(.invalidPolicy)
        }
        if request == .cancelTopUp && state.topUp == nil { return evaluation.refuse(.noTopUp) }
        if request == .startTopUp && state.topUp != nil { evaluation.events.append(.refused(.alreadyActive)) }

        if request == .cancelTopUp { evaluation.endTopUp(.cancelled) }
        if let active = state.topUp, now >= active.expiresAt { evaluation.endTopUp(.expired) }
        if !policyValid { evaluation.endTopUp(.safetyConditionsChanged) }
        guard let battery = freshBattery(observation, now: now) else { return evaluation.refuse(.staleObservation) }
        if !battery.externalPowerConnected { evaluation.endTopUp(.unplugged) }
        if battery.percent == 100 { evaluation.endTopUp(.full) }

        let checkTemperature = policy.heatPauseCelsius != nil
        let temperature = battery.temperatureCelsius.flatMap { $0.isFinite ? $0 : nil }
        let inhibitIsOutside: Bool
        if case .held(let owner) = observation.inhibit {
            inhibitIsOutside = owner == nil || owner != state.hold?.owner
        } else {
            inhibitIsOutside = false
        }
        let hasThermalControl = !checkTemperature || (capabilities.chargeInhibit && temperature != nil &&
            !inhibitIsOutside && observation.inhibit != .unknown)
        if !hasThermalControl { evaluation.endTopUp(.safetyConditionsChanged) }

        if let active = evaluation.state.topUp {
            switch observation.topUp {
            case .inactive(let current) where current == active.baseline:
                evaluation.state.topUp = nil
                evaluation.events.append(.topUpFinished(active.endReason ?? .nativeCompleted))
                return evaluation.transition
            case .active(let current, let owner) where current == active.baseline && owner == active.owner:
                if active.endReason != nil {
                    guard battery.externalPowerConnected else { return evaluation.refuse(.notPluggedIn) }
                    guard capabilities.temporaryTopUp else { return evaluation.refuse(.topUpUnavailable) }
                    return evaluation.propose(.endTopUp(baseline: active.baseline, owner: active.owner), now: now)
                }
            case .unknown:
                return evaluation.refuse(.readbackUnavailable)
            default:
                evaluation.state.topUp = nil
                return evaluation.refuse(.externalChange)
            }
        }

        guard policyValid else { return evaluation.refuse(.invalidPolicy) }
        let nowOnAC = battery.externalPowerConnected
        let topUpWanted = evaluation.state.topUp == nil && (request == .startTopUp || departure != nil)
        if topUpWanted && (!capabilities.temporaryTopUp || !capabilities.topUpBaselines.contains(policy.upperLimit) ||
                           policy.upperLimit >= 100) {
            evaluation.events.append(.refused(.topUpUnavailable))
        }
        guard nowOnAC else { return evaluation.refuse(.notPluggedIn) }
        if checkTemperature && !capabilities.chargeInhibit { return evaluation.refuse(.chargeInhibitUnavailable) }
        if checkTemperature && temperature == nil { return evaluation.refuse(.temperatureUnavailable) }
        evaluation.updateHoldRules(policy: policy, percent: battery.percent, temperature: temperature)

        if topUpWanted && capabilities.temporaryTopUp && capabilities.topUpBaselines.contains(policy.upperLimit) &&
            policy.upperLimit < 100 {
            if inhibitIsOutside { return evaluation.refuse(.externalChange) }
            if evaluation.state.thermallyPaused {
                evaluation.events.append(.refused(.waitingForCooling))
            } else if hasThermalControl {
                return evaluation.startTopUp(battery: battery, readback: observation.topUp,
                                             baseline: policy.upperLimit, departure: departure, now: now)
            } else {
                evaluation.events.append(.refused(.readbackUnavailable))
            }
        }

        let holdWanted = evaluation.state.thermallyPaused ||
            (evaluation.state.topUp == nil && evaluation.state.holdingInBand)
        return evaluation.applyHold(wanted: holdWanted, configured: hasHoldRules, capability: capabilities.chargeInhibit,
                                    readback: observation.inhibit, now: now)
    }

    public static func resolve(state: State, commandID: Command.ID, outcome: Outcome, now: Date) -> Transition {
        var evaluation = Evaluation(state: state)
        guard let command = state.pending, command.id == commandID else { return evaluation.refuse(.unexpectedCommand) }
        if case .declined = outcome {
            evaluation.state.pending = nil
            evaluation.state.outcomeUncertain = false
            evaluation.state.replyDeadline = nil
            evaluation.state.retryNotBefore = now.addingTimeInterval(120)
            evaluation.state.stopAfterStart = nil
            evaluation.events.append(.commandDeclined(command.id))
            return evaluation.transition
        }
        guard case .observed(let observation) = outcome, let battery = freshBattery(observation, now: now),
              battery.timestamp >= command.issuedAt else {
            return evaluation.markUncertain(command.id)
        }
        let isExpiredAndInactive = command.leaseExpiredAndInactive(observation, sampledAt: battery.timestamp)
            && (state.observedTime.map { battery.timestamp >= $0 } ?? true)
        guard isExpiredAndInactive || command.matches(observation) else {
            return evaluation.markUncertain(command.id)
        }

        evaluation.state.pending = nil
        evaluation.state.outcomeUncertain = false
        evaluation.state.replyDeadline = nil
        evaluation.state.retryNotBefore = nil
        evaluation.state.stopAfterStart = nil
        if isExpiredAndInactive {
            if case .holdCharging = command.action { evaluation.state.hold = nil }
            evaluation.state.observedTime = battery.timestamp
            evaluation.events.append(.expiredLeaseCleared(command.id))
            return evaluation.transition
        }
        evaluation.events.append(.commandConfirmed(command.id))
        switch command.action {
        case .startTopUp(let baseline, let expiresAt):
            evaluation.state.topUp = TopUp(owner: command.id, baseline: baseline, expiresAt: expiresAt,
                                            endReason: state.stopAfterStart)
        case .endTopUp:
            if let reason = state.topUp?.endReason { evaluation.events.append(.topUpFinished(reason)) }
            evaluation.state.topUp = nil
        case .holdCharging(let expiresAt, _):
            evaluation.state.hold = Hold(owner: command.id, expiresAt: expiresAt)
        case .releaseCharging:
            evaluation.state.hold = nil
        }
        return evaluation.transition
    }

    private static func freshBattery(_ observation: Observation, now: Date) -> BatterySnapshot? {
        guard let battery = observation.battery,
              (0...120).contains(now.timeIntervalSince(battery.timestamp)) else { return nil }
        return battery
    }
}

private extension ChargeAutomation.Command {
    func leaseExpiredAndInactive(_ observation: ChargeAutomation.Observation, sampledAt: Date) -> Bool {
        switch action {
        case .startTopUp(let baseline, let expiry):
            return sampledAt >= expiry && observation.topUp == .inactive(configuredLimit: baseline)
        case .holdCharging(let expiry, _):
            return sampledAt >= expiry && observation.inhibit == .released
        case .endTopUp, .releaseCharging:
            return false
        }
    }

    func matches(_ observation: ChargeAutomation.Observation) -> Bool {
        switch action {
        case .startTopUp(let baseline, _): return observation.topUp == .active(configuredLimit: baseline, owner: id)
        case .endTopUp(let baseline, _): return observation.topUp == .inactive(configuredLimit: baseline)
        case .holdCharging: return observation.inhibit == .held(owner: id)
        case .releaseCharging: return observation.inhibit == .released
        }
    }
}

private extension ChargeAutomation {
    struct Evaluation {
        var state: State
        var events: [Event] = []
        var command: Command?

        var transition: Transition { Transition(state: state, events: events, command: command) }

        mutating func refuse(_ reason: Refusal) -> Transition {
            events.append(.refused(reason))
            return transition
        }

        mutating func markUncertain(_ id: Command.ID) -> Transition {
            state.outcomeUncertain = true
            events.append(.commandUncertain(id))
            return transition
        }

        mutating func propose(_ action: Action, now: Date) -> Transition {
            if let deadline = state.retryNotBefore, now < deadline { return refuse(.coolingDown) }
            guard state.commandSequence < UInt64.max else { return refuse(.commandLimitReached) }
            state.commandSequence += 1
            let id = Command.ID(namespace: state.namespace, sequence: state.commandSequence)
            let proposal = Command(id: id, action: action, issuedAt: now)
            state.pending = proposal
            state.replyDeadline = now.addingTimeInterval(30)
            command = proposal
            events.append(.commandProposed(proposal))
            return transition
        }

        mutating func recordDeparture(_ occurrence: DepartureSchedule.Occurrence) {
            state.completedDepartures[occurrence.scheduleID] = occurrence.departure
            state.attemptedDepartures?.removeValue(forKey: occurrence.scheduleID)
        }

        mutating func discardExpiredDepartureRecords(at now: Date) {
            // The calendar only considers today, yesterday and tomorrow in the saved zone.
            // Keep a wider window than that lookup even across calendar transitions.
            let cutoff = now.addingTimeInterval(-7 * 24 * 60 * 60)
            state.completedDepartures = state.completedDepartures.filter { $0.value >= cutoff }
            state.attemptedDepartures = state.attemptedDepartures?.filter { $0.value >= cutoff }
        }

        mutating func endTopUp(_ reason: EndReason) {
            guard var active = state.topUp, active.endReason == nil else { return }
            active.endReason = reason
            state.topUp = active
            events.append(.topUpEnding(reason))
        }

        mutating func startTopUp(battery: BatterySnapshot, readback: TopUpReadback, baseline: Int,
                                 departure: DepartureSchedule.Occurrence?, now: Date) -> Transition {
            if battery.percent == 100 {
                if let departure = departure {
                    recordDeparture(departure)
                    events.append(.departureSatisfied(departure))
                    return transition
                }
                return refuse(.alreadyFull)
            }
            guard readback != .unknown else { return refuse(.readbackUnavailable) }
            guard readback == .inactive(configuredLimit: baseline) else { return refuse(.externalChange) }
            _ = propose(.startTopUp(baseline: baseline, expiresAt: departure?.departure ?? now.addingTimeInterval(6 * 3600)),
                        now: now)
            if command != nil, let departure {
                if state.attemptedDepartures == nil { state.attemptedDepartures = [:] }
                state.attemptedDepartures?[departure.scheduleID] = departure.departure
            }
            return transition
        }

        mutating func updateHoldRules(policy: ChargePolicy, percent: Int, temperature: Double?) {
            let sameBand = state.bandUpper == policy.upperLimit && state.bandLower == policy.lowerLimit
            state.holdingInBand = policy.lowerLimit.map { lower in
                percent >= policy.upperLimit || (sameBand && state.holdingInBand && percent > lower)
            } ?? false
            state.bandUpper = policy.upperLimit
            state.bandLower = policy.lowerLimit

            if let threshold = policy.heatPauseCelsius, let temperature = temperature {
                let sameThreshold = state.thermalThreshold == threshold
                state.thermallyPaused = temperature >= threshold ||
                    (sameThreshold && state.thermallyPaused && temperature > threshold - 2)
            } else {
                state.thermallyPaused = false
            }
            state.thermalThreshold = policy.heatPauseCelsius
        }

        mutating func applyHold(wanted: Bool, configured: Bool, capability: Bool,
                                readback: InhibitReadback, now: Date) -> Transition {
            guard configured || state.hold != nil else { return transition }
            guard capability else { return refuse(.chargeInhibitUnavailable) }
            if let hold = state.hold {
                switch readback {
                case .unknown: return refuse(.readbackUnavailable)
                case .released: state.hold = nil
                case .held(let owner) where owner == hold.owner:
                    if !wanted || now >= hold.expiresAt { return propose(.releaseCharging(owner: hold.owner), now: now) }
                    if hold.expiresAt.timeIntervalSince(now) > 30 { return transition }
                    return propose(.holdCharging(expiresAt: now.addingTimeInterval(120), replacing: hold.owner), now: now)
                case .held:
                    state.hold = nil
                    return refuse(.externalChange)
                }
            }
            guard wanted else { return transition }
            guard readback != .unknown else { return refuse(.readbackUnavailable) }
            guard readback == .released else { return refuse(.externalChange) }
            return propose(.holdCharging(expiresAt: now.addingTimeInterval(120), replacing: nil), now: now)
        }
    }
}
