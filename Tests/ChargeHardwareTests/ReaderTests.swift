import ChargeCore
import Foundation
import XCTest
@testable import ChargeHardware

final class ReaderTests: XCTestCase {
    func testFakeRecordsCallsAndRestoresItsInitialLimit() throws {
        let fake = FakeBackend(initialLimit: 85)
        let backend: ChargeBackend = fake
        XCTAssertEqual(backend.name, "FakeBackend")
        XCTAssertEqual(try backend.currentLimit(), 85)
        try backend.setLimit(75)
        XCTAssertEqual(try backend.currentLimit(), 75)
        try backend.restore()
        XCTAssertEqual(try backend.currentLimit(), 85)
        XCTAssertEqual(fake.calls, [.currentLimit, .setLimit(75), .currentLimit, .restore, .currentLimit])
    }

    func testFakeCanFailEachCallWithoutChangingTheLimit() throws {
        let fake = FakeBackend()
        fake.failingOperations = [.currentLimit, .setLimit, .restore]
        XCTAssertThrowsError(try fake.currentLimit()) { error in
            XCTAssertEqual(error as? FakeBackend.Failure, .requested(.currentLimit))
        }
        XCTAssertThrowsError(try fake.setLimit(70)) { error in
            XCTAssertEqual(error as? FakeBackend.Failure, .requested(.setLimit))
        }
        XCTAssertThrowsError(try fake.restore()) { error in
            XCTAssertEqual(error as? FakeBackend.Failure, .requested(.restore))
        }
        XCTAssertEqual(fake.calls, [.currentLimit, .setLimit(70), .restore])
        fake.failingOperations = []
        XCTAssertNil(try fake.currentLimit())

        try fake.setLimit(75)
        fake.failingOperations = [.restore]
        XCTAssertThrowsError(try fake.restore())
        XCTAssertEqual(try fake.currentLimit(), 75)
        fake.failingOperations = []
        try fake.restore()
        XCTAssertNil(try fake.currentLimit())
    }

    func testFourCCPreservesCaseAndPadding() throws {
        XCTAssertEqual(try FourCC.encode("CH0B"), 0x4348_3042)
        XCTAssertEqual(FourCC.decode(0x6266_4430), "bfD0")
        XCTAssertEqual(FourCC.decode(try FourCC.encode("ui8 ")), "ui8 ")
        XCTAssertThrowsError(try FourCC.encode("abc"))
        XCTAssertThrowsError(try FourCC.encode("abcde"))
        XCTAssertThrowsError(try FourCC.encode("üab"))
    }

    func testDecodesSMCUnsignedIntegersWithBigEndianByteOrder() throws {
        XCTAssertEqual(try SMCValue.decode([0xff], type: "ui8 "), .unsigned(255))
        XCTAssertEqual(try SMCValue.decode([0x12, 0x34], type: "ui16"), .unsigned(0x1234))
        XCTAssertEqual(try SMCValue.decode([0xff, 0x12, 0x34, 0x56], type: "ui32"), .unsigned(0xff12_3456))
    }

    func testDecodesFlagFloatAndHex() throws {
        XCTAssertEqual(try SMCValue.decode([0], type: "flag"), .flag(false))
        XCTAssertEqual(try SMCValue.decode([1], type: "flag"), .flag(true))
        XCTAssertEqual(try SMCValue.decode([0xff], type: "flag"), .flag(true))
        XCTAssertEqual(try SMCValue.decode([0, 0, 0xc0, 0x3f], type: "flt "), .float(1.5))
        XCTAssertEqual(try SMCValue.decode([0, 0, 0x18, 0xc1], type: "flt"), .float(-9.5))
        XCTAssertEqual(try SMCValue.decode([0, 0x0f, 0xab, 0xff], type: "hex_"), .hex("000fabff"))
        XCTAssertEqual(try SMCValue.decode([], type: "hex_"), .hex(""))
    }

    func testDecoderRejectsWrongSizesAndUnsupportedTypes() {
        for (type, size) in [("ui8", 1), ("ui16", 2), ("ui32", 4), ("flag", 1), ("flt", 4)] {
            let bytes = [UInt8](repeating: 0, count: size + 1)
            XCTAssertThrowsError(try SMCValue.decode(bytes, type: type)) { error in
                XCTAssertEqual(error as? SMCValue.DecodingError, .wrongLength(expected: size, actual: size + 1))
            }
        }
        XCTAssertThrowsError(try SMCValue.decode([0], type: "sp78")) { error in
            XCTAssertEqual(error as? SMCValue.DecodingError, .unsupportedType("sp78"))
        }
    }

    func testSMCReadPacketParsesMetadataAndReturnsOriginalBytes() throws {
        let infoRequest = SMCPacket.infoRequest(key: 0x4348_3042)
        XCTAssertEqual(infoRequest.count, 80)
        XCTAssertEqual(Array(infoRequest[0..<4]), [0x42, 0x30, 0x48, 0x43])
        XCTAssertEqual(infoRequest[42], 9)

        var response = [UInt8](repeating: 0, count: 80)
        response.replaceSubrange(28..<36, with: [4, 0, 0, 0, 0x32, 0x33, 0x69, 0x75])
        let info = SMCPacket.keyInfo(in: response)
        XCTAssertEqual(info, SMCReader.KeyInfo(size: 4, type: "ui32"))
        let readRequest = SMCPacket.bytesRequest(key: 0x4348_3042, size: info.size)
        XCTAssertEqual(Array(readRequest[28..<32]), [4, 0, 0, 0])
        XCTAssertEqual(readRequest[42], 5)

        response.replaceSubrange(48..<52, with: [0x12, 0x34, 0x56, 0x78])
        XCTAssertEqual(SMCPacket.keyBytes(in: response, count: 4), [0x12, 0x34, 0x56, 0x78])
        response[40] = 0x84
        XCTAssertThrowsError(try SMCPacket.validate(response, size: 80, operation: .readKeyInfo)) { error in
            XCTAssertEqual(error as? SMCReader.Failure, .keyResult(operation: .readKeyInfo, code: 0x84))
        }
        XCTAssertThrowsError(try SMCPacket.validate(response, size: 40, operation: .readKeyBytes)) { error in
            XCTAssertEqual(error as? SMCReader.Failure, .shortResponse(operation: .readKeyBytes, size: 40))
        }
    }

    func testBatterySnapshotUsesRegistryMeasurementsAndRelativeCapacity() throws {
        let timestamp = Date(timeIntervalSince1970: 123)
        let properties: [String: Any] = [
            "CurrentCapacity": 3_900, "MaxCapacity": 5_200, "DesignCapacity": 5_500,
            "CycleCount": 17, "Temperature": 3_125, "IsCharging": true, "ExternalConnected": true,
            "FullyCharged": false, "AdapterDetails": ["Watts": 67],
            "ChargerData": ["NotChargingReason": 0, "Other": 2], "BatterySerialNumber": "DEVICE"
        ]
        let snapshot = try XCTUnwrap(BatteryReader.snapshot(from: properties, timestamp: timestamp))
        XCTAssertEqual(snapshot, BatterySnapshot(
            percent: 75, isCharging: true, externalPowerConnected: true,
            temperatureCelsius: 31.25, cycleCount: 17, designCapacity: 5_500,
            adapterWatts: 67, timestamp: timestamp
        ))
        let raw = BatteryReader.selectedProperties(from: properties)
        XCTAssertEqual(Set(raw.keys), [
            "CurrentCapacity", "MaxCapacity", "DesignCapacity", "CycleCount", "Temperature",
            "IsCharging", "ExternalConnected", "FullyCharged", "AdapterDetails", "ChargerData"
        ])
        XCTAssertEqual(raw["ChargerData"] as? [String: Int], ["NotChargingReason": 0])
    }

    func testBatterySnapshotPrefersRawCapacityAndPreservesTheReportedMaximum() throws {
        let timestamp = Date(timeIntervalSince1970: 123)
        let properties: [String: Any] = [
            "CurrentCapacity": 80, "MaxCapacity": 100,
            "AppleRawCurrentCapacity": 3_900, "AppleRawMaxCapacity": 5_200
        ]
        let snapshot = try XCTUnwrap(BatteryReader.snapshot(from: properties, timestamp: timestamp))
        XCTAssertEqual(snapshot.percent, 75)
        XCTAssertEqual(snapshot.maxCapacity, 5_200)
        XCTAssertEqual(BatteryReader.selectedProperties(from: properties)["MaxCapacity"] as? Int, 100)

        let relativeOnly: [String: Any] = ["CurrentCapacity": 80, "MaxCapacity": 100, "AppleRawMaxCapacity": 5_200]
        XCTAssertEqual(BatteryReader.snapshot(from: relativeOnly, timestamp: timestamp)?.percent, 80)
        let absoluteCurrent: [String: Any] = [
            "CurrentCapacity": 3_900, "MaxCapacity": 100, "AppleRawMaxCapacity": 5_200
        ]
        XCTAssertEqual(BatteryReader.snapshot(from: absoluteCurrent, timestamp: timestamp)?.percent, 75)
    }

    func testBatterySnapshotToleratesAnAbsentServiceAndMissingKeys() throws {
        let timestamp = Date(timeIntervalSince1970: 123)
        XCTAssertNil(BatteryReader.snapshot(from: nil, timestamp: timestamp))
        XCTAssertNil(BatteryReader.snapshot(from: ["MaxCapacity": 100], timestamp: timestamp))
        XCTAssertNil(BatteryReader.snapshot(from: ["CurrentCapacity": 101], timestamp: timestamp))
        XCTAssertEqual(BatteryReader.selectedProperties(from: ["AdapterDetails": ["Name": "adapter"]]).count, 0)

        let snapshot = try XCTUnwrap(BatteryReader.snapshot(from: ["CurrentCapacity": 42], timestamp: timestamp))
        XCTAssertEqual(snapshot, BatterySnapshot(
            percent: 42, isCharging: false, externalPowerConnected: false, timestamp: timestamp
        ))
        XCTAssertEqual(BatteryReader.snapshot(from: [
            "CurrentCapacity": 100, "MaxCapacity": 0, "IsCharging": 1, "ExternalConnected": 0
        ], timestamp: timestamp)?.percent, 100)
    }
}
