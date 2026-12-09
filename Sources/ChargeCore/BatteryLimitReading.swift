import Foundation

public enum BatteryLimitReading: Equatable {
    public struct Entry: Equatable {
        public let soc: Int?
        public let reason: String?
        public let terminated: Bool?
        public let noChargeToFull: Bool?
        public let drain: Bool?
        public let owner: Int?
    }

    case noLimit
    case entries([Entry])
    case unreadable

    public var effectiveLimit: Int? {
        guard case .entries(let values) = self else { return nil }
        return values.filter { $0.terminated != true }.compactMap { $0.soc }.min()
    }

    public static func parse(_ output: String) -> BatteryLimitReading {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "No battery level limits set" { return .noLimit }
        let heading = "Battery level limits:"
        guard text.hasPrefix(heading) else { return .unreadable }
        let list = String(text.dropFirst(heading.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard isSingleList(list) else { return .unreadable }

        // pmset prints the OpenStep property-list form of an array of dictionaries.
        do {
            var format: PropertyListSerialization.PropertyListFormat = .openStep
            let object = try PropertyListSerialization.propertyList(
                from: Data(list.utf8), options: [], format: &format
            )
            guard format == .openStep, let rows = object as? [[String: Any]] else { return .unreadable }
            let entries: [Entry] = try rows.map { (row: [String: Any]) -> Entry in
                let soc = try integer("chargeSocLimitSoc", in: row)
                if let soc = soc, !(0...100).contains(soc) { throw ParseError.invalidField }
                return Entry(
                    soc: soc,
                    reason: try string("chargeSocLimitReason", in: row),
                    terminated: try boolean("Terminated", in: row),
                    noChargeToFull: try boolean("chargeSocLimitNoChargeToFull", in: row),
                    drain: try boolean("chargeSocLimitDrain", in: row),
                    owner: try integer("chargeSocLimitOwner", in: row)
                )
            }
            return .entries(entries)
        } catch {
            return .unreadable
        }
    }

    private enum ParseError: Error {
        case invalidField
    }

    private static func string(_ key: String, in row: [String: Any]) throws -> String? {
        guard let value = row[key] else { return nil }
        guard let text = value as? String else { throw ParseError.invalidField }
        return text
    }

    private static func integer(_ key: String, in row: [String: Any]) throws -> Int? {
        guard let text = try string(key, in: row) else { return nil }
        guard let value = Int(text) else { throw ParseError.invalidField }
        return value
    }

    private static func boolean(_ key: String, in row: [String: Any]) throws -> Bool? {
        guard let text = try string(key, in: row) else { return nil }
        switch text.lowercased() {
        case "0", "false", "no": return false
        case "1", "true", "yes": return true
        default: throw ParseError.invalidField
        }
    }

    // Reject trailing text even if the property-list reader accepts an initial list.
    private static func isSingleList(_ text: String) -> Bool {
        guard text.first == "(" else { return false }
        var depth = 0
        var quoted = false
        var escaping = false
        for index in text.indices {
            let character = text[index]
            if quoted {
                if escaping {
                    escaping = false
                } else if character == "\\" {
                    escaping = true
                } else if character == "\"" {
                    quoted = false
                }
            } else if character == "\"" {
                quoted = true
            } else if character == "(" {
                depth += 1
            } else if character == ")" {
                depth -= 1
                if depth == 0 { return text.index(after: index) == text.endIndex }
            }
        }
        return false
    }
}
