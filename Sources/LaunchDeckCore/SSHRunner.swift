import Foundation

/// Carries one argv to a machine over `/usr/bin/ssh`.
///
/// Authentication is the user's ssh agent, keys and `~/.ssh/config`, exactly as their shell
/// already uses them. There is no password path at all: no `sshpass`, no askpass helper, no pty
/// (so nothing on the far side can prompt), no Keychain entry, and no `StrictHostKeyChecking`
/// override — overriding the user's host-key policy from a GUI is a security downgrade they did
/// not ask for, and an unknown key surfaces as a failure telling them to accept it in Terminal.
public struct SSHRunner: CommandRunning {
    public static let defaultSSHPath = "/usr/bin/ssh"

    public let alias: String
    public let options: SSHOptions
    /// Decided once by ``HostHandshake``, never guessed per call. The default refuses: a runner
    /// built before the handshake has completed has no business escalating anything.
    public let escalation: PrivilegeEscalation
    public let sshPath: String

    private let spawn: @Sendable (String, [String], Duration) async -> CommandResult

    public var hostID: HostID { .remote(alias: alias) }

    public init(
        alias: String,
        options: SSHOptions = SSHOptions(),
        escalation: PrivilegeEscalation = .unavailable(
            reason: "LaunchDeck has not finished checking this host's connection yet."),
        sshPath: String = SSHRunner.defaultSSHPath
    ) {
        self.init(
            alias: alias, options: options, escalation: escalation, sshPath: sshPath,
            spawn: { executable, arguments, deadline in
                await Subprocess.run(
                    executable: executable, arguments: arguments, deadline: deadline)
            })
    }

    init(
        alias: String,
        options: SSHOptions,
        escalation: PrivilegeEscalation,
        sshPath: String,
        spawn: @escaping @Sendable (String, [String], Duration) async -> CommandResult
    ) {
        self.alias = alias
        self.options = options
        self.escalation = escalation
        self.sshPath = sshPath
        self.spawn = spawn
    }

    public func run(executable: String, arguments: [String], deadline: Duration) async
        -> CommandOutcome
    {
        await send(
            remoteCommand: RemoteCommand.string(executable: executable, arguments: arguments),
            deadline: deadline)
    }

    public func runPrivileged(executable: String, arguments: [String], deadline: Duration) async
        -> CommandOutcome
    {
        switch escalation {
        case .notNeeded, .alreadyRoot:
            // Nothing to escalate. Prefixing `sudo` blindly would break every privileged operation
            // on a host that has no sudo binary at all, which is not theoretical.
            return await run(executable: executable, arguments: arguments, deadline: deadline)
        case .sudoNonInteractive(let sudoPath):
            // `-n` never prompts by construction; `--` stops sudo eating a `-`-prefixed argument.
            return await send(
                remoteCommand: RemoteCommand.string(
                    executable: sudoPath, arguments: ["-n", "--", executable] + arguments),
                deadline: deadline)
        case .unavailable(let reason):
            // Refused here, before any argv is built, so the user reads an explanation instead of
            // a confusing remote error. Reported as a transport failure because that is literally
            // what happened: nothing reached a shell on the far side.
            return .transportFailure(reason)
        }
    }

    private func send(remoteCommand: String, deadline: Duration) async -> CommandOutcome {
        let outcome = await invoke(
            options: options, remoteCommand: remoteCommand, deadline: deadline)
        guard let controlPath = options.controlPath, isRetriable(outcome) else { return outcome }

        // A multiplexed invocation has one failure mode an unmultiplexed one does not: a socket
        // left behind by a connection the far side has since rebooted away. Tear it down and try
        // once more without multiplexing. ONCE — a loop against a host that is genuinely down
        // costs the user a spinner per attempt and tells them nothing new.
        _ = await spawn(
            sshPath, ["-O", "exit", "-o", "ControlPath=\(controlPath)", "--", alias], deadline)
        var direct = options
        direct.controlPath = nil
        return await invoke(options: direct, remoteCommand: remoteCommand, deadline: deadline)
    }

    /// 255 is ssh's own "I could not do this", and it is also a status a remote command may choose
    /// for itself. It is not disambiguated: both roads lead to "not enumerated", and here the only
    /// consequence is one extra unmultiplexed attempt.
    private func isRetriable(_ outcome: CommandOutcome) -> Bool {
        switch outcome {
        case .transportFailure: return true
        case .ran(let result): return result.exitCode == 255
        }
    }

    private func invoke(options: SSHOptions, remoteCommand: String, deadline: Duration) async
        -> CommandOutcome
    {
        let result = await spawn(
            sshPath,
            SSHArguments.build(alias: alias, options: options, remoteCommand: remoteCommand),
            deadline)
        if result.exitCode == Subprocess.spawnFailureExitCode
            || result.exitCode == Subprocess.timeoutExitCode
        {
            return .transportFailure(result.stderr)
        }
        return .ran(result)
    }
}
