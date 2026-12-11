import Foundation

public enum LabUsageError: LocalizedError, Equatable {
    case commandRequired
    case unknownCommand(String)
    case invalidArguments(String)
    case confirmationRequired(String)
    case requiresNonRoot(String)
    case invalidDuration
    case invalidPercent

    public var exitStatus: Int32 {
        switch self {
        case .confirmationRequired, .requiresNonRoot, .invalidDuration: return 4
        default: return 2
        }
    }

    public var errorDescription: String? {
        switch self {
        case .commandRequired: return "Specify a command. Run plimsoll-lab --help."
        case .unknownCommand(let name): return "Unknown command \(name.debugDescription). Run plimsoll-lab --help."
        case .invalidArguments(let name): return "Invalid arguments for \(name). Run plimsoll-lab --help."
        case .confirmationRequired(let name): return "\(name) requires --yes."
        case .requiresNonRoot(let name): return "\(name) must run without sudo."
        case .invalidDuration: return "Hold duration must be an integer from 30 to 600 seconds."
        case .invalidPercent: return "Charge limit must be an integer from 80 to 100."
        }
    }
}

public enum LabCommand: Equatable {
    case help
    case smcRead(json: Bool)
    case smcHold(seconds: Int, json: Bool = false)
    case smcRestore
    case mclInfo
    case mclRead(json: Bool)
    case mclSet(percent: Int)
    case mclRestore

    public static let holdSeconds = 30...600
    public static let limitPercent = 80...100

    public static func parse(_ arguments: [String], effectiveUID: UInt32? = nil) throws -> LabCommand {
        guard let command = arguments.first else { throw LabUsageError.commandRequired }
        if effectiveUID == 0, ["mcl-read", "mcl-set", "mcl-restore"].contains(command) {
            throw LabUsageError.requiresNonRoot(command)
        }
        let options = Array(arguments.dropFirst())

        switch command {
        case "--help", "-h", "help":
            guard options.isEmpty else { throw LabUsageError.invalidArguments(command) }
            return .help
        case "smc-read", "mcl-read":
            guard options.isEmpty || options == ["--json"] else { throw LabUsageError.invalidArguments(command) }
            return command == "smc-read" ? .smcRead(json: !options.isEmpty) : .mclRead(json: !options.isEmpty)
        case "smc-restore", "mcl-info":
            guard options.isEmpty else { throw LabUsageError.invalidArguments(command) }
            return command == "smc-restore" ? .smcRestore : .mclInfo
        case "smc-hold":
            return try parseHold(options)
        case "mcl-set":
            let values = try confirmedArguments(options, command: command)
            guard values.count == 1, let percent = integer(values[0]), limitPercent.contains(percent) else {
                throw LabUsageError.invalidPercent
            }
            return .mclSet(percent: percent)
        case "mcl-restore":
            guard try confirmedArguments(options, command: command).isEmpty else {
                throw LabUsageError.invalidArguments(command)
            }
            return .mclRestore
        default:
            throw LabUsageError.unknownCommand(command)
        }
    }

    private static func parseHold(_ options: [String]) throws -> LabCommand {
        let holdOptions = options.filter { $0 != "--json" }
        let jsonFlags = options.count - holdOptions.count
        guard jsonFlags <= 1 else { throw LabUsageError.invalidArguments("smc-hold") }
        let values = try confirmedArguments(holdOptions, command: "smc-hold")
        if values.isEmpty { return .smcHold(seconds: 120, json: jsonFlags == 1) }
        guard values.count == 2, values[0] == "--seconds",
              holdOptions.first == "--yes" || holdOptions.last == "--yes" else {
            if values == ["--seconds"] { throw LabUsageError.invalidDuration }
            throw LabUsageError.invalidArguments("smc-hold")
        }
        guard let seconds = integer(values[1]), holdSeconds.contains(seconds) else {
            throw LabUsageError.invalidDuration
        }
        return .smcHold(seconds: seconds, json: jsonFlags == 1)
    }

    private static func confirmedArguments(_ options: [String], command: String) throws -> [String] {
        let remaining = options.filter { $0 != "--yes" }
        switch options.count - remaining.count {
        case 0: throw LabUsageError.confirmationRequired(command)
        case 1: return remaining
        default: throw LabUsageError.invalidArguments(command)
        }
    }

    private static func integer(_ value: String) -> Int? {
        guard !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(value)
    }
}
