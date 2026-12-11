import ChargeLab

struct NativeLimitRecord: Codable, Equatable {
    let original: Int
    let owned: Int?
    let pending: Int?

    var isValid: Bool {
        NativeLimitPolicy.limits.contains(original) &&
            (owned.map { NativeLimitPolicy.limits.contains($0) && $0 != original } ?? true) &&
            (pending.map { NativeLimitPolicy.limits.contains($0) && $0 != (owned ?? original) } ?? true) &&
            (owned != nil || pending != nil)
    }

    func confirming(_ limit: Int) -> NativeLimitRecord? {
        guard limit == pending, limit != original else { return nil }
        return NativeLimitRecord(original: original, owned: limit, pending: nil)
    }
}

enum NativeLimitResult: String, Codable, Error {
    case applied, restored, unchanged, noRecord, unsupported, unplugged, unavailable, busy
    case externalChange, recoveryRequired, notConfirmed, invalidLimit, conflict, revisionMismatch

    var exitStatus: Int32 {
        switch self {
        case .applied, .restored, .unchanged, .noRecord: return 0
        case .invalidLimit: return 2
        case .unsupported: return 3
        default: return 4
        }
    }
}

enum NativeLimitPolicy {
    enum SetPlan: Equatable {
        case refuse(NativeLimitResult)
        case unchanged
        case write(NativeLimitRecord)
    }

    enum RestorePlan: Equatable {
        case refuse(NativeLimitResult)
        case clear
        case write(Int)
    }

    static let limits = [80, 85, 90, 95]

    static func supportedHost(model: String?, version: String?, build: String?, virtual: Bool?) -> Bool {
        model == "Mac16,13" && version == "27.0" && build == "26A428" && virtual == false
    }

    static func corroboratedLimit(raw: UInt64, supported: Bool, limit: Int?, pmset: MCLPMSet) -> Int? {
        guard MCLState.enabledFromObservedRaw(raw, supported: supported, limit: limit, pmset: pmset) != nil else {
            return nil
        }
        return limit
    }

    static func planSet(_ target: Int, current: Int?, record: NativeLimitRecord?) -> SetPlan {
        guard limits.contains(target) else { return .refuse(.invalidLimit) }
        guard let current = current else { return .refuse(.unavailable) }
        if let record = record {
            guard record.pending == nil else { return .refuse(.recoveryRequired) }
            guard current == record.owned else { return .refuse(.externalChange) }
        }
        guard limits.contains(current) else { return .refuse(.unavailable) }
        guard current != target else { return .unchanged }
        return .write(NativeLimitRecord(original: record?.original ?? current, owned: record?.owned, pending: target))
    }

    static func planRestore(current: Int?, record: NativeLimitRecord?) -> RestorePlan {
        guard let record = record else { return .refuse(.noRecord) }
        guard let current = current else { return .refuse(.unavailable) }
        if current == record.original { return .clear }
        if current == record.owned { return .write(record.original) }
        return .refuse(current == record.pending ? .recoveryRequired : .externalChange)
    }
}
