let executableName = "plimsoll"

enum ProbeOptions {
    enum ArgumentError: Error {
        case invalid
    }

    case doctor(json: Bool, outputPath: String?)
    case help
    case doctorHelp
    case version
    case unavailable(String)

    init(_ arguments: [String]) throws {
        switch arguments {
        case ["--help"], ["-h"], ["help"]:
            self = .help
            return
        case ["doctor", "--help"], ["doctor", "-h"], ["help", "doctor"]:
            self = .doctorHelp
            return
        case ["--version"]:
            self = .version
            return
        default:
            break
        }

        guard let command = arguments.first else { throw ArgumentError.invalid }
        switch command {
        case "status", "set", "full", "restore", "uninstall":
            self = .unavailable(command)
            return
        case "doctor":
            break
        default:
            throw ArgumentError.invalid
        }

        var json = false
        var outputPath: String?
        var index = 1
        while index < arguments.count {
            switch arguments[index] {
            case "--json" where !json:
                json = true
            case "--out" where outputPath == nil:
                index += 1
                guard index < arguments.count, !arguments[index].isEmpty,
                      !arguments[index].hasPrefix("--"), arguments[index] != "-h" else {
                    throw ArgumentError.invalid
                }
                outputPath = arguments[index]
            default:
                throw ArgumentError.invalid
            }
            index += 1
        }
        self = .doctor(json: json, outputPath: outputPath)
    }
}
