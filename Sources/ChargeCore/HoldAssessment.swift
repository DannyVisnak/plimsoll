public enum HoldAssessment: Equatable {
    public enum UnknownReason: String, Equatable {
        case batteryUnavailable
        case limitUnavailable
        case invalidPercent
        case invalidLimit
    }

    case noLimitSet
    case onBattery
    case chargingTowardLimit
    case holdingAtLimit
    case aboveLimitNotCharging
    case chargingPastLimit
    case belowHoldNotCharging
    case unknown(reason: UnknownReason)

    public static func assess(
        percent: Int?, limit: Int?, externalPower: Bool?, isCharging: Bool?
    ) -> HoldAssessment {
        guard let limit = limit, limit != 100 else { return .noLimitSet }
        guard (0...100).contains(limit) else { return .unknown(reason: .invalidLimit) }
        guard let percent = percent, let externalPower = externalPower, let isCharging = isCharging else {
            return .unknown(reason: .batteryUnavailable)
        }
        guard (0...100).contains(percent) else { return .unknown(reason: .invalidPercent) }
        guard externalPower else { return .onBattery }
        if percent > limit + 2 {
            return isCharging ? .chargingPastLimit : .aboveLimitNotCharging
        }
        if isCharging { return .chargingTowardLimit }
        return percent >= limit - 5 ? .holdingAtLimit : .belowHoldNotCharging
    }
}
