import ChargeLab
import Foundation
import XCTest
@testable import plimsoll

final class NativeLimitTests: XCTestCase {
    func testHostMustMatchThePhysicalMachineAndBuild() {
        XCTAssertTrue(NativeLimitPolicy.supportedHost(model: "Mac16,13", version: "27.0", build: "26A428", virtual: false))
        XCTAssertFalse(NativeLimitPolicy.supportedHost(model: "Mac16,13", version: "27.0", build: "26A429", virtual: false))
        XCTAssertFalse(NativeLimitPolicy.supportedHost(model: "Mac16,13", version: "27.0", build: "26A428", virtual: nil))
        XCTAssertFalse(NativeLimitPolicy.supportedHost(model: "Mac16,13", version: "27.0", build: "26A428", virtual: true))
        XCTAssertFalse(NativeLimitPolicy.supportedHost(model: "MacBookAir10,1", version: "27.0", build: "26A428", virtual: false))
    }

    func testReadbackRequiresMatchingActiveRowsForEachCappedLimit() {
        for limit in [80, 85, 90, 95] {
            XCTAssertEqual(corroborated(limit, .entries([limit, limit])), limit)
            XCTAssertNil(corroborated(limit, .entries([limit, nil])))
            XCTAssertNil(corroborated(limit, .noLimit))
        }
        XCTAssertNil(corroborated(90, .entries([90, 80])))
        XCTAssertNil(corroborated(90, .entries([nil, 90])))
        XCTAssertNil(corroborated(90, .unreadable))
        XCTAssertEqual(corroborated(85, .entries([85])), 85)
        XCTAssertEqual(corroborated(100, .noLimit, raw: 3), 100)
        XCTAssertNil(corroborated(100, .noLimit))
    }

    func testAdvertisedLimitsMatchTheProductionWriteAllowList() {
        let limits = [80, 85, 90, 95]
        XCTAssertEqual(NativeLimitPolicy.limits, limits)
        XCTAssertEqual(NativeLimitStatus(.ready).settableLimits, limits)
        XCTAssertTrue(NativeLimitStatus(.unsupported).settableLimits.isEmpty)
        XCTAssertTrue(NativeLimitStatus(.unplugged).settableLimits.isEmpty)
    }

    func testEveryCappedLimitCanBeAnOriginalOrASupportedTarget() {
        let limits = [80, 85, 90, 95]
        for original in limits {
            XCTAssertEqual(NativeLimitPolicy.planSet(original, current: original, record: nil), .unchanged)
            for target in limits where target != original {
                guard case .write(let pending) = NativeLimitPolicy.planSet(target, current: original, record: nil) else {
                    return XCTFail("Expected a transaction for \(original)% to \(target)%")
                }
                XCTAssertEqual(pending, NativeLimitRecord(original: original, owned: nil, pending: target))
                XCTAssertTrue(pending.isValid)
                XCTAssertEqual(NativeLimitPolicy.planRestore(current: target, record: pending), .refuse(.recoveryRequired))
                guard let confirmed = pending.confirming(target) else {
                    return XCTFail("Expected a confirmed transaction for \(original)% to \(target)%")
                }
                XCTAssertTrue(confirmed.isValid)
                XCTAssertEqual(NativeLimitPolicy.planRestore(current: target, record: confirmed), .write(original))
                XCTAssertEqual(NativeLimitPolicy.planRestore(current: original, record: confirmed), .clear)
            }
        }
    }

    func testChangingBetweenNewCapsPreservesOriginalAndRefusesAnExternalChange() {
        let owned = NativeLimitRecord(original: 80, owned: 85, pending: nil)
        let pending = NativeLimitRecord(original: 80, owned: 85, pending: 95)
        XCTAssertEqual(NativeLimitPolicy.planSet(95, current: 85, record: owned), .write(pending))
        XCTAssertTrue(pending.isValid)
        XCTAssertEqual(NativeLimitPolicy.planRestore(current: 85, record: pending), .write(80))
        XCTAssertEqual(NativeLimitPolicy.planRestore(current: 95, record: pending), .refuse(.recoveryRequired))
        XCTAssertEqual(NativeLimitPolicy.planRestore(current: 90, record: pending), .refuse(.externalChange))
        XCTAssertEqual(pending.confirming(95), NativeLimitRecord(original: 80, owned: 95, pending: nil))
    }

    func testOneHundredAndOtherUnverifiedValuesStayOutsideProductionWrites() {
        for invalid in [79, 81, 89, 99, 100, 101] {
            XCTAssertEqual(NativeLimitPolicy.planSet(invalid, current: 85, record: nil), .refuse(.invalidLimit))
            XCTAssertFalse(NativeLimitRecord(original: invalid, owned: 85, pending: nil).isValid)
            XCTAssertFalse(NativeLimitRecord(original: 85, owned: invalid, pending: nil).isValid)
            XCTAssertFalse(NativeLimitRecord(original: 85, owned: nil, pending: invalid).isValid)
        }
        XCTAssertEqual(NativeLimitPolicy.planSet(85, current: 100, record: nil), .refuse(.unavailable))
    }

    func testSetCannotOverwriteAnUnknownOrExternalChange() {
        let pending = NativeLimitRecord(original: 80, owned: nil, pending: 90)
        XCTAssertEqual(NativeLimitPolicy.planSet(80, current: 90, record: pending), .refuse(.recoveryRequired))
        let owned = NativeLimitRecord(original: 80, owned: 90, pending: nil)
        XCTAssertEqual(NativeLimitPolicy.planSet(90, current: 80, record: owned), .refuse(.externalChange))
        XCTAssertEqual(NativeLimitPolicy.planSet(90, current: nil, record: owned), .refuse(.unavailable))
        XCTAssertEqual(NativeLimitPolicy.planSet(100, current: 80, record: nil), .refuse(.invalidLimit))
    }

    func testSetCapturesOriginalAndPreservesItOnSubsequentWrites() {
        XCTAssertEqual(NativeLimitPolicy.planSet(80, current: 80, record: nil), .unchanged)
        XCTAssertEqual(NativeLimitPolicy.planSet(90, current: 80, record: nil),
                       .write(NativeLimitRecord(original: 80, owned: nil, pending: 90)))
        let owned = NativeLimitRecord(original: 80, owned: 90, pending: nil)
        XCTAssertEqual(NativeLimitPolicy.planSet(90, current: 90, record: owned), .unchanged)
        XCTAssertEqual(NativeLimitPolicy.planSet(80, current: 90, record: owned),
                       .write(NativeLimitRecord(original: 80, owned: 90, pending: 80)))
    }

    func testRestoreClearsVerifiedOriginalAndOnlyWritesOverTheConfirmedValue() {
        let owned = NativeLimitRecord(original: 80, owned: 90, pending: nil)
        let pending = NativeLimitRecord(original: 80, owned: nil, pending: 90)
        XCTAssertEqual(NativeLimitPolicy.planRestore(current: 80, record: owned), .clear)
        XCTAssertEqual(NativeLimitPolicy.planRestore(current: 80, record: pending), .clear)
        XCTAssertEqual(NativeLimitPolicy.planRestore(current: 90, record: owned), .write(80))
        XCTAssertEqual(NativeLimitPolicy.planRestore(current: 90, record: pending), .refuse(.recoveryRequired))
        XCTAssertEqual(NativeLimitPolicy.planRestore(current: nil, record: owned), .refuse(.unavailable))
        XCTAssertEqual(NativeLimitPolicy.planRestore(current: 80, record: nil), .refuse(.noRecord))
        XCTAssertEqual(NativeLimitPolicy.planRestore(current: 85, record: owned), .refuse(.externalChange))
        XCTAssertEqual(NativeLimitPolicy.planRestore(current: 100, record: owned), .refuse(.externalChange))
    }

    func testJournalNeverTreatsAnUnconfirmedSetterAsOwned() {
        let pending = NativeLimitRecord(original: 80, owned: nil, pending: 90)
        XCTAssertEqual(pending.confirming(90), NativeLimitRecord(original: 80, owned: 90, pending: nil))
        XCTAssertNil(pending.confirming(80))
        XCTAssertFalse(NativeLimitRecord(original: 100, owned: 90, pending: nil).isValid)
        XCTAssertFalse(NativeLimitRecord(original: 80, owned: 80, pending: nil).isValid)
        XCTAssertFalse(NativeLimitRecord(original: 80, owned: nil, pending: nil).isValid)
    }

    func testJournalReopensPendingWriteAndSerializesOperations() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertNil(try NativeLimitJournal(at: directory, create: false, machineBinding: "test-device"))
        let first = try XCTUnwrap(NativeLimitJournal(at: directory, create: true, machineBinding: "test-device"))
        let later = try XCTUnwrap(NativeLimitJournal(at: directory, create: false, machineBinding: "test-device"))
        let pending = NativeLimitRecord(original: 80, owned: nil, pending: 90)

        try first.withLock(create: true) {
            try first.save(pending)
            XCTAssertThrowsError(try later.withLock(create: false) { try later.read() }) { error in
                guard let failure = error as? NativeLimitJournal.Failure, case .busy = failure else {
                    return XCTFail("Expected the transaction lock to be busy, got \(error)")
                }
            }
        }
        try later.withLock(create: false) {
            XCTAssertEqual(try later.read()?.record, pending)
            let confirmed = try XCTUnwrap(pending.confirming(90))
            try later.save(confirmed)
            XCTAssertEqual(try later.read()?.record, confirmed)
            try later.clear()
            XCTAssertNil(try later.read())
        }
    }

    func testJournalRejectsMissingOrMigratedBindingAndRetainsRecord() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = try XCTUnwrap(NativeLimitJournal(at: folder, create: true, machineBinding: "device-a"))
        let pending = NativeLimitRecord(original: 80, owned: nil, pending: 90)
        try original.withLock(create: true) { try original.save(pending) }

        for binding in [nil, "device-b"] {
            let migrated = try XCTUnwrap(NativeLimitJournal(at: folder, create: false, machineBinding: binding))
            XCTAssertThrowsError(try migrated.read())
            XCTAssertThrowsError(try migrated.save(pending))
            XCTAssertThrowsError(try migrated.clear())
        }
        XCTAssertEqual(try original.read()?.record, pending)
    }

    func testLegacyRecordWithoutDeviceBindingIsNeverAdoptedOrRemoved() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = try XCTUnwrap(NativeLimitJournal(at: folder, create: true, machineBinding: "device-a"))
        let path = folder.appendingPathComponent("charge-limit.json")
        let pending = NativeLimitRecord(original: 80, owned: nil, pending: 90)
        let legacy = try JSONEncoder().encode(pending)
        try legacy.write(to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)

        try journal.withLock(create: true) {
            XCTAssertThrowsError(try journal.read())
            XCTAssertThrowsError(try journal.save(pending))
            XCTAssertThrowsError(try journal.clear())
            XCTAssertEqual(try Data(contentsOf: path), legacy)
        }
    }

    func testExpectedRevisionCannotMatchAfterJournalWasReplaced() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = try XCTUnwrap(NativeLimitJournal(at: folder, create: true, machineBinding: "device-a"))
        let pending = NativeLimitRecord(original: 80, owned: nil, pending: 90)
        try journal.withLock(create: true) {
            try journal.save(pending)
            let first = try XCTUnwrap(journal.read())
            XCTAssertTrue(NativeLimitJournal.matches(first.revision, stored: try journal.read()))
            try journal.save(pending)
            let second = try XCTUnwrap(journal.read())
            XCTAssertNotEqual(first.revision, second.revision)
            XCTAssertFalse(NativeLimitJournal.matches(first.revision, stored: second))
            XCTAssertFalse(NativeLimitJournal.matches(first.revision, stored: nil))
            XCTAssertTrue(NativeLimitJournal.matches(nil, stored: second))
        }
    }

    func testMachineLockSerializesSeparateOpensAndDetectsReplacement() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("shared.lock")
        try NativeLimitMachineLock.withLock(at: path) { first in
            try first.validate()
            XCTAssertThrowsError(try NativeLimitMachineLock.withLock(at: path) { _ in }) { error in
                XCTAssertEqual(error as? NativeLimitResult, .busy)
            }
            try FileManager.default.removeItem(at: path)
            try NativeLimitMachineLock.withLock(at: path) { replacement in
                try replacement.validate()
                XCTAssertThrowsError(try first.validate())
            }
        }
        try NativeLimitMachineLock.withLock(at: path) { try $0.validate() }
    }

    func testConsoleAuthorityRequiresTheNonRootForegroundUID() {
        XCTAssertTrue(NativeLimitIdentity.matchesConsole(real: 501, effective: 501, console: 501))
        XCTAssertFalse(NativeLimitIdentity.matchesConsole(real: 501, effective: 501, console: 502))
        XCTAssertFalse(NativeLimitIdentity.matchesConsole(real: 501, effective: 501, console: nil))
        XCTAssertFalse(NativeLimitIdentity.matchesConsole(real: 501, effective: 502, console: 502))
        XCTAssertFalse(NativeLimitIdentity.matchesConsole(real: 0, effective: 0, console: 0))
    }

    private func corroborated(_ limit: Int, _ pmset: MCLPMSet, raw: UInt64 = 1) -> Int? {
        NativeLimitPolicy.corroboratedLimit(raw: raw, supported: true, limit: limit, pmset: pmset)
    }
}
