public enum MCLPMSet: Codable, Equatable {
    case noLimit
    // Keep an entry with no known SOC distinct from a list with no active entries.
    case entries([Int?])
    case unreadable

    public var effectiveLimit: Int? {
        guard case .entries(let values) = self else { return nil }
        return values.compactMap { $0 }.min()
    }
}

public struct MCLState: Codable, Equatable {
    public let supported: Bool
    public let enabled: Bool
    public let limit: Int?
    public let pmset: MCLPMSet

    public init(supported: Bool, enabled: Bool, limit: Int?, pmset: MCLPMSet) {
        self.supported = supported
        self.enabled = enabled
        self.limit = limit
        self.pmset = pmset
    }

    private enum CodingKeys: String, CodingKey { case supported, enabled, limit, pmset }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(supported, forKey: .supported)
        try fields.encode(enabled, forKey: .enabled)
        try fields.encode(limit, forKey: .limit)
        try fields.encode(pmset, forKey: .pmset)
    }

    public var isRecoverable: Bool {
        if !enabled { return matchesDisabled }
        guard let limit = limit else { return false }
        return matchesLimit(limit)
    }

    public var matchesDisabled: Bool {
        supported && !enabled && pmset == .noLimit
    }

    public func matchesLimit(_ percent: Int) -> Bool {
        guard supported, LabCommand.limitPercent.contains(percent), limit == percent else { return false }
        if percent == 100 {
            return pmset == .noLimit || pmset == .entries([100])
        }
        return enabled && pmset == .entries([percent])
    }
}
