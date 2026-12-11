import ChargePowerUI
import ChargeLab
import Darwin
import Foundation

private let help = """
Experimental. Changes charging behaviour. Not part of plimsoll.

Usage: plimsoll-lab <command> [options]

  smc-read [--json]                   Read CH0B, CH0C and battery telemetry.
  smc-hold [--seconds <N>] [--json] --yes  Inhibit charging for 30–600 seconds, then restore. Requires sudo.
  smc-restore                        Release CH0B and CH0C and verify readback. Requires sudo.
  mcl-info                           Show PowerUI method metadata.
  mcl-read [--json]                   Read the native charge limit and pmset state.
  mcl-set <percent> --yes             Set a native limit from 80 to 100 and save the prior state.
  mcl-restore --yes                   Restore the saved native limit state.

The default SMC hold is 120 seconds. Keep the Mac awake and plugged in with its lid open.
Run mcl-read, mcl-set and mcl-restore without sudo.
"""

private func run(_ arguments: [String]) throws -> Int32 {
    if arguments.first == SMCWatchdog.flag {
        return try SMCWatchdog.run(Array(arguments.dropFirst()))
    }
    if arguments.count == 2, arguments[0] == MCLCommands.workerFlag,
       let worker = MCLCommands.Worker(rawValue: arguments[1]) {
        return try MCLCommands.runWorker(worker)
    }

    switch try LabCommand.parse(arguments, effectiveUID: geteuid()) {
    case .help:
        print(help)
        return 0
    case .smcRead(let json):
        return try SMCCommands.read(json: json)
    case .smcHold(let seconds, let json):
        return try SMCCommands.hold(seconds: seconds, json: json)
    case .smcRestore:
        return try SMCCommands.restore()
    case .mclInfo:
        return MCLCommands.info()
    case .mclRead(let json):
        return try MCLCommands.read(json: json)
    case .mclSet(let percent):
        return try MCLCommands.set(percent: percent)
    case .mclRestore:
        return try MCLCommands.restore()
    }
}

do {
    exit(try run(Array(CommandLine.arguments.dropFirst())))
} catch let error as LabUsageError {
    labError(error.localizedDescription)
    exit(error.exitStatus)
} catch let error as LabFailure {
    labError(error.message)
    exit(error.status)
} catch let error as PowerUIChildExit {
    exit(error.status)
} catch {
    labError("plimsoll-lab: \(error.localizedDescription)")
    exit(4)
}
