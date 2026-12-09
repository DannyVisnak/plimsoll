import ChargeHardware
import Darwin
import Foundation

let version = "0.1.0"
let help = """
USAGE: \(executableName) <command> [options]

COMMANDS:
  status              Show battery, charging and limit state (read-only)
  watch               Watch battery and charge limit changes (read-only)
  doctor              Check what this Mac supports (read-only)

OPTIONS:
  --json              Machine-readable output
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

let statusHelp = """
Show battery, charging and limit state. Changes nothing.

USAGE: \(executableName) status [--json]

  --json   Machine-readable output
"""
let watchHelp = """
Watch battery and charge limit changes.

USAGE: \(executableName) watch [--interval <seconds>] [--log <path>] [--notify] [--once]

  --interval <seconds>   Time between readings. Default 60 seconds, minimum 10.
  --log <path>           Append the same lines to a file.
  --notify               Show notifications when an above-limit period starts or ends.
  --once                 Show the current state and exit.
"""

do {
    switch try ProbeOptions(Array(CommandLine.arguments.dropFirst())) {
    case .help:
        print(help)
    case .doctorHelp:
        print(doctorHelp)
    case .statusHelp:
        print(statusHelp)
    case .watchHelp:
        print(watchHelp)
    case .version:
        print("\(executableName) \(version)")
    case .unavailable(let command):
        let message = "\(executableName): '\(command)' is not available in this build yet.\n"
        FileHandle.standardError.write(Data(message.utf8))
        exit(3)
    case .status(let json):
        try FileHandle.standardOutput.write(contentsOf: ChargeStatus.render(json: json))
    case .watch(let interval, let logPath, let notify, let once):
        do {
            try WatchCommand.run(interval: interval, logPath: logPath, notify: notify, once: once)
        } catch {
            try? FileHandle.standardError.write(contentsOf: Data("Could not write watch output.\n".utf8))
            exit(1)
        }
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
