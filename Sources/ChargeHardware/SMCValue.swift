import Foundation

enum FourCC {
    enum Failure: Error {
        case invalidFourCC
    }

    static func encode(_ string: String) throws -> UInt32 {
        let bytes = string.utf8
        guard bytes.count == 4, bytes.allSatisfy({ (0x20...0x7e).contains($0) }) else {
            throw Failure.invalidFourCC
        }
        return bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    static func decode(_ value: UInt32) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

enum SMCValue: Equatable {
    enum DecodingError: Error, Equatable {
        case wrongLength(expected: Int, actual: Int)
        case unsupportedType(String)
    }

    case unsigned(UInt32)
    case flag(Bool)
    case float(Float)
    case hex(String)

    static func decode(_ bytes: [UInt8], type: String) throws -> SMCValue {
        switch type {
        case "ui8", "ui8 ":
            try requireLength(1, for: bytes)
            return .unsigned(UInt32(bytes[0]))
        case "ui16":
            try requireLength(2, for: bytes)
            return .unsigned(bigEndianInteger(bytes))
        case "ui32":
            try requireLength(4, for: bytes)
            return .unsigned(bigEndianInteger(bytes))
        case "flag":
            try requireLength(1, for: bytes)
            return .flag(bytes[0] != 0)
        case "flt", "flt ":
            try requireLength(4, for: bytes)
            // VERIFY-ON-MAC: Confirm little-endian Float payloads on Apple silicon.
            return .float(Float(bitPattern: bigEndianInteger(Array(bytes.reversed()))))
        case "hex_":
            return .hex(hexString(bytes))
        default:
            throw DecodingError.unsupportedType(type)
        }
    }

    static func hexString(_ bytes: [UInt8]) -> String {
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0f)]] }, as: UTF8.self)
    }

    private static func requireLength(_ length: Int, for bytes: [UInt8]) throws {
        guard bytes.count == length else {
            throw DecodingError.wrongLength(expected: length, actual: bytes.count)
        }
    }

    private static func bigEndianInteger(_ bytes: [UInt8]) -> UInt32 {
        bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }
}
