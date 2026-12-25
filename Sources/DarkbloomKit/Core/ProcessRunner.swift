import Foundation
import Darwin

public struct CommandResult: Sendable {
    public let output: String
    public let exitCode: Int32
    public let timedOut: Bool
    public let wasCancelled: Bool

    public var succeeded: Bool { exitCode == 0 && !timedOut && !wasCancelled }

    public init(output: String, exitCode: Int32, timedOut: Bool = false, wasCancelled: Bool = false) {
        self.output = output
        self.exitCode = exitCode
        self.timedOut = timedOut
        self.wasCancelled = wasCancelled
    }
}

/// Runs a local executable with an argument array (never a shell), a hard
/// timeout, bounded output, line-by-line progress and cooperative cancellation.
///
/// The child is created with `posix_spawn` + `POSIX_SPAWN_SETPGROUP`, so it is
/// its own process-group leader from the first instruction. A timeout or cancel
/// therefore signals the whole group — the wrapper *and* anything it launched
/// (curl, benchmarks) — with no window in which the group doesn't exist yet.
public final class ProcessRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var activeTokens: [pid_t: CancelToken] = [:]
    private let maxOutputBytes: Int

    public init(maxOutputBytes: Int = 8 * 1024 * 1024) {
        self.maxOutputBytes = maxOutputBytes
    }

    /// Terminates every command this runner is currently executing. It never
    /// targets launchd jobs or the signed provider itself.
    public func cancelActive() {
        // Goes through each run's token so the run reports `wasCancelled` (a neutral
        // outcome), not a mysterious exit 143.
        let tokens = lock.withLock { Array(activeTokens.values) }
        for token in tokens { token.cancel() }
    }

    public func run(executable: URL,
                    arguments: [String],
                    environment: [String: String] = [:],
                    currentDirectory: URL? = nil,
                    timeout: TimeInterval,
                    onLine: (@Sendable (String) -> Void)? = nil) async -> CommandResult {
        let cancel = CancelToken()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<CommandResult, Never>) in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: self.runBlocking(executable: executable, arguments: arguments,
                                                                    environment: environment,
                                                                    currentDirectory: currentDirectory,
                                                                    timeout: timeout, onLine: onLine, cancel: cancel))
                }
            }
        } onCancel: {
            cancel.cancel()
        }
    }

    // MARK: - Internals

    /// Bridges Swift task cancellation to the blocking supervisor loop.
    private final class CancelToken: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        private var group: pid_t = 0
        var isCancelled: Bool { lock.withLock { flag } }

        func attach(group: pid_t) {
            let already = lock.withLock { self.group = group; return flag }
            if already { _ = kill(-group, SIGTERM) }
        }
        func cancel() {
            let group = lock.withLock { flag = true; return self.group }
            if group > 0 { _ = kill(-group, SIGTERM) }
        }
    }

    final class Output {
        private let limit: Int
        private var data = Data()
        private var truncated = false
        // Keep bytes across pipe reads so a split UTF-8 scalar is decoded only
        // when its line ends. A single unterminated line must also stay bounded.
        private let previewBytes = 4096
        private var pending: [UInt8] = []
        init(limit: Int) { self.limit = max(1, limit) }

        func append(_ chunk: ArraySlice<UInt8>, onLine: (@Sendable (String) -> Void)?) {
            if data.count < limit {
                let room = limit - data.count
                data.append(contentsOf: chunk.prefix(room))
                if chunk.count > room { truncated = true }
            } else { truncated = true }
            guard let onLine else { return }
            guard let end = chunk.lastIndex(of: 0x0A) else {
                pending.append(contentsOf: chunk.prefix(previewBytes - pending.count))
                return
            }

            // Only the last eight nonempty lines in a burst reach the UI.
            // Walk backwards so skipped lines cost no decoding or allocation.
            var remaining = chunk[..<end]
            var lines: [ArraySlice<UInt8>] = []
            while lines.count < 8, let split = remaining.lastIndex(of: 0x0A) {
                let line = remaining[(split + 1)...]
                if !line.isEmpty { lines.append(line.prefix(previewBytes)) }
                remaining = remaining[..<split]
            }
            if lines.count < 8 {
                pending.append(contentsOf: remaining.prefix(previewBytes - pending.count))
                flush(onLine: onLine)
            } else {
                pending.removeAll(keepingCapacity: true)
            }
            for line in lines.reversed() {
                onLine(String(String(decoding: line, as: UTF8.self).prefix(240)))
            }
            pending.append(contentsOf: chunk[(end + 1)...].prefix(previewBytes))
        }

        func flush(onLine: (@Sendable (String) -> Void)?) {
            if !pending.isEmpty { onLine?(String(String(decoding: pending, as: UTF8.self).prefix(240))) }
            pending.removeAll(keepingCapacity: true)
        }

        var text: String {
            let value = String(decoding: data, as: UTF8.self)
            return truncated ? value + "\n[output truncated]" : value
        }
    }

    private func runBlocking(executable: URL, arguments: [String], environment: [String: String],
                             currentDirectory: URL?, timeout: TimeInterval,
                             onLine: (@Sendable (String) -> Void)?, cancel: CancelToken) -> CommandResult {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return CommandResult(output: "Could not create a pipe.", exitCode: -1) }
        let readFD = fds[0], writeFD = fds[1]
        _ = fcntl(readFD, F_SETFD, FD_CLOEXEC)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, writeFD, 1)
        posix_spawn_file_actions_adddup2(&actions, writeFD, 2)
                if let currentDirectory { posix_spawn_file_actions_addchdir_np(&actions, currentDirectory.path) }

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // CLOEXEC_DEFAULT: the child gets stdin/stdout/stderr and nothing else — no inherited lock files, sockets or
        // database handles from this process, whatever opened them.
        // New process group led by the child, with signal handling reset: dispositions
        // like "ignore SIGTERM" are inherited across exec and would make the child
        // immune to cancel/timeout.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attributes, 0)
        var allSignals = sigset_t(); sigfillset(&allSignals)
        posix_spawnattr_setsigdefault(&attributes, &allSignals)
        var noSignals = sigset_t(); sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)

        var env = ProcessInfo.processInfo.environment
        for (key, value) in environment { env[key] = value }
        let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        let envp = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }

        var pid: pid_t = 0
        let spawnStatus = posix_spawn(&pid, executable.path, &actions, &attributes, argv, envp)
        close(writeFD)
        guard spawnStatus == 0 else {
            close(readFD)
            return CommandResult(output: String(cString: strerror(spawnStatus)), exitCode: -1)
        }
        lock.withLock { activeTokens[pid] = cancel }
        cancel.attach(group: pid)
        _ = fcntl(readFD, F_SETFL, fcntl(readFD, F_GETFL) | O_NONBLOCK)

        let output = Output(limit: maxOutputBytes)
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var reachedEOF = false
        func drain() {
            while !reachedEOF {
                let count = read(readFD, &buffer, buffer.count)
                if count == 0 { reachedEOF = true }
                guard count > 0 else { break }
                output.append(buffer[..<count], onLine: onLine)
            }
        }

        var status: Int32 = 0
        var exited = false
        var timedOut = false
        let deadline = Date().addingTimeInterval(timeout)
        var pollFD = pollfd(fd: readFD, events: Int16(POLLIN), revents: 0)
        var cancelEscalation: Date?
        var eofDelay: TimeInterval = 0.001
        while !exited {
            if reachedEOF {
                // POLLHUP remains readable forever. A child can close both streams long
                // before it exits, so back off instead of spinning while still enforcing deadlines.
                Thread.sleep(forTimeInterval: eofDelay)
                eofDelay = min(0.04, eofDelay * 2)
            } else if poll(&pollFD, 1, 40) > 0 {
                drain()
            }
            if waitpid(pid, &status, WNOHANG) == pid { exited = true; break }
            // Cancel sends SIGTERM (from the token); anything that ignores it gets SIGKILL.
            if cancel.isCancelled {
                if let due = cancelEscalation { if Date() >= due { _ = kill(-pid, SIGKILL) } }
                else { cancelEscalation = Date().addingTimeInterval(0.5) }
            }
            if !timedOut, Date() >= deadline {
                timedOut = true
                _ = kill(-pid, SIGTERM)
                let grace = Date().addingTimeInterval(0.4)
                while Date() < grace, waitpid(pid, &status, WNOHANG) != pid { Thread.sleep(forTimeInterval: 0.02) }
                if kill(pid, 0) == 0 { _ = kill(-pid, SIGKILL); waitpid(pid, &status, 0) }
                exited = true
            }
        }
        drain()
        output.flush(onLine: onLine)
        close(readFD)

        let cancelled = cancel.isCancelled
        // A stopped/cancelled run must not leave stragglers; a normal run may
        // legitimately leave detached helpers, so it is not swept.
        if timedOut || cancelled { _ = kill(-pid, SIGKILL) }
        lock.withLock { _ = activeTokens.removeValue(forKey: pid) }

        let signal = status & 0x7f
        let code: Int32 = signal == 0 ? (status >> 8) & 0xff : 128 + signal
        return CommandResult(output: output.text, exitCode: code, timedOut: timedOut, wasCancelled: cancelled)
    }
}
