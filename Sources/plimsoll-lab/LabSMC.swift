import ChargePowerUI
import ChargeHardware
import ChargeLab
import Darwin
import Foundation
import IOKit

final class LabSMC: SMCBackend {
    private let reader: SMCReader
    private var writer: SMCWriteConnection?

    init() throws {
        do {
            reader = try SMCReader()
        } catch {
            throw LabFailure("Could not open AppleSMC for reading: \(error)")
        }
    }

    func read(_ key: SMCKey) throws -> SMCKeyReading? {
        let metadata: SMCReader.KeyInfo
        do {
            metadata = try reader.readKeyInfo(key.rawValue)
        } catch SMCReader.Failure.keyResult(.readKeyInfo, 0x84) {
            return nil
        } catch SMCReader.Failure.ioKit(.readKeyInfo, let code)
            where [0xe000_02c0, 0xe000_02f0].contains(UInt32(bitPattern: code)) {
            return nil
        } catch {
            throw LabFailure("\(key.rawValue) metadata read failed: \(error)")
        }

        do {
            let bytes = try reader.readKeyBytes(key.rawValue, info: metadata)
            return SMCKeyReading(size: metadata.size, type: metadata.type, bytes: bytes)
        } catch {
            return SMCKeyReading(size: metadata.size, type: metadata.type, bytes: nil,
                                 readError: String(describing: error))
        }
    }

    func prepareToWrite() throws {
        guard geteuid() == 0 else { throw LabFailure("SMC writes require effective uid 0.") }
        if writer == nil {
            do {
                writer = try SMCWriteConnection()
            } catch {
                throw LabFailure("Could not open AppleSMC for writing: \(error)")
            }
        }
    }

    func write(_ key: SMCKey, value: SMCByte) throws {
        try prepareToWrite()
        guard let writer = writer else { throw LabFailure("AppleSMC write connection is unavailable.") }
        try writer.write(key, value: value)
    }
}

private final class SMCWriteConnection {
    private let connection: io_connect_t
    private static let packetLength = 80
    private static let structMethod: UInt32 = 2
    private static let writeCommand: UInt8 = 6

    init() throws {
        guard let matching = IOServiceMatching("AppleSMC") else {
            throw SMCReader.Failure.serviceUnavailable
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { throw SMCReader.Failure.serviceUnavailable }
        defer { _ = IOObjectRelease(service) }

        var handle: io_connect_t = 0
        let result = IOServiceOpen(service, mach_task_self_, 0, &handle)
        guard result == KERN_SUCCESS else { throw SMCReader.Failure.ioKit(operation: .open, code: result) }
        connection = handle
    }

    deinit {
        _ = IOServiceClose(connection)
    }

    func write(_ key: SMCKey, value: SMCByte) throws {
        let size: UInt32 = 1
        guard (key == .ch0b || key == .ch0c), size == 1, value == .release || value == .inhibit else {
            throw SMCHoldError.invalidWrite
        }
        let keyCode: UInt32
        switch key {
        case .ch0b: keyCode = 0x4348_3042
        case .ch0c: keyCode = 0x4348_3043
        }

        // Match ChargeHardware's 80-byte SMCPacket layout and byte order.
        var request = [UInt8](repeating: 0, count: Self.packetLength)
        request[0] = UInt8(truncatingIfNeeded: keyCode)
        request[1] = UInt8(truncatingIfNeeded: keyCode >> 8)
        request[2] = UInt8(truncatingIfNeeded: keyCode >> 16)
        request[3] = UInt8(truncatingIfNeeded: keyCode >> 24)
        request[28] = UInt8(size)
        request[42] = Self.writeCommand
        request[48] = value.rawValue
        var response = [UInt8](repeating: 0, count: Self.packetLength)
        var responseSize = response.count
        let status = request.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
            response.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
                IOConnectCallStructMethod(
                    connection, Self.structMethod, input.baseAddress, input.count, output.baseAddress, &responseSize
                )
            }
        }

        guard status == KERN_SUCCESS else { throw LabFailure("AppleSMC write failed with IOKit status \(status).") }
        guard responseSize == Self.packetLength else {
            throw LabFailure("AppleSMC write returned an unexpected response length of \(responseSize) bytes.")
        }
        guard response[40] == 0 else {
            throw LabFailure("AppleSMC rejected the write with result 0x\(smcHex([response[40]])).")
        }
    }
}
