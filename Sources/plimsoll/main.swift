import ChargeHardware
import Darwin
import Foundation

let version = "0.1.0"
let help = """
USAGE: \(executableName) <command> [options]

COMMANDS:
  doctor              Check what this Mac supports (read-only)

OPTIONS:
  --version           Show version
  -h, --help          Show help for a command

EXIT CODES:
  0  done
  1  error
  2  usage error
  3  command unavailable in this build

Free software, MIT licence, no warranty.
"""
let doctorHelp = """
Check what this Mac supports. Read-only: doctor never changes a setting.

USAGE: \(executableName) doctor [--json] [--out <path>]

  --json         Machine-readable output
  --out <path>   Write the report to a file to attach to a bug report.
                 Serial numbers and other device identifiers are left out.
"""

do {
    switch try ProbeOptions(Array(CommandLine.arguments.dropFirst())) {
    case .help:
        print(help)
    case .doctorHelp:
        print(doctorHelp)
    case .version:
        print("\(executableName) \(version)")
    case .unavailable(let command):
        let message = "\(executableName): '\(command)' is not available in this build yet.\n"
        FileHandle.standardError.write(Data(message.utf8))
        exit(3)
    case .doctor(let json, let outputPath):
        let data = try CapabilityProbe().render(json: json)
        if let outputPath = outputPath {
            try data.write(to: URL(fileURLWithPath: outputPath), options: .atomic)
        }
        try FileHandle.standardOutput.write(contentsOf: data)
    }
} catch ProbeOptions.ArgumentError.invalid {
    FileHandle.standardError.write(Data(("Invalid arguments. See \(executableName) --help.\n").utf8))
    exit(2)
} catch {
    FileHandle.standardError.write(Data("Could not produce the report.\n".utf8))
    exit(1)
}
