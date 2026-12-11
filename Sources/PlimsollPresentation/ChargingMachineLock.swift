import Darwin
import Foundation

// A kernel advisory lock on one inode shared by cooperating local accounts.
// Closing the worker's descriptor releases the lock, including after a crash.
package struct ChargingMachineLock {
    package enum Failure: Error {
        case busy, unavailable
    }

    private let descriptor: Int32
    private let path: String

    package static func withLock<T>(at url: URL? = nil, _ operation: (Self) throws -> T) throws -> T {
        if let url = url { return try withFileLock(at: url, operation) }
        let shared = URL(fileURLWithPath: "/Users/Shared", isDirectory: true)
        var info = stat()
        let sharedMode = mode_t(S_ISVTX | S_IWOTH | S_IXOTH)
        guard lstat(shared.path, &info) == 0, info.st_uid == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), info.st_mode & sharedMode == sharedMode else {
            throw Failure.unavailable
        }
        return try withFileLock(at: shared.appendingPathComponent(".io.github.dannyvnak.plimsoll.lock"), operation)
    }

    private static func withFileLock<T>(at url: URL, _ operation: (Self) throws -> T) throws -> T {
        let path = url.path
        let flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC
        let descriptor = open(path, flags | O_CREAT | O_EXCL, 0o644)
        let fd: Int32
        if descriptor >= 0 {
            guard fchmod(descriptor, 0o644) == 0 else {
                _ = close(descriptor)
                throw Failure.unavailable
            }
            fd = descriptor
        } else {
            guard errno == EEXIST else { throw Failure.unavailable }
            fd = open(path, flags)
        }
        guard fd >= 0 else { throw Failure.unavailable }
        defer { _ = close(fd) }

        let lock = Self(descriptor: fd, path: path)
        try lock.validate()
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw errno == EWOULDBLOCK ? Failure.busy : Failure.unavailable
        }
        try lock.validate()
        return try operation(lock)
    }

    package func validate() throws {
        var opened = stat()
        var current = stat()
        guard fstat(descriptor, &opened) == 0, lstat(path, &current) == 0,
              opened.st_dev == current.st_dev, opened.st_ino == current.st_ino,
              opened.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), opened.st_mode & 0o7777 == 0o644,
              opened.st_nlink == 1, opened.st_size == 0 else { throw Failure.unavailable }
    }
}
