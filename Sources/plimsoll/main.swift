import ChargeHardware
import Darwin
import Foundation
import PlimsollPresentation

let version = "0.1.0"
let help = """
USAGE: \(executableName) <command> [options]

COMMANDS:
  status              Show battery, charging and limit state (read-only)
  set <percent>       Set the charge limit and confirm it with macOS
  watch               Watch battery and charge limit changes (read-only)
  doctor              Check what this Mac supports (read-only)
  history             Export recent charging and automation history from this Mac as JSON.
  restore             Put back the setting you had before Plimsoll
  uninstall           Put back the setting you had before Plimsoll

OPTIONS:
  --json              Machine-readable output
  --version           Show version
  -h, --help          Show help for a command

EXIT CODES:
  0  done
  1  error
  2  usage error
  3  command unavailable in this build
  4  state unavailable or change unconfirmed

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

let historyHelp = """
USAGE: \(executableName) history --json

Prints recent charging and automation events that Plimsoll has already stored on this Mac as JSON, covering a limited recent window. It is read-only: it doesn't read hardware, change charging settings, start monitoring, or send data anywhere. The output can include event timestamps, battery percentages and preset labels, so check it before you share it.
"""

let setHelp = """
Set the charge limit, then read it back from macOS to confirm.

USAGE: \(executableName) set <percent> [--json]

  <percent>   \(NativeLimitPolicy.limits.map { String($0) }.joined(separator: ", "))
  --json      Machine-readable output

Plimsoll saves your previous setting first, so `plimsoll restore` can put
it back.
"""
let restoreHelp = """
Put back the charge limit you had before Plimsoll changed it.

USAGE: \(executableName) restore [--json]

If you changed the limit yourself in System Settings since then, your own
setting is kept. Plimsoll checks the result with macOS and reports it.
If restore can't run, set the limit yourself:
System Settings > Battery > (i) next to Charging > Charge Limit.
"""
let uninstallHelp = """
Put back the charge limit you had before Plimsoll changed it.

USAGE: \(executableName) uninstall [--json]

The app itself goes when you drag it from Applications to the Trash.
"""

private func emit(_ response: NativeLimitResponse, json: Bool) throws -> Int32 {
    if json {
        try NativeLimitCommand.output(response)
    } else {
        let message: String
        switch (response.result, response.currentLimit) {
        case (.applied, let limit?): message = "Charge limit set to \(limit)%. macOS confirms."
        case (.unchanged, let limit?): message = "macOS now reports a charge limit of \(limit)%."
        case (.restored, let limit?): message = "Restored to \(limit)%. macOS confirms."
        case (.externalChange, let limit?): message = "Kept your own setting of \(limit)%."
        case (.noRecord, _): message = "Nothing to restore: Plimsoll hasn't changed anything."
        case (.notConfirmed, let limit?):
            message = "Not sure the change went through. macOS now reports \(limit)%. Run plimsoll status to check again."
        case (.notConfirmed, _): message = "Couldn't confirm the limit."
        case (.unplugged, _): message = "Plug in first, then run this again."
        default: message = response.result.rawValue
        }
        if response.result.exitStatus == 0 {
            print(message)
        } else {
            try FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
        }
    }
    return response.result.exitStatus
}

do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if try NativeLimitCommand.runWorkerIfRequested(arguments) { exit(0) }
    switch try ProbeOptions(arguments) {
    case .help:
        print(help)
    case .doctorHelp:
        print(doctorHelp)
    case .setHelp:
        print(setHelp)
    case .restoreHelp:
        print(restoreHelp)
    case .uninstallHelp:
        print(uninstallHelp)
    case .statusHelp:
        print(statusHelp)
    case .watchHelp:
        print(watchHelp)
    case .historyHelp:
        print(historyHelp)
    case .history:
        var data = try LocalChargingStore.exportHistoryJSON(at: Date())
        data.append(0x0a)
        try FileHandle.standardOutput.write(contentsOf: data)
    case .version:
        print("\(executableName) \(version)")
    case .unavailable(let command):
        let message = "\(executableName): '\(command)' is not available in this build yet.\n"
        FileHandle.standardError.write(Data(message.utf8))
        exit(3)
    case .status(let json):
        let native = json ? NativeLimitCommand.status() : nil
        try FileHandle.standardOutput.write(contentsOf: ChargeStatus.render(
            json: json, nativeLimit: native?.fields, conflictingApps: native?.conflictingApps
        ))
    case .set(let target, let json):
        exit(try emit(NativeLimitCommand.set(target), json: json))
    case .restore(let json, let revision), .uninstall(let json, let revision):
        exit(try emit(NativeLimitCommand.restore(revision: revision), json: json))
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
