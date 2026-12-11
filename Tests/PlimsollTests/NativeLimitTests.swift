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

    func testOnlyTheCorroboratedEmpiricalLimitsQualify() {
        XCTAssertEqual(NativeLimitPolicy.limits, [80, 90])
        XCTAssertEqual(corroborated(90, .entries([90, 90])), 90)
        XCTAssertNil(corroborated(90, .entries([90, 80])))
        XCTAssertNil(corroborated(90, .entries([nil, 90])))
        XCTAssertNil(corroborated(90, .unreadable))
        XCTAssertEqual(corroborated(85, .entries([85])), 85)
        XCTAssertEqual(corroborated(100, .noLimit, raw: 3), 100)
        XCTAssertNil(corroborated(100, .noLimit))
        XCTAssertEqual(NativeLimitPolicy.planSet(80, current: 85, record: nil), .refuse(.unavailable))
        XCTAssertEqual(NativeLimitPolicy.planSet(80, current: 100, record: nil), .refuse(.unavailable))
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
        XCTAssertNil(try NativeLimitJournal(at: directory, create: false))
        let first = try XCTUnwrap(NativeLimitJournal(at: directory, create: true))
        let later = try XCTUnwrap(NativeLimitJournal(at: directory, create: false))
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
            XCTAssertEqual(try later.read(), pending)
            let confirmed = try XCTUnwrap(pending.confirming(90))
            try later.save(confirmed)
            XCTAssertEqual(try later.read(), confirmed)
            try later.clear()
            XCTAssertNil(try later.read())
        }
    }

    private func corroborated(_ limit: Int, _ pmset: MCLPMSet, raw: UInt64 = 1) -> Int? {
        NativeLimitPolicy.corroboratedLimit(raw: raw, supported: true, limit: limit, pmset: pmset)
    }
}
