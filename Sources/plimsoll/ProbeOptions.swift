import Foundation

let executableName = "plimsoll"

enum ProbeOptions: Equatable {
    enum ArgumentError: Error {
        case invalid
    }

    case doctor(json: Bool, outputPath: String?)
    case status(json: Bool)
    case history
    case historyHelp
    case watch(interval: Int, logPath: String?, notify: Bool, once: Bool)
    case set(percent: Int, json: Bool)
    case restore(json: Bool, revision: UUID?)
    case uninstall(json: Bool, revision: UUID?)
    case help
    case setHelp
    case restoreHelp
    case uninstallHelp
    case doctorHelp
    case statusHelp
    case watchHelp
    case version
    case unavailable(String)

    init(_ arguments: [String]) throws {
        switch arguments {
        case ["--help"], ["-h"], ["help"]:
            self = .help
        case ["doctor", "--help"], ["doctor", "-h"], ["help", "doctor"]:
            self = .doctorHelp
        case ["status", "--help"], ["status", "-h"], ["help", "status"]:
            self = .statusHelp
        case ["history", "--json"]:
            self = .history
        case ["history", "--help"], ["history", "-h"], ["help", "history"]:
            self = .historyHelp
        case ["watch", "--help"], ["watch", "-h"], ["help", "watch"]:
            self = .watchHelp
        case ["set", "--help"], ["set", "-h"], ["help", "set"]:
            self = .setHelp
        case ["restore", "--help"], ["restore", "-h"], ["help", "restore"]:
            self = .restoreHelp
        case ["uninstall", "--help"], ["uninstall", "-h"], ["help", "uninstall"]:
            self = .uninstallHelp
        case ["--version"]:
            self = .version
        case ["status"]:
            self = .status(json: false)
        case ["status", "--json"]:
            self = .status(json: true)
        default:
            guard let command = arguments.first else { throw ArgumentError.invalid }
            switch command {
            case "set":
                guard arguments.count == 2 || (arguments.count == 3 && arguments[2] == "--json"),
                      let percent = Int(arguments[1]), String(percent) == arguments[1] else {
                    throw ArgumentError.invalid
                }
                self = .set(percent: percent, json: arguments.count == 3)
            case "restore", "uninstall":
                let (json, revision) = try Self.parseRestore(arguments)
                self = command == "restore" ? .restore(json: json, revision: revision) :
                    .uninstall(json: json, revision: revision)
            case "full":
                self = .unavailable(command)
            case "doctor":
                self = try Self.parseDoctor(arguments)
            case "watch":
                self = try Self.parseWatch(arguments)
            default:
                throw ArgumentError.invalid
            }
        }
    }

    private static func parseRestore(_ arguments: [String]) throws -> (Bool, UUID?) {
        var json = false
        var revision: UUID?
        var index = 1
        while index < arguments.count {
            switch arguments[index] {
            case "--json" where !json:
                json = true
            case "--if-revision" where revision == nil:
                index += 1
                guard index < arguments.count, let value = UUID(uuidString: arguments[index]) else {
                    throw ArgumentError.invalid
                }
                revision = value
            default:
                throw ArgumentError.invalid
            }
            index += 1
        }
        return (json, revision)
    }

    private static func parseDoctor(_ arguments: [String]) throws -> ProbeOptions {
        var json = false
        var outputPath: String?
        var index = 1
        while index < arguments.count {
            switch arguments[index] {
            case "--json" where !json:
                json = true
            case "--out" where outputPath == nil:
                index += 1
                outputPath = try path(in: arguments, at: index)
            default:
                throw ArgumentError.invalid
            }
            index += 1
        }
        return .doctor(json: json, outputPath: outputPath)
    }

    private static func parseWatch(_ arguments: [String]) throws -> ProbeOptions {
        var interval: Int?
        var logPath: String?
        var notify = false
        var once = false
        var index = 1
        while index < arguments.count {
            switch arguments[index] {
            case "--interval" where interval == nil:
                index += 1
                guard index < arguments.count, let seconds = Int(arguments[index]), seconds >= 10 else {
                    throw ArgumentError.invalid
                }
                interval = seconds
            case "--log" where logPath == nil:
                index += 1
                logPath = try path(in: arguments, at: index)
            case "--notify" where !notify:
                notify = true
            case "--once" where !once:
                once = true
            default:
                throw ArgumentError.invalid
            }
            index += 1
        }
        return .watch(interval: interval ?? 60, logPath: logPath, notify: notify, once: once)
    }

    private static func path(in arguments: [String], at index: Int) throws -> String {
        guard index < arguments.count, !arguments[index].isEmpty,
              !arguments[index].hasPrefix("--"), arguments[index] != "-h" else {
            throw ArgumentError.invalid
        }
        return arguments[index]
    }
}
