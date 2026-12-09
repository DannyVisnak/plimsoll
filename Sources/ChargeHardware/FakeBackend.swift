public protocol ChargeBackend {
    var name: String { get }
    func currentLimit() throws -> Int?
    func setLimit(_ percent: Int) throws
    func restore() throws
}

public final class FakeBackend: ChargeBackend {
    public enum Operation: Hashable {
        case currentLimit
        case setLimit
        case restore
    }

    public enum Call: Equatable {
        case currentLimit
        case setLimit(Int)
        case restore
    }

    public enum Failure: Error, Equatable {
        case requested(Operation)
    }

    public let name = "FakeBackend"
    public var failingOperations: Set<Operation> = []
    public private(set) var calls: [Call] = []

    private let initialLimit: Int?
    private var limit: Int?

    public init(initialLimit: Int? = nil) {
        self.initialLimit = initialLimit
        limit = initialLimit
    }

    public func currentLimit() throws -> Int? {
        calls.append(.currentLimit)
        try checkFailure(.currentLimit)
        return limit
    }

    public func setLimit(_ percent: Int) throws {
        calls.append(.setLimit(percent))
        try checkFailure(.setLimit)
        limit = percent
    }

    public func restore() throws {
        calls.append(.restore)
        try checkFailure(.restore)
        limit = initialLimit
    }

    private func checkFailure(_ operation: Operation) throws {
        if failingOperations.contains(operation) {
            throw Failure.requested(operation)
        }
    }
}
