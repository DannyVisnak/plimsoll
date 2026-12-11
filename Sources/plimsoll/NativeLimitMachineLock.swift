import Foundation
import PlimsollPresentation

struct NativeLimitMachineLock {
    private let lock: ChargingMachineLock

    static func withLock<T>(at url: URL? = nil, _ operation: (Self) throws -> T) throws -> T {
        try mapLockFailure {
            try ChargingMachineLock.withLock(at: url) { lock in
                try operation(Self(lock: lock))
            }
        }
    }

    func validate() throws {
        try Self.mapLockFailure { try lock.validate() }
    }

    func requireAutomationIdle(from directory: URL = LocalChargingStore.defaultDirectory) throws {
        try validate()
        guard (try? LocalChargingStore.automationRequiresRecovery(from: directory)) == false else {
            throw NativeLimitResult.recoveryRequired
        }
    }

    private static func mapLockFailure<T>(_ operation: () throws -> T) throws -> T {
        do {
            return try operation()
        } catch ChargingMachineLock.Failure.busy {
            throw NativeLimitResult.busy
        } catch ChargingMachineLock.Failure.unavailable {
            throw NativeLimitResult.unavailable
        }
    }
}
