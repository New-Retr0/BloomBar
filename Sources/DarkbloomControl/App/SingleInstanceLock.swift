import Foundation
import Darwin

/// A cross-process lock so a stale relaunch can't start a second controller
/// (second poller, second status item). Held for the life of the process.
final class SingleInstanceLock {
    private var descriptor: Int32 = -1

    init?(directory: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = directory.appendingPathComponent("controller.lock").path
        // O_CLOEXEC matters: without it every child the app spawns (the provider wrapper, a model download)
        // inherits this descriptor, and an flock is held while ANY process keeps it open. A long download would
        // then keep the lock after the app quits, and the relaunched app would silently refuse to start.
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return nil }
        descriptor = fd
    }

    deinit {
        if descriptor >= 0 { flock(descriptor, LOCK_UN); close(descriptor) }
    }
}
