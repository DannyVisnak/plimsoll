import ChargePowerUI
import ChargeLab
import Darwin
import Dispatch
import Foundation

enum SMCWatchdog {
    static let flag = "--smc-watchdog"
    private static let graceSeconds = 20
    private static let pollSeconds: TimeInterval = 2
    private static let ready: UInt8 = 0x01

    static func start(parent: pid_t, plannedEnd: Date, uptimeEnd: DispatchTime, transaction: LabRecordLock) throws {
        guard let executable = runningLabExecutableURL() else {
            throw LabFailure("Could not locate the running plimsoll-lab executable for the SMC watchdog.")
        }
        let wallDeadline = plannedEnd.timeIntervalSince1970 + TimeInterval(Self.graceSeconds)
        let uptimeDeadline = uptimeEnd + .seconds(Self.graceSeconds)
        let arguments = [executable.path, flag, String(parent), String(wallDeadline), String(uptimeDeadline.uptimeNanoseconds)]

        var descriptors: [Int32] = [-1, -1]
        let pipeStatus = descriptors.withUnsafeMutableBufferPointer { buffer in
            pipe(buffer.baseAddress!)
        }
        try check(pipeStatus == 0 ? 0 : errno, "create the readiness pipe")
        let reader = descriptors[0]
        let writer = descriptors[1]
        // Keep the source descriptors distinct from the child's dup2 targets.
        let lock = transaction.handle.fileDescriptor
        guard reader > STDERR_FILENO, writer > STDERR_FILENO, lock > STDERR_FILENO else {
            _ = close(reader)
            _ = close(writer)
            throw LabFailure("Could not start the SMC watchdog with closed standard descriptors.")
        }
        defer { _ = close(reader) }
        let child: pid_t
        do {
            defer { _ = close(writer) }
            child = try spawn(arguments: arguments, reader: reader, writer: writer, lock: lock)
        }

        DispatchQueue.global().async {
            // The watchdog may outlive this process. Reap it if it exits first.
            while waitpid(child, nil, 0) == -1, errno == EINTR {}
        }

        var readiness = pollfd(fd: reader, events: Int16(POLLIN), revents: 0)
        var message: UInt8 = 0
        guard poll(&readiness, 1, 5_000) == 1, readiness.revents & Int16(POLLIN) != 0,
              Darwin.read(reader, &message, 1) == 1, message == ready else {
            throw LabFailure("The SMC watchdog did not report readiness. No inhibit write was attempted.")
        }
    }

    static func run(_ arguments: [String]) throws -> Int32 {
        guard geteuid() == 0, arguments.count == 3,
              let parent = pid_t(arguments[0]), parent > 1, parent != getpid(),
              let wallDeadline = TimeInterval(arguments[1]), wallDeadline.isFinite,
              let uptimeDeadline = UInt64(arguments[2]) else {
            throw LabFailure("Invalid SMC watchdog invocation.")
        }
        // posix_spawn inherits the parent's group. This child can create a
        // session before it signals readiness, with no controlling terminal.
        guard setsid() != -1 else { throw LabFailure("Could not detach the SMC watchdog.") }
        let directory = try LabStateDirectory.smc()
        try directory.requireInheritedLock(worker: "SMC watchdog")
        let backend = try LabSMC()
        try backend.prepareToWrite()
        let hold = SMCHold(backend: backend, clock: SignalClock(), battery: SMCCommands.battery)

        var message = ready
        guard Darwin.write(STDOUT_FILENO, &message, 1) == 1 else {
            throw LabFailure("Could not report SMC watchdog readiness.")
        }
        _ = close(STDOUT_FILENO)

        var recovering = false
        var releasedDuringWrite = false
        while true {
            let parentAlive = kill(parent, 0) == 0 || errno != ESRCH
            let deadlineReached = Date().timeIntervalSince1970 >= wallDeadline
                || DispatchTime.now().uptimeNanoseconds >= uptimeDeadline
            let action = WatchdogAction.decide(parentAlive: parentAlive, deadlineReached: recovering || deadlineReached,
                                               recordPresent: try directory.recordExists())
            switch action {
            case .exit:
                return 0
            case .wait:
                break
            case .restore:
                recovering = true
                switch try directory.tryLockRecord() {
                case .missing:
                    return 0
                case .busy:
                    // A suspended parent may still be inside an inhibit write.
                    // Release now and keep the record until that write is past.
                    if !releasedDuringWrite || !hold.releaseIsVerified() {
                        releasedDuringWrite = hold.restore(removeRecord: nil).verified
                    }
                case .acquired(let lock):
                    return try withExtendedLifetime(lock) { () throws -> Int32 in
                        guard try directory.recordExists() else { return 0 }
                        let result = hold.restore(removeRecord: directory.removeRecord)
                        if !result.verified { return 5 }
                        return result.recordRemoved ? 0 : 4
                    }
                }
            }
            Thread.sleep(forTimeInterval: pollSeconds)
        }
    }

    private static func spawn(arguments: [String], reader: Int32, writer: Int32, lock: Int32) throws -> pid_t {
        var actions: posix_spawn_file_actions_t? = nil
        try check(posix_spawn_file_actions_init(&actions), "initialize spawn actions")
        defer { _ = posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawn_file_actions_adddup2(&actions, lock, STDIN_FILENO), "pass the transaction lock")
        try check(posix_spawn_file_actions_adddup2(&actions, writer, STDOUT_FILENO), "pass the readiness pipe")
        try check(posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0), "detach stderr")
        try check(posix_spawn_file_actions_addclose(&actions, reader), "close the pipe reader in the child")
        try check(posix_spawn_file_actions_addclose(&actions, writer), "close the extra pipe writer in the child")

        let strings: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        defer {
            for case let string? in strings { free(UnsafeMutableRawPointer(string)) }
        }
        guard strings.allSatisfy({ $0 != nil }), let path = strings.first ?? nil else {
            throw LabFailure("Could not allocate arguments for the SMC watchdog.")
        }
        var argv = strings + [nil]
        var environment: [UnsafeMutablePointer<CChar>?] = [nil]
        var child: pid_t = 0
        let result = argv.withUnsafeMutableBufferPointer { arguments in
            environment.withUnsafeMutableBufferPointer { variables in
                posix_spawn(&child, UnsafePointer(path), &actions, nil, arguments.baseAddress!, variables.baseAddress!)
            }
        }
        try check(result, "spawn the SMC watchdog")
        return child
    }

    private static func check(_ code: Int32, _ step: String) throws {
        guard code == 0 else {
            throw LabFailure("Could not \(step) for the SMC watchdog (errno \(code)).")
        }
    }
}
