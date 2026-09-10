import Foundation

public struct CommandResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public var succeeded: Bool { exitCode == 0 }
    /// launchctl puts its diagnostics on either stream depending on the subcommand.
    public var message: String {
        let combined = (stderr + "\n" + stdout).trimmingCharacters(in: .whitespacesAndNewlines)
        return combined.isEmpty ? "exit \(exitCode)" : combined
    }
}

/// The seam. Every `launchctl` invocation goes through here so the parsers can be tested
/// against captured fixtures instead of the live machine.
public protocol LaunchctlRunning: Sendable {
    func run(_ arguments: [String]) async -> CommandResult
    /// Runs with administrator rights (one authorization prompt per call).
    func runPrivileged(_ arguments: [String], prompt: String) async -> CommandResult
    /// Runs several invocations under a *single* authorization. Credentials do not cache
    /// across `osascript` processes, so a privileged reload issued as separate calls would
    /// ask for the password once per step. The result is the last invocation's.
    func runPrivilegedSequence(_ invocations: [[String]], prompt: String) async -> CommandResult
}

extension LaunchctlRunning {
    /// Test doubles get the honest sequential behaviour for free; only the real
    /// implementation needs to care about how many prompts that would cost.
    public func runPrivilegedSequence(_ invocations: [[String]], prompt: String) async
        -> CommandResult
    {
        var last = CommandResult(exitCode: 0, stdout: "", stderr: "")
        for invocation in invocations {
            last = await runPrivileged(invocation, prompt: prompt)
        }
        return last
    }
}

public struct SystemLaunchctl: LaunchctlRunning {
    private let executable: String

    public init(executable: String = "/bin/launchctl") {
        self.executable = executable
    }

    public func run(_ arguments: [String]) async -> CommandResult {
        await Subprocess.run(executable: executable, arguments: arguments)
    }

    public func runPrivileged(_ arguments: [String], prompt: String) async -> CommandResult {
        await runPrivilegedSequence([arguments], prompt: prompt)
    }

    public func runPrivilegedSequence(_ invocations: [[String]], prompt: String) async
        -> CommandResult
    {
        // `do shell script ... with administrator privileges` is the only route that gets a
        // real authorization dialog without shipping a privileged helper tool.
        //
        // Joined with `;` rather than `&&`: a reload's `bootout` legitimately fails when the
        // service is not currently loaded, and the bootstrap must still run. The shell's exit
        // status is the last command's, which is the one whose success we report.
        let command =
            invocations
            .map { ([executable] + $0).map(Subprocess.singleQuote).joined(separator: " ") }
            .joined(separator: "; ")
        let script =
            "do shell script \(Subprocess.appleScriptString(command)) "
            + "with prompt \(Subprocess.appleScriptString(prompt)) with administrator privileges"
        return await Subprocess.run(
            executable: "/usr/bin/osascript", arguments: ["-e", script])
    }
}

public enum Subprocess {
    /// The local process could not be spawned at all.
    public static let spawnFailureExitCode: Int32 = -1
    /// Our own `deadline` expired. Distinct from every status a tool can choose for itself.
    public static let timeoutExitCode: Int32 = -2

    /// `deadline` defaults to nil — unbounded. The privileged path goes through an `osascript`
    /// authorization dialog that a human legitimately leaves sitting for minutes, so a bound is
    /// something a caller opts into, never something it inherits.
    public static func run(
        executable: String, arguments: [String], deadline: Duration? = nil
    ) async -> CommandResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(filePath: executable)
                process.arguments = arguments
                let out = Pipe()
                let err = Pipe()
                process.standardOutput = out
                process.standardError = err
                do {
                    try process.run()
                } catch {
                    continuation.resume(
                        returning: CommandResult(
                            exitCode: spawnFailureExitCode, stdout: "",
                            stderr: error.localizedDescription))
                    return
                }

                // Both pipes are drained concurrently. Read sequentially, a child that fills the
                // 64 KB stderr buffer while stdout is still open deadlocks: we wait on stdout, it
                // waits on stderr. `systemctl show` over ssh emits ~32 KB per chunk and is the
                // realistic trigger.
                let outHandle = out.fileHandleForReading
                let errHandle = err.fileHandleForReading
                // Chunked rather than `readDataToEndOfFile`, so a deadline finds what the child
                // already printed in hand: that output must not be lost waiting for an
                // end-of-file a surviving grandchild is holding open.
                let output = OutputBox()
                let reads = DispatchGroup()
                DispatchQueue.global(qos: .userInitiated).async(group: reads) {
                    while case let chunk = outHandle.availableData, !chunk.isEmpty {
                        output.appendStdout(chunk)
                    }
                }
                DispatchQueue.global(qos: .userInitiated).async(group: reads) {
                    while case let chunk = errHandle.availableData, !chunk.isEmpty {
                        output.appendStderr(chunk)
                    }
                }

                let bound = deadline.map { limit -> Deadline in
                    let bound = Deadline(pid: process.processIdentifier)
                    bound.arm(after: seconds(of: limit))
                    return bound
                }

                process.waitUntilExit()
                bound?.childWasReaped()
                let expired = bound?.hasExpired ?? false
                if expired {
                    // Deliberately a BOUNDED wait. Killing a shell does not kill the grandchildren
                    // holding its pipes, so an unbounded wait here would make a 20-second deadline
                    // return whenever the slowest orphan happened to exit — which is the hang the
                    // deadline exists to prevent.
                    _ = reads.wait(timeout: .now() + 0.5)
                } else {
                    reads.wait()  // the reads end when the child's ends of both pipes close
                }

                if expired, let deadline {
                    // Never `terminationStatus` on this path: it is signal 9, which would read as
                    // a decision the tool made. The partial stdout is kept — it is often the whole
                    // diagnosis.
                    continuation.resume(
                        returning: CommandResult(
                            exitCode: timeoutExitCode, stdout: output.stdoutString,
                            stderr: "timed out after \(deadline)"))
                    return
                }
                continuation.resume(
                    returning: CommandResult(
                        exitCode: process.terminationStatus,
                        stdout: output.stdoutString,
                        stderr: output.stderrString))
            }
        }
    }

    private static func seconds(of duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) * 1e-18
    }

    /// Two queues write these, one queue reads them; `Data` and `Bool` are not safe to share
    /// otherwise.
    private final class OutputBox: @unchecked Sendable {
        private let lock = NSLock()
        private var out = Data()
        private var err = Data()
        func appendStdout(_ data: Data) { lock.withLock { out.append(data) } }
        func appendStderr(_ data: Data) { lock.withLock { err.append(data) } }
        var stdoutString: String { lock.withLock { String(decoding: out, as: UTF8.self) } }
        var stderrString: String { lock.withLock { String(decoding: err, as: UTF8.self) } }
    }

    /// Bounds one child's lifetime. `Process.terminate()` is deliberately unused: it traps once
    /// the child has been reaped, and `isRunning` is a race rather than a guard.
    private final class Deadline: @unchecked Sendable {
        private let lock = NSLock()
        private let pid: pid_t
        private var reaped = false
        private var expired = false
        private var pending: [DispatchWorkItem] = []

        init(pid: pid_t) { self.pid = pid }

        func arm(after seconds: Double) {
            let terminate = DispatchWorkItem { [self] in
                signalIfAlive(SIGTERM, marksExpiry: true)
                // 250 ms of grace, then the guarantee.
                let escalate = DispatchWorkItem { [self] in
                    signalIfAlive(SIGKILL, marksExpiry: false)
                }
                lock.withLock { pending.append(escalate) }
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.25, execute: escalate)
            }
            lock.withLock { pending.append(terminate) }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: terminate)
        }

        /// Once `waitUntilExit` has reaped the child the kernel may hand that pid to somebody
        /// else, so nothing may signal it again. Taking the same lock the signals take is what
        /// makes that a guarantee rather than a narrow window.
        func childWasReaped() {
            let outstanding: [DispatchWorkItem] = lock.withLock {
                reaped = true
                defer { pending.removeAll() }
                return pending
            }
            for item in outstanding { item.cancel() }
        }

        /// True only when we actually signalled a living child — a child that exited on its own a
        /// moment before the timer must not be reported as timed out.
        var hasExpired: Bool { lock.withLock { expired } }

        private func signalIfAlive(_ signal: Int32, marksExpiry: Bool) {
            lock.withLock {
                guard !reaped else { return }
                if marksExpiry { expired = true }
                kill(pid, signal)  // ESRCH is a success: the child is already gone
            }
        }
    }

    public static func singleQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func appleScriptString(_ s: String) -> String {
        let escaped =
            s
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
