import Foundation

public struct ChargePolicy: Codable, Equatable {
    public enum ValidationError: Error, Equatable {
        case upperLimitOutOfRange
        case lowerLimitOutOfRange
        case lowerLimitNotBelowUpper
        case heatPauseOutOfRange
    }

    public let upperLimit: Int
    public let lowerLimit: Int?
    public let heatPauseCelsius: Double?
    public let fullOnceRequested: Bool

    public init(
        upperLimit: Int,
        lowerLimit: Int? = nil,
        heatPauseCelsius: Double? = nil,
        fullOnceRequested: Bool = false
    ) {
        self.upperLimit = upperLimit
        self.lowerLimit = lowerLimit.map { (limit: Int) -> Int in
            min(max(0, upperLimit), max(0, limit))
        }
        self.heatPauseCelsius = heatPauseCelsius
        self.fullOnceRequested = fullOnceRequested
    }

    public func validate() throws {
        guard (50...100).contains(upperLimit) else {
            throw ValidationError.upperLimitOutOfRange
        }
        if let lowerLimit = lowerLimit {
            if lowerLimit < 0 { throw ValidationError.lowerLimitOutOfRange }
            if lowerLimit >= upperLimit { throw ValidationError.lowerLimitNotBelowUpper }
        }
        if let heatPauseCelsius = heatPauseCelsius, !(30.0...50.0).contains(heatPauseCelsius) {
            throw ValidationError.heatPauseOutOfRange
        }
    }
}

public enum ChargeDecision: Equatable {
    case allowCharging
    case holdAtLimit
    /// The caller must release control when telemetry is unknown.
    case unknown(reason: String)
}

public enum PolicyEngine {
    public static func decide(
        snapshot: BatterySnapshot, policy: ChargePolicy, previous: ChargeDecision?
    ) -> ChargeDecision {
        decide(snapshot: snapshot, policy: policy, previous: previous, now: Date())
    }

    static func decide(
        snapshot: BatterySnapshot, policy: ChargePolicy, previous: ChargeDecision?, now: Date
    ) -> ChargeDecision {
        if now.timeIntervalSince(snapshot.timestamp) > 120 {
            return .unknown(reason: "stale telemetry")
        }
        let wasHolding = previous == .holdAtLimit
        if let threshold = policy.heatPauseCelsius, let temperature = snapshot.temperatureCelsius {
            if temperature >= threshold || (wasHolding && temperature > threshold - 2) {
                return .holdAtLimit
            }
        }
        if policy.fullOnceRequested {
            return snapshot.percent < 100 ? .allowCharging : .holdAtLimit
        }
        if snapshot.percent >= policy.upperLimit {
            return .holdAtLimit
        }

        if let lowerLimit = policy.lowerLimit, wasHolding, snapshot.percent > lowerLimit {
            return .holdAtLimit
        }
        return .allowCharging
    }
}
