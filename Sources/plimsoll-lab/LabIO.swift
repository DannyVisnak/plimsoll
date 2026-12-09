import Darwin
import Foundation
import MachO

struct LabFailure: LocalizedError {
    let message: String
    let status: Int32

    init(_ message: String, status: Int32 = 4) {
        self.message = message
        self.status = status
    }

    var errorDescription: String? { message }
}

func labError(_ message: String) {
    // Refusals and errors are reported on one line, including OS-provided details.
    let line = message.split(whereSeparator: \.isNewline).joined(separator: " ")
    fputs(line + "\n", stderr)
}

func show<T: Encodable>(_ value: T, json: Bool, text: () -> String) throws {
    if json {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        print(String(decoding: data, as: UTF8.self))
    } else {
        print(text())
    }
}

func display<T>(_ value: T?) -> String {
    value.map { String(describing: $0) } ?? "unavailable"
}

func runningLabExecutableURL() -> URL? {
    var size = UInt32(PATH_MAX)
    var buffer = [CChar](repeating: 0, count: Int(size))
    let result = buffer.withUnsafeMutableBufferPointer { path in
        _NSGetExecutablePath(path.baseAddress!, &size)
    }
    if result != 0 {
        guard Int(size) > buffer.count else { return nil }
        buffer = [CChar](repeating: 0, count: Int(size))
        let retry = buffer.withUnsafeMutableBufferPointer { path in
            _NSGetExecutablePath(path.baseAddress!, &size)
        }
        guard retry == 0 else { return nil }
    }
    let path = buffer.withUnsafeBufferPointer { String(validatingUTF8: $0.baseAddress!) }
    guard let path = path, !path.isEmpty else { return nil }
    let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
}

final class LabRecordLock {
    let handle: FileHandle

    init(descriptor: Int32) {
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }
}

enum LabRecordLockAttempt {
    case missing
    case busy
    case acquired(LabRecordLock)
}

struct LabStateDirectory {
    let directory: URL
    let recordName: String
    private let owner: uid_t

    private var lockPath: String { directory.appendingPathComponent("transaction.lock").path }
    var recordPath: String { directory.appendingPathComponent(recordName).path }

    static func smc() throws -> LabStateDirectory {
        try LabStateDirectory(
            directory: URL(fileURLWithPath: "/var/db/plimsoll-lab", isDirectory: true),
            recordName: "hold.json", owner: 0, mode: 0o755
        )
    }

    static func mcl() throws -> LabStateDirectory {
        let applicationSupport = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
        try FileManager.default.createDirectory(at: applicationSupport, withIntermediateDirectories: true)
        return try LabStateDirectory(
            directory: applicationSupport.appendingPathComponent("plimsoll-lab", isDirectory: true),
            recordName: "mcl.json", owner: geteuid(), mode: 0o700
        )
    }

    private init(directory: URL, recordName: String, owner: uid_t, mode: mode_t) throws {
        self.directory = directory
        self.recordName = recordName
        self.owner = owner

        let path = directory.path
        if mkdir(path, mode) == 0 {
            guard chmod(path, mode) == 0 else { throw Self.fileError("Could not set permissions on", path) }
        } else if errno != EEXIST {
            throw Self.fileError("Could not create", path)
        }

        var info = stat()
        guard lstat(path, &info) == 0 else { throw Self.fileError("Could not inspect", path) }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              info.st_uid == owner, info.st_mode & 0o022 == 0 else {
            throw LabFailure("State directory must be owned by uid \(owner) and protected from other writers: \(path)")
        }
    }

    func acquireLock() throws -> LabRecordLock {
        let fd = open(lockPath, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.fileError("Could not open", lockPath) }
        do {
            _ = try regularFile(fd, path: lockPath)
            return try takeLock(fd)
        } catch {
            _ = close(fd)
            throw error
        }
    }

    private func takeLock(_ fd: Int32) throws -> LabRecordLock {
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK {
                throw LabFailure("Another lab operation holds the lock for \(recordName).")
            }
            throw Self.fileError("Could not lock", lockPath)
        }
        // Closing the descriptor releases the lock only after any inherited
        // duplicate closes. Explicit LOCK_UN would unlock a running child too.
        return LabRecordLock(descriptor: fd)
    }

    func requireInheritedLock(worker: String = "PowerUI worker") throws {
        let failure = LabFailure("The \(worker) requires the parent transaction lock.")
        let inherited = try regularFile(STDIN_FILENO, path: lockPath)
        let probe = open(lockPath, O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard probe >= 0 else { throw failure }
        defer { _ = close(probe) }
        let current = try regularFile(probe, path: lockPath)
        // An independent open must conflict with the parent's lock. The
        // descriptor duplicated into stdin must refer to that locked open.
        guard current.st_dev == inherited.st_dev, current.st_ino == inherited.st_ino,
              flock(probe, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK,
              flock(STDIN_FILENO, LOCK_EX | LOCK_NB) == 0 else {
            throw failure
        }
    }

    func recordExists() throws -> Bool {
        var info = stat()
        if lstat(recordPath, &info) == 0 { return true }
        guard errno == ENOENT else { throw Self.fileError("Could not inspect", recordPath) }
        return false
    }

    func requireNoRecord(recovery: String) throws {
        if try recordExists() {
            throw LabFailure("A recovery record already exists. Run \(recovery).")
        }
    }

    func tryLockRecord() throws -> LabRecordLockAttempt {
        let fd = open(recordPath, O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0, errno == ENOENT { return .missing }
        guard fd >= 0 else { throw Self.fileError("Could not open", recordPath) }
        do {
            _ = try regularFile(fd, path: recordPath)
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { return .acquired(LabRecordLock(descriptor: fd)) }
            guard errno == EWOULDBLOCK else { throw Self.fileError("Could not lock", recordPath) }
            _ = close(fd)
            return .busy
        } catch {
            _ = close(fd)
            throw error
        }
    }

    func createRecord<T: Encodable>(_ record: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(record)

        let temporaryPath = directory.appendingPathComponent(".\(recordName).\(UUID().uuidString)").path
        let fd = open(temporaryPath, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Self.fileError("Could not create", temporaryPath) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { _ = unlink(temporaryPath) }

        try handle.write(contentsOf: data)
        try handle.synchronize()
        // Publish the complete file without replacing an earlier recovery record.
        guard link(temporaryPath, recordPath) == 0 else { throw Self.fileError("Could not publish", recordPath) }

        let dirFD = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dirFD >= 0 else { throw Self.fileError("Could not open", directory.path) }
        defer { _ = close(dirFD) }
        guard fsync(dirFD) == 0 else { throw Self.fileError("Could not synchronize", directory.path) }
    }

    func readRecord<T: Decodable>(as type: T.Type) throws -> T {
        let fd = open(recordPath, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Self.fileError("Could not open", recordPath) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let info = try regularFile(fd, path: recordPath)
        guard (1...65536).contains(info.st_size) else {
            throw LabFailure("Invalid recovery record length: \(recordPath)")
        }
        let data = try handle.readToEnd() ?? Data()
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: data)
    }

    func removeRecord() throws {
        if unlink(recordPath) != 0, errno != ENOENT {
            throw Self.fileError("Could not remove", recordPath)
        }
    }

    private func regularFile(_ fd: Int32, path: String) throws -> stat {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw Self.fileError("Could not inspect", path) }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              info.st_uid == owner, info.st_mode & 0o022 == 0 else {
            throw LabFailure("Expected a regular file owned by uid \(owner) and protected from other writers: \(path)")
        }
        return info
    }

    private static func fileError(_ message: String, _ path: String) -> LabFailure {
        let code = errno
        return LabFailure("\(message) \(path): \(String(cString: strerror(code)))")
    }
}
