import ChargeCore
import Darwin
import IOKit

public final class SMCReader {
    public struct KeyInfo: Equatable {
        public let size: UInt32
        public let type: String
    }

    public enum Operation: String {
        case open
        case readKeyInfo
        case readKeyBytes
    }

    public enum Failure: Error, Equatable {
        case serviceUnavailable
        case ioKit(operation: Operation, code: Int32)
        case keyResult(operation: Operation, code: UInt8)
        case invalidKey(String)
        case invalidSize(UInt32)
        case shortResponse(operation: Operation, size: Int)

        var routeStatus: RouteCandidate.Status {
            switch self {
            case .serviceUnavailable:
                return .notFound
            case .ioKit(_, let code):
                // IOReturn.h values, with the original signed Int32 preserved in the report.
                switch UInt32(bitPattern: code) {
                case 0xe000_02c0, 0xe000_02f0: return .notFound
                case 0xe000_02c1, 0xe000_02e2: return .notPrivileged
                default: return .error
                }
            case .keyResult(_, 0x84):
                return .notFound
            default:
                return .error
            }
        }

        var probeError: ProbeError {
            switch self {
            case .serviceUnavailable:
                return ProbeError(source: .probe, message: "AppleSMC service unavailable")
            case .ioKit(let operation, let code):
                return ProbeError(source: .ioKit, code: Int64(code), message: "IOKit \(operation.rawValue)")
            case .keyResult(let operation, let code):
                return ProbeError(source: .smc, code: Int64(code), message: "AppleSMC \(operation.rawValue)")
            case .invalidKey:
                return ProbeError(source: .probe, message: "Invalid four-character SMC key")
            case .invalidSize(let size):
                return ProbeError(source: .probe, message: "Unexpected key size of \(size) bytes")
            case .shortResponse(let operation, let size):
                return ProbeError(
                    source: .probe, message: "Short AppleSMC response for \(operation.rawValue) (\(size) bytes)"
                )
            }
        }
    }

    private let connection: io_connect_t

    public init() throws {
        guard let matching = IOServiceMatching("AppleSMC") else { throw Failure.serviceUnavailable }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { throw Failure.serviceUnavailable }
        defer { _ = IOObjectRelease(service) }

        // VERIFY-ON-MAC: Confirm the imported open signature, user-client type, and runner access.
        var handle: io_connect_t = 0
        let result = IOServiceOpen(service, mach_task_self_, 0, &handle)
        guard result == KERN_SUCCESS else { throw Failure.ioKit(operation: .open, code: result) }
        connection = handle
    }

    deinit {
        _ = IOServiceClose(connection)
    }

    public func readKeyInfo(_ key: String) throws -> KeyInfo {
        guard let keyCode = try? FourCC.encode(key) else { throw Failure.invalidKey(key) }
        let request = SMCPacket.infoRequest(key: keyCode)
        let response = try exchange(request, operation: .readKeyInfo)
        return SMCPacket.keyInfo(in: response)
    }

    public func readKeyBytes(_ key: String, info: KeyInfo) throws -> [UInt8] {
        guard let keyCode = try? FourCC.encode(key) else { throw Failure.invalidKey(key) }
        guard info.size > 0, info.size <= SMCPacket.maximumPayloadSize else {
            throw Failure.invalidSize(info.size)
        }
        let request = SMCPacket.bytesRequest(key: keyCode, size: info.size)
        let response = try exchange(request, operation: .readKeyBytes)
        return SMCPacket.keyBytes(in: response, count: Int(info.size))
    }

    private func exchange(_ request: [UInt8], operation: Operation) throws -> [UInt8] {
        var response = [UInt8](repeating: 0, count: SMCPacket.length)
        var responseSize = response.count

        // VERIFY-ON-MAC: Confirm the struct-call size_t bridge and AppleSMC method index.
        let result = request.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
            response.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
                IOConnectCallStructMethod(connection, 2, input.baseAddress, input.count, output.baseAddress, &responseSize)
            }
        }

        guard result == KERN_SUCCESS else { throw Failure.ioKit(operation: operation, code: result) }
        try SMCPacket.validate(response, size: responseSize, operation: operation)
        return response
    }
}

enum SMCPacket {
    // VERIFY-ON-MAC: Confirm these aligned AppleSMC offsets, read commands, result byte, and missing-key code.
    static let length = 80
    static let maximumPayloadSize: UInt32 = 32

    private static let keyOffset = 0
    private static let sizeOffset = 28
    private static let typeOffset = 32
    private static let resultOffset = 40
    private static let commandOffset = 42
    private static let payloadOffset = 48
    private static let infoCommand: UInt8 = 9
    private static let bytesCommand: UInt8 = 5

    static func infoRequest(key: UInt32) -> [UInt8] {
        var packet = [UInt8](repeating: 0, count: length)
        store(key, at: keyOffset, in: &packet)
        packet[commandOffset] = infoCommand
        return packet
    }

    static func bytesRequest(key: UInt32, size: UInt32) -> [UInt8] {
        var packet = [UInt8](repeating: 0, count: length)
        store(key, at: keyOffset, in: &packet)
        store(size, at: sizeOffset, in: &packet)
        packet[commandOffset] = bytesCommand
        return packet
    }

    static func validate(_ response: [UInt8], size: Int, operation: SMCReader.Operation) throws {
        guard size == length, response.count == length else {
            throw SMCReader.Failure.shortResponse(operation: operation, size: size)
        }
        let code = response[resultOffset]
        guard code == 0 else { throw SMCReader.Failure.keyResult(operation: operation, code: code) }
    }

    static func keyInfo(in response: [UInt8]) -> SMCReader.KeyInfo {
        SMCReader.KeyInfo(
            size: integer(at: sizeOffset, in: response),
            type: FourCC.decode(integer(at: typeOffset, in: response))
        )
    }

    static func keyBytes(in response: [UInt8], count: Int) -> [UInt8] {
        Array(response[payloadOffset..<(payloadOffset + count)])
    }

    private static func store(_ value: UInt32, at offset: Int, in packet: inout [UInt8]) {
        for index in 0..<4 {
            packet[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8))
        }
    }

    private static func integer(at offset: Int, in packet: [UInt8]) -> UInt32 {
        var value: UInt32 = 0
        for index in 0..<4 {
            value |= UInt32(packet[offset + index]) << (index * 8)
        }
        return value
    }
}
