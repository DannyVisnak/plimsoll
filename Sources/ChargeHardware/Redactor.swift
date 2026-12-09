import ChargeCore
import CoreFoundation
import Foundation

struct Redactor {
    private let homeDirectories: [String]
    private let identityNames: [String]
    private let deviceIdentifiers: [String]
    private let binaryUUIDs: [Data]

    init(homeDirectories: [String], userNames: [String], hostNames: [String], deviceIdentifiers: [String]) {
        let validHomes: [String] = homeDirectories.filter { (path: String) -> Bool in
            path.hasPrefix("/") && path != "/"
        }
        let validUsers: [String] = userNames.filter { (name: String) -> Bool in
            name.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3
        }
        self.homeDirectories = Self.longestFirst(validHomes)
        self.identityNames = Self.longestFirst(validUsers + hostNames)
        let identifiers: [String] = Self.longestFirst(deviceIdentifiers)
        self.deviceIdentifiers = identifiers
        binaryUUIDs = identifiers.compactMap { (identifier: String) -> Data? in
            guard let uuid = UUID(uuidString: identifier) else { return nil }
            return withUnsafeBytes(of: uuid.uuid) { (bytes: UnsafeRawBufferPointer) -> Data in
                Data(bytes)
            }
        }
    }

    func text(_ input: String) -> String {
        var result = input
        let regex: String.CompareOptions = [.caseInsensitive, .regularExpression]
        for home in homeDirectories {
            let pattern = NSRegularExpression.escapedPattern(for: home) + #"(?=$|[^\p{L}\p{N}_.~-])"#
            result = result.replacingOccurrences(of: pattern, with: "~", options: regex)
        }
        result = result.replacingOccurrences(
            of: #"[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}"#, with: "***", options: regex
        )
        for identifier in deviceIdentifiers {
            result = result.replacingOccurrences(of: identifier, with: "***", options: [.caseInsensitive, .literal])
        }
        for name in identityNames {
            let escaped = NSRegularExpression.escapedPattern(for: name)
            let pattern = #"(?<![\p{L}\p{N}])"# + escaped + #"(?![\p{L}\p{N}])"#
            result = result.replacingOccurrences(of: pattern, with: "***", options: regex)
        }
        return result
    }

    func verdict(_ line: String) -> String {
        // These labels are report copy. Only their value text can contain an identifier.
        let labels: [String] = ["Legacy charge keys: candidates ", "Legacy charge keys: ", "Native limit interface: "]
        if let label = labels.first(where: { line.hasPrefix($0) }) {
            return label + text(String(line.dropFirst(label.count)))
        }
        return text(line)
    }

    func hexBytes(_ bytes: [UInt8]) -> String? {
        let readable = String(decoding: bytes, as: UTF8.self)
        guard text(readable) == readable else { return nil }
        let data = Data(bytes)
        guard !binaryUUIDs.contains(where: { data.range(of: $0) != nil }) else { return nil }
        return SMCValue.hexString(bytes)
    }

    func output(_ raw: CommandOutput) -> CommandOutput {
        CommandOutput(stdout: text(raw.stdout), stderr: text(raw.stderr), exitCode: raw.exitCode)
    }

    func machine(_ raw: MachineInfo) -> MachineInfo {
        MachineInfo(
            modelIdentifier: raw.modelIdentifier.map(text),
            chipBrand: raw.chipBrand.map(text),
            macOSVersion: raw.macOSVersion.map(text),
            macOSBuild: raw.macOSBuild.map(text),
            systemFirmwareVersion: raw.systemFirmwareVersion.map(text),
            isVirtualMachine: raw.isVirtualMachine
        )
    }

    // Inspect decoded strings so JSON escapes never hide an identifier.
    func redactJSONValue(_ value: PropertyValue, redactKeys: Bool) -> PropertyValue {
        switch value {
        case .string(let value):
            return .string(text(value))
        case .array(let array):
            let values: [PropertyValue] = array.map { (child: PropertyValue) -> PropertyValue in
                redactJSONValue(child, redactKeys: redactKeys)
            }
            return .array(values)
        case .object(let fields):
            var result: [String: PropertyValue] = [:]
            for key in fields.keys.sorted() {
                guard let child = fields[key] else { continue }
                if redactKeys {
                    if !Self.isIdentifierKey(key) {
                        result[text(key)] = redactJSONValue(child, redactKeys: true)
                    }
                } else if ["source", "status", "timestamp", "state", "unknownReason", "powerSource"].contains(key) {
                    // Fixed enum values and the encoded date are part of the report schema.
                    result[key] = child
                } else if key == "verdicts", case .array(let lines) = child {
                    result[key] = .array(lines.map { (line: PropertyValue) -> PropertyValue in
                        if case .string(let value) = line { return .string(verdict(value)) }
                        return redactJSONValue(line, redactKeys: false)
                    })
                } else if ["candidateClasses", "classDetails", "selectorEncodings"].contains(key),
                          case .object(let entries) = child {
                    var redactedEntries: [String: PropertyValue] = [:]
                    for name in entries.keys.sorted() {
                        guard let value = entries[name] else { continue }
                        redactedEntries[text(name)] = redactJSONValue(value, redactKeys: false)
                    }
                    result[key] = .object(redactedEntries)
                } else {
                    let redactChildKeys: Bool = key == "rawBatteryProperties"
                    result[key] = redactJSONValue(child, redactKeys: redactChildKeys)
                }
            }
            return .object(result)
        default:
            return value
        }
    }

    func properties(_ values: [String: Any]) -> [String: PropertyValue] {
        var sanitized: [String: PropertyValue] = [:]
        for key in values.keys.sorted() where !Self.isIdentifierKey(key) {
            if let value = values[key], let converted = property(value) {
                sanitized[text(key)] = converted
            }
        }
        return sanitized
    }

    static func identifiers(in value: Any) -> [String] {
        if let values = value as? [String: Any] {
            return values.flatMap { (entry: (key: String, value: Any)) -> [String] in
                if isIdentifierKey(entry.key), let identifier = entry.value as? String {
                    return [identifier]
                }
                return identifiers(in: entry.value)
            }
        }
        if let values = value as? [Any] {
            return values.flatMap { identifiers(in: $0) }
        }
        return []
    }

    private func property(_ raw: Any) -> PropertyValue? {
        if let values = raw as? [String: Any] { return .object(properties(values)) }
        if let values = raw as? [Any] { return .array(values.map { property($0) ?? .null }) }
        if let string = raw as? String { return .string(text(string)) }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return .bool(number.boolValue)
            }
            switch String(cString: number.objCType) {
            case "C", "S", "I", "L", "Q":
                let unsigned = number.uint64Value
                if let signed = Int64(exactly: unsigned) { return .integer(signed) }
                return .unsignedInteger(unsigned)
            case "c", "s", "i", "l", "q":
                return .integer(number.int64Value)
            default:
                let decimal = number.doubleValue
                if let integer = Int64(exactly: decimal) { return .integer(integer) }
                let result: PropertyValue = decimal.isFinite ? PropertyValue.number(decimal) : PropertyValue.null
                return result
            }
        }
        if let data = raw as? Data {
            guard hexBytes(Array(data)) != nil else { return .string("***") }
            return .string(text(data.base64EncodedString()))
        }
        if let date = raw as? Date {
            return .string(ISO8601DateFormatter().string(from: date))
        }
        if raw is NSNull { return .null }
        return nil
    }

    private static func isIdentifierKey(_ key: String) -> Bool {
        key.localizedCaseInsensitiveContains("serial") ||
            key.localizedCaseInsensitiveContains("uuid") ||
            key.localizedCaseInsensitiveContains("udid")
    }

    private static func longestFirst(_ values: [String]) -> [String] {
        let trimmed: [String] = values.map { (value: String) -> String in
            value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let unique: Set<String> = Set(trimmed.filter { (value: String) -> Bool in !value.isEmpty })
        return unique.sorted { (a: String, b: String) -> Bool in
            if a.count == b.count { return a < b }
            return a.count > b.count
        }
    }
}
