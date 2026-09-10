import Foundation

/// The result of asking a machine to run one argv.
public enum CommandOutcome: Sendable {
    case ran(CommandResult)
    /// The command never reached a shell on the target: the local process failed to spawn, or our
    /// own deadline expired. A remote command exiting 255 is `.ran(255)` and is NOT disambiguated —
    /// both roads lead to "domain not enumerated", and the handshake supplies the discriminator at
    /// connection granularity, which is where it belongs.
    case transportFailure(String)

    public var result: CommandResult? {
        switch self {
        case .ran(let result): return result
        case .transportFailure: return nil
        }
    }

    /// The words to show a human. Never pattern-matched, only displayed.
    public var message: String {
        switch self {
        case .ran(let result): return result.message
        case .transportFailure(let diagnostic): return diagnostic
        }
    }
}

/// How this host gets root. Decided once by the handshake, never guessed per call.
public enum PrivilegeEscalation: Hashable, Sendable {
    case notNeeded
    case alreadyRoot
    case sudoNonInteractive(sudoPath: String)
    case unavailable(reason: String)
}

/// Transports one argv to *a machine*. Knows nothing about launchd, systemd or cron.
public protocol CommandRunning: Sendable {
    var hostID: HostID { get }
    /// `executable` is always an absolute path on the TARGET machine. Resolving a bare tool name is
    /// the handshake's job; a remote PATH is no more contractual than a remote output format.
    func run(executable: String, arguments: [String], deadline: Duration) async -> CommandOutcome
    func runPrivileged(executable: String, arguments: [String], deadline: Duration) async
        -> CommandOutcome
}

/// This Mac. The only conformer that does not go through ssh.
public struct LocalRunner: CommandRunning {
    public var hostID: HostID { .local }

    public init() {}

    public func run(executable: String, arguments: [String], deadline: Duration) async
        -> CommandOutcome
    {
        let result = await Subprocess.run(
            executable: executable, arguments: arguments, deadline: deadline)
        // -1 is a spawn failure and -2 is our own deadline: in neither case did the command reach
        // the machine, so neither may be reported as an exit status the tool chose.
        if result.exitCode == Subprocess.spawnFailureExitCode
            || result.exitCode == Subprocess.timeoutExitCode
        {
            return .transportFailure(result.stderr)
        }
        return .ran(result)
    }

    /// The deadline is deliberately NOT applied here. `osascript` puts up an authorization dialog
    /// paced by a human; bounding it would cancel the user's own prompt after twenty seconds. The
    /// parameter stays in the signature because one seam serves every host.
    public func runPrivileged(executable: String, arguments: [String], deadline: Duration) async
        -> CommandOutcome
    {
        let command = ([executable] + arguments).map(Subprocess.singleQuote).joined(separator: " ")
        let script =
            "do shell script \(Subprocess.appleScriptString(command)) "
            + "with prompt \(Subprocess.appleScriptString("LaunchDeck needs administrator rights.")) "
            + "with administrator privileges"
        let result = await Subprocess.run(
            executable: "/usr/bin/osascript", arguments: ["-e", script])
        if result.exitCode == Subprocess.spawnFailureExitCode {
            return .transportFailure(result.stderr)
        }
        return .ran(result)
    }
}
