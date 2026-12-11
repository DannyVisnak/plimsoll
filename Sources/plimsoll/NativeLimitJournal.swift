import Darwin
import Foundation

struct NativeLimitJournal {
    enum Failure: Error {
        case busy, missingLock, inaccessible, invalidRecord
    }

    struct Snapshot: Codable {
        let record: NativeLimitRecord
        let revision: UUID
        fileprivate let machineBinding: String
    }

    private let directory: URL
    private let machineBinding: String?
    private var recordPath: String { directory.appendingPathComponent("charge-limit.json").path }
    private var lockPath: String { directory.appendingPathComponent("transaction.lock").path }

    static let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library", isDirectory: true)
        .appendingPathComponent("Application Support", isDirectory: true)
        .appendingPathComponent("Plimsoll", isDirectory: true)

    init?(at directory: URL, create: Bool, machineBinding: String?) throws {
        self.directory = directory
        self.machineBinding = machineBinding
        var info = stat()
        if lstat(directory.path, &info) != 0 {
            guard errno == ENOENT else { throw Failure.inaccessible }
            guard create else { return nil }
            let parent = directory.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            if mkdir(directory.path, 0o700) == 0 {
                try Self.syncDirectory(parent.path)
            } else if errno != EEXIST {
                throw Failure.inaccessible
            }
            guard lstat(directory.path, &info) == 0 else { throw Failure.inaccessible }
        }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), info.st_uid == geteuid(),
              info.st_mode & 0o077 == 0 else { throw Failure.inaccessible }
    }

    func withLock<T>(create: Bool, _ operation: () throws -> T) throws -> T {
        let flags = O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | (create ? O_CREAT : 0)
        let fd = open(lockPath, flags, 0o600)
        if fd < 0 && !create && errno == ENOENT { throw Failure.missingLock }
        guard fd >= 0 else { throw Failure.inaccessible }
        defer { _ = close(fd) }
        _ = try regularFile(fd)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw errno == EWOULDBLOCK ? Failure.busy : Failure.inaccessible
        }
        return try operation()
    }

    static func matches(_ expected: UUID?, stored: Snapshot?) -> Bool {
        guard let expected = expected else { return true }
        return stored?.revision == expected
    }

    func read() throws -> Snapshot? {
        let fd = open(recordPath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw Failure.invalidRecord }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let info = try regularFile(fd)
        guard let binding = machineBinding, (1...4096).contains(info.st_size),
              let data = try file.read(upToCount: 4097), data.count == Int(info.st_size),
              let saved = try? JSONDecoder().decode(Snapshot.self, from: data),
              saved.machineBinding == binding, saved.record.isValid else { throw Failure.invalidRecord }
        return saved
    }

    func save(_ record: NativeLimitRecord) throws {
        guard let binding = machineBinding, record.isValid else { throw Failure.invalidRecord }
        _ = try read()
        let data = try JSONEncoder().encode(Snapshot(record: record, revision: UUID(), machineBinding: binding))
        let temporaryPath = directory.appendingPathComponent(".charge-limit.\(UUID().uuidString)").path
        let fd = open(temporaryPath, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Failure.inaccessible }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { _ = unlink(temporaryPath) }
        try file.write(contentsOf: data)
        try file.synchronize()
        guard rename(temporaryPath, recordPath) == 0 else { throw Failure.inaccessible }
        try Self.syncDirectory(directory.path)
    }

    func clear() throws {
        guard try read() != nil else { throw Failure.invalidRecord }
        guard unlink(recordPath) == 0 else { throw Failure.inaccessible }
        try Self.syncDirectory(directory.path)
    }

    private func regularFile(_ fd: Int32) throws -> stat {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_mode & 0o077 == 0,
              info.st_nlink == 1 else { throw Failure.inaccessible }
        return info
    }

    private static func syncDirectory(_ path: String) throws {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.inaccessible }
        defer { _ = close(fd) }
        guard fsync(fd) == 0 else { throw Failure.inaccessible }
    }
}
