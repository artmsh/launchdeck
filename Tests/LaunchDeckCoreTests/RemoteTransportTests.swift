import Foundation
import Testing

@testable import LaunchDeckCore

// Fixtures under `Fixtures/ssh/` are live captures made on 2026-09-09; each file's first line
// records the command that produced it. `handshake-nixos.txt` came off the reachable NixOS host and
// `handshake-darwin.txt` off this Mac. Five files are SYNTHESISED, and say so in their own headers:
// `handshake-sudo.txt` (the nixos capture with uid/user rewritten to a non-root login, because no
// non-root host was reachable that day), `handshake-nosystemd.txt` (its two tool lines emptied),
// `handshake-truncated.txt`, `handshake-reordered.txt` and `handshake-quoting-altered.txt`. Every
// one of the five is a one-line edit of the real capture rather than a hand-typed host.

private func fixture(_ name: String) throws -> String {
    let url = try #require(
        Bundle.module.url(forResource: "Fixtures/ssh/\(name)", withExtension: nil),
        "missing fixture \(name)")
    return try String(contentsOf: url, encoding: .utf8)
}

/// The `#` header is capture metadata, not something ssh printed, so a diagnostic fixture is read
/// without it. Handshake fixtures are deliberately NOT stripped: the parser has to ignore the
/// header itself, and that line contains an `=`.
private func diagnostic(_ name: String) throws -> String {
    try fixture(name)
        .split(separator: "\n", omittingEmptySubsequences: false)
        .filter { !$0.hasPrefix("#") }
        .joined(separator: "\n")
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

private func handshake(_ name: String, exitCode: Int32 = 0) throws -> CommandResult {
    CommandResult(exitCode: exitCode, stdout: try fixture(name), stderr: "")
}

/// Records every spawn and hands back queued results. Two queues can touch it, so the lock is not
/// decorative; same shape as `Subprocess.OutputBox`.
private final class SpawnLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [[String]] = []
    private var queued: [CommandResult]
    private let fallback: CommandResult

    init(
        results: [CommandResult] = [],
        fallback: CommandResult = CommandResult(exitCode: 0, stdout: "", stderr: "")
    ) {
        self.queued = results
        self.fallback = fallback
    }

    /// Each entry is `[executable] + arguments`.
    var calls: [[String]] { lock.withLock { recorded } }
    var callCount: Int { lock.withLock { recorded.count } }
    var lastCall: [String] { lock.withLock { recorded.last ?? [] } }
    /// The remote command is always the final element of an ssh argv.
    var lastRemoteCommand: String { lastCall.last ?? "" }

    func spawn(_ executable: String, _ arguments: [String]) -> CommandResult {
        lock.withLock {
            recorded.append([executable] + arguments)
            return queued.isEmpty ? fallback : queued.removeFirst()
        }
    }
}

private func makeRunner(
    alias: String = "nixos",
    options: SSHOptions = SSHOptions(),
    escalation: PrivilegeEscalation = .alreadyRoot,
    log: SpawnLog
) -> SSHRunner {
    SSHRunner(
        alias: alias, options: options, escalation: escalation,
        sshPath: SSHRunner.defaultSSHPath,
        spawn: { executable, arguments, _ in log.spawn(executable, arguments) })
}

private let multiplexed = SSHOptions(controlPath: "/Users/art/Library/Caches/LaunchDeck/cm/%C")

// MARK: - argv

@Suite("ssh transport argv")
struct SSHTransportArgv {
    @Test("Given a command, it travels as one ssh invocation with the alias behind `--`")
    func shape() async throws {
        let log = SpawnLog()
        let runner = makeRunner(log: log)

        _ = await runner.run(
            executable: "/run/current-system/sw/bin/systemctl",
            arguments: ["--system", "show", "sshd.service"], deadline: .seconds(5))

        let argv = log.lastCall
        #expect(log.callCount == 1)
        #expect(argv.first == "/usr/bin/ssh")
        #expect(argv.contains("-o"))
        #expect(argv.contains("BatchMode=yes"))
        #expect(argv.contains("ConnectTimeout=5"))
        let separator = try #require(argv.firstIndex(of: "--"))
        #expect(argv[separator + 1] == "nixos")
        #expect(
            argv.last
                == "'/run/current-system/sw/bin/systemctl' '--system' 'show' 'sshd.service'")
    }

    @Test("Given any command, no pty is negotiated and the user's host-key policy is untouched")
    func noPtyNoHostKeyOverride() async {
        let log = SpawnLog()

        _ = await makeRunner(log: log).run(
            executable: "/bin/true", arguments: [], deadline: .seconds(5))

        let argv = log.lastCall
        #expect(argv.contains("-t") == false)
        #expect(argv.contains("-T") == false)
        #expect(argv.contains { $0.contains("StrictHostKeyChecking") } == false)
        #expect(argv.contains { $0.contains("UserKnownHostsFile") } == false)
        #expect(argv.contains { $0.lowercased().contains("askpass") } == false)
        #expect(argv.contains { $0.lowercased().contains("sshpass") } == false)
        #expect(argv.contains { $0.contains("PasswordAuthentication=yes") } == false)
    }

    @Test("Given no control path, not one of the three multiplexing options is emitted")
    func multiplexingIsAllOrNothing() async {
        let log = SpawnLog()

        _ = await makeRunner(options: SSHOptions(controlPath: nil), log: log).run(
            executable: "/bin/true", arguments: [], deadline: .seconds(5))

        let argv = log.lastCall
        // ssh refuses the whole invocation when ControlPath expands past sun_path, so a
        // half-configured master is a total outage of the host, not a slow path.
        #expect(argv.contains { $0.contains("ControlMaster") } == false)
        #expect(argv.contains { $0.contains("ControlPath") } == false)
        #expect(argv.contains { $0.contains("ControlPersist") } == false)
    }

    @Test("Given a control path, all three multiplexing options travel together")
    func multiplexingTogether() async {
        let log = SpawnLog()

        _ = await makeRunner(options: multiplexed, log: log).run(
            executable: "/bin/true", arguments: [], deadline: .seconds(5))

        let argv = log.lastCall
        #expect(argv.contains("ControlMaster=auto"))
        #expect(argv.contains("ControlPath=/Users/art/Library/Caches/LaunchDeck/cm/%C"))
        #expect(argv.contains("ControlPersist=60"))
    }

    @Test("Given a home directory too long for sun_path, the runner sends no multiplexing at all")
    func controlSocketGuardReachesTheArgv() async {
        let pathological = URL(
            filePath: "/Users/" + String(repeating: "a", count: 80) + "/Library/Caches/LaunchDeck")
        let controlPath = ControlSocket.path(cacheDirectory: pathological)
        let log = SpawnLog()

        _ = await makeRunner(options: SSHOptions(controlPath: controlPath), log: log).run(
            executable: "/bin/true", arguments: [], deadline: .seconds(5))

        // ssh refuses the whole invocation on a too-long ControlPath, so the guard failing open
        // would be a total outage of the host rather than a slower connection.
        #expect(controlPath == nil)
        #expect(log.lastCall.contains { $0.contains("Control") } == false)
    }

    @Test("Given a hostile service name, it reaches the far side as one quoted word")
    func hostileArgumentIsOneWord() async {
        let log = SpawnLog()

        _ = await makeRunner(log: log).run(
            executable: "/bin/systemctl", arguments: ["stop", "x'; rm -rf / ;'.service"],
            deadline: .seconds(5))

        #expect(
            log.lastRemoteCommand
                == "'/bin/systemctl' 'stop' 'x'\\''; rm -rf / ;'\\''.service'")
    }
}

// MARK: - privilege

@Suite("ssh transport privilege")
struct SSHTransportPrivilege {
    @Test("Given a sudo host, the privileged command is prefixed with `sudo -n --`")
    func sudoPrefix() async {
        let log = SpawnLog()
        let runner = makeRunner(
            escalation: .sudoNonInteractive(sudoPath: "/run/wrappers/bin/sudo"), log: log)

        _ = await runner.runPrivileged(
            executable: "/usr/bin/systemctl", arguments: ["--system", "restart", "sshd.service"],
            deadline: .seconds(5))

        #expect(
            log.lastRemoteCommand
                == "'/run/wrappers/bin/sudo' '-n' '--' '/usr/bin/systemctl' '--system' 'restart' "
                    + "'sshd.service'")
    }

    @Test("Given a root host, no sudo is invented — three reachable hosts have no sudo binary")
    func alreadyRootSendsBare() async {
        let log = SpawnLog()

        _ = await makeRunner(escalation: .alreadyRoot, log: log).runPrivileged(
            executable: "/usr/bin/systemctl", arguments: ["--system", "restart", "sshd.service"],
            deadline: .seconds(5))

        #expect(log.lastRemoteCommand.contains("sudo") == false)
        #expect(
            log.lastRemoteCommand
                == "'/usr/bin/systemctl' '--system' 'restart' 'sshd.service'")
    }

    @Test("Given no passwordless route, nothing is sent at all and the reason comes back")
    func unavailableIssuesNothing() async {
        let log = SpawnLog()
        let reason = "sudo on this host wants a password."
        let runner = makeRunner(escalation: .unavailable(reason: reason), log: log)

        let outcome = await runner.runPrivileged(
            executable: "/usr/bin/systemctl", arguments: ["--system", "restart", "sshd.service"],
            deadline: .seconds(5))

        // The load-bearing assertion: the refusal happens before any argv exists.
        #expect(log.callCount == 0)
        #expect(outcome.result == nil)
        #expect(outcome.message == reason)
    }

    @Test("Given a privileged call, the local authorization path never leaks onto the wire")
    func noOsascriptRemotely() async {
        let log = SpawnLog()
        let runner = makeRunner(
            escalation: .sudoNonInteractive(sudoPath: "/usr/bin/sudo"), log: log)

        _ = await runner.runPrivileged(
            executable: "/usr/bin/systemctl", arguments: ["--system", "stop", "a.service"],
            deadline: .seconds(5))

        let argv = log.lastCall.joined(separator: " ")
        #expect(argv.contains("with administrator privileges") == false)
        #expect(argv.contains("osascript") == false)
        #expect(argv.contains("do shell script") == false)
        #expect(argv.contains("LaunchDeck needs administrator rights") == false)
    }

    @Test("Given a hostile unit name, the privileged form quotes it too")
    func hostilePrivilegedArgument() async {
        let log = SpawnLog()
        let runner = makeRunner(
            escalation: .sudoNonInteractive(sudoPath: "/usr/bin/sudo"), log: log)

        _ = await runner.runPrivileged(
            executable: "/usr/bin/systemctl", arguments: ["stop", "a.service; rm -rf /"],
            deadline: .seconds(5))

        #expect(
            log.lastRemoteCommand
                == "'/usr/bin/sudo' '-n' '--' '/usr/bin/systemctl' 'stop' 'a.service; rm -rf /'")
    }
}

// MARK: - the stale-socket retry

@Suite("ssh transport multiplexing retry")
struct SSHTransportRetry {
    private static func failure() -> CommandResult {
        CommandResult(
            exitCode: 255, stdout: "",
            stderr: "ssh: connect to host nixos.example port 22: Broken pipe")
    }

    @Test("Given a multiplexed invocation that dies, the socket is torn down and tried once bare")
    func retriesOnceUnmultiplexed() async {
        let log = SpawnLog(
            results: [
                Self.failure(), CommandResult(exitCode: 0, stdout: "", stderr: ""),
                CommandResult(exitCode: 0, stdout: "ok\n", stderr: ""),
            ])

        let outcome = await makeRunner(options: multiplexed, log: log).run(
            executable: "/bin/true", arguments: [], deadline: .seconds(5))

        #expect(log.callCount == 3)
        #expect(log.calls[1].contains("-O"))
        #expect(log.calls[1].contains("exit"))
        #expect(log.calls[2].contains { $0.contains("ControlMaster") } == false)
        #expect(outcome.result?.stdout == "ok\n")
    }

    @Test("Given the bare retry also fails, it is not tried a third time")
    func retryIsNotALoop() async {
        let log = SpawnLog(fallback: Self.failure())

        let outcome = await makeRunner(options: multiplexed, log: log).run(
            executable: "/bin/true", arguments: [], deadline: .seconds(5))

        #expect(log.callCount == 3)
        #expect(outcome.result?.exitCode == 255)
    }

    @Test("Given no multiplexing, a failure is reported rather than retried")
    func unmultiplexedFailureIsNotRetried() async {
        let log = SpawnLog(fallback: Self.failure())

        _ = await makeRunner(options: SSHOptions(controlPath: nil), log: log).run(
            executable: "/bin/true", arguments: [], deadline: .seconds(5))

        #expect(log.callCount == 1)
    }

    @Test("Given a multiplexed invocation that succeeds, nothing extra is spawned")
    func successCostsOneInvocation() async {
        let log = SpawnLog()

        _ = await makeRunner(options: multiplexed, log: log).run(
            executable: "/bin/true", arguments: [], deadline: .seconds(5))

        #expect(log.callCount == 1)
    }

    @Test("Given our own deadline expiring, the result is a transport failure and never an exit code")
    func deadlineIsNotAnExitStatus() async {
        let log = SpawnLog(
            fallback: CommandResult(
                exitCode: Subprocess.timeoutExitCode, stdout: "", stderr: "timed out after 5s"))

        let outcome = await makeRunner(options: SSHOptions(controlPath: nil), log: log).run(
            executable: "/bin/true", arguments: [], deadline: .seconds(5))

        // -2 must never surface as a status the remote tool chose; a caller reading `.result`
        // would otherwise treat "we gave up" as "the tool answered".
        #expect(outcome.result == nil)
        #expect(outcome.message == "timed out after 5s")
    }
}

// MARK: - handshake interpretation

@Suite("host handshake interpretation")
struct HostHandshakeInterpretation {
    private func interpret(_ name: String, exitCode: Int32 = 0) throws -> HostState {
        HostHandshake.interpret(
            probe: try handshake(name, exitCode: exitCode),
            echoExpected: HostHandshake.echoProbe)
    }

    @Test("Given the live NixOS capture, the host is ready and root without sudo")
    func nixosIsReady() throws {
        guard case .ready(let capabilities) = try interpret("handshake-nixos.txt") else {
            Issue.record("expected .ready")
            return
        }

        #expect(capabilities.uname == "Linux")
        #expect(capabilities.uid == 0)
        #expect(capabilities.userName == "root")
        #expect(capabilities.escalation == .alreadyRoot)
        #expect(capabilities.quotingVerified)
    }

    @Test("Given the live NixOS capture, the tool paths are the ones the host reported")
    func toolPathsAreNeverHardcoded() throws {
        let capabilities = try #require(try interpret("handshake-nixos.txt").capabilities)

        // The whole reason the probe resolves paths: `/usr/bin` on this host contains one entry.
        #expect(capabilities.toolPaths["systemctl"] == "/run/current-system/sw/bin/systemctl")
        #expect(capabilities.toolPaths["journalctl"] == "/run/current-system/sw/bin/journalctl")
        #expect(capabilities.toolPaths["systemctl"] != "/usr/bin/systemctl")
    }

    @Test("Given a non-root login with passwordless sudo, escalation is the reported sudo path")
    func sudoHost() throws {
        let capabilities = try #require(try interpret("handshake-sudo.txt").capabilities)

        #expect(capabilities.uid == 1000)
        #expect(capabilities.escalation == .sudoNonInteractive(sudoPath: "/run/wrappers/bin/sudo"))
    }

    @Test("Given a Mac on the far end, the host is declined rather than half-managed")
    func darwinIsDeclined() throws {
        #expect(
            try interpret("handshake-darwin.txt") == .failed(.unsupportedPlatform(uname: "Darwin")))
    }

    @Test("Given a Linux host with no systemctl, it fails rather than listing nothing")
    func noServiceManager() throws {
        #expect(
            try interpret("handshake-nosystemd.txt")
                == .failed(.noSupportedServiceManager(uname: "Linux")))
    }

    @Test("A key present with an empty value is a fact; an absent key is not")
    func absentKeyIsNotAnEmptyValue() throws {
        let asked = HostHandshake.parse(try fixture("handshake-nosystemd.txt"))
        let neverGotThatFar = HostHandshake.parse(try fixture("handshake-truncated.txt"))

        // This distinction is the entire reason the probe emits keys instead of lines.
        #expect(asked["tool.systemctl"] == "")
        #expect(neverGotThatFar["tool.systemctl"] == nil)
    }

    @Test("Given a truncated reply, the host fails and no half-populated capabilities escape")
    func truncatedReplyFails() throws {
        let state = try interpret("handshake-truncated.txt")

        #expect(state.capabilities == nil)
        guard case .failed(.unreachable(let diagnostic)) = state else {
            Issue.record("expected .failed(.unreachable), got \(state)")
            return
        }
        #expect(diagnostic.contains("sudo"))
    }

    @Test("Given a reply whose lines are shuffled, it parses identically")
    func orderDoesNotMatter() throws {
        #expect(try interpret("handshake-reordered.txt") == (try interpret("handshake-nixos.txt")))
    }

    @Test("Given the round trip altered by one byte, the host is refused as unsafe to quote for")
    func quotingUnsafe() throws {
        #expect(try interpret("handshake-quoting-altered.txt") == .failed(.quotingUnsafe))
    }

    @Test("Given an empty reply that exited zero, the host is unknown rather than ready")
    func emptyButSuccessfulReplyIsUnknown() {
        let state = HostHandshake.interpret(
            probe: CommandResult(exitCode: 0, stdout: "", stderr: ""),
            echoExpected: HostHandshake.echoProbe)

        #expect(state.capabilities == nil)
        if case .failed = state {} else { Issue.record("expected .failed, got \(state)") }
    }

    @Test(
        "Given any of the five captured ssh failures, the host is unreachable and the words are kept",
        arguments: [
            "ssh-refused.txt", "ssh-timeout.txt", "ssh-unresolved.txt", "ssh-hostkey.txt",
            "ssh-authdenied.txt",
        ])
    func transportFailuresAreCarriedVerbatim(name: String) throws {
        let text = try diagnostic(name)

        let state = HostHandshake.interpret(
            probe: CommandResult(exitCode: 255, stdout: "", stderr: text),
            echoExpected: HostHandshake.echoProbe)

        // ssh's wording is not contractual, so it is displayed and never routed on.
        #expect(state == .failed(.unreachable(diagnostic: text)))
    }

    @Test("Given a ControlPath ssh refused outright, that too is a failure and not an empty host")
    func controlPathTooLongIsAFailure() throws {
        let text = try diagnostic("ssh-controlpath-toolong.txt")

        let state = HostHandshake.interpret(
            probe: CommandResult(exitCode: 255, stdout: "", stderr: text),
            echoExpected: HostHandshake.echoProbe)

        #expect(state == .failed(.unreachable(diagnostic: text)))
        #expect(text.contains(">= 104 bytes"))
    }

    @Test("Given a `#` header line in a stored capture, it is ignored rather than read as a key")
    func commentLinesAreIgnored() throws {
        let fields = HostHandshake.parse(try fixture("handshake-nixos.txt"))

        #expect(fields["# captured 2026-09-09: ssh -o BatchMode"] == nil)
        #expect(fields.count == HostHandshake.requiredKeys.count)
    }
}

@Suite("host escalation decision")
struct HostEscalationDecision {
    @Test("Given uid 0, root is used directly even where sudo exists")
    func rootNeverShellsOutToSudo() {
        #expect(
            HostHandshake.escalation(uid: 0, sudoPath: "/usr/bin/sudo", nonInteractive: true)
                == .alreadyRoot)
    }

    @Test("Given no sudo binary and a non-root login, privileged work is refused up front")
    func noSudoBinary() {
        let escalation = HostHandshake.escalation(uid: 501, sudoPath: nil, nonInteractive: false)

        guard case .unavailable(let reason) = escalation else {
            Issue.record("expected .unavailable")
            return
        }
        #expect(reason.contains("no sudo"))
    }

    @Test("Given sudo that wants a password, LaunchDeck refuses rather than asking for one")
    func sudoWantsAPassword() {
        let escalation = HostHandshake.escalation(
            uid: 501, sudoPath: "/usr/bin/sudo", nonInteractive: false)

        guard case .unavailable(let reason) = escalation else {
            Issue.record("expected .unavailable")
            return
        }
        #expect(reason.contains("NOPASSWD"))
    }
}

// MARK: - the probe as it actually travels

@Suite("host handshake probe")
struct HostHandshakeProbe {
    @Test("Given a probe, one round trip carries every key and every word is quoted")
    func oneRoundTrip() async {
        let log = SpawnLog(
            fallback: CommandResult(exitCode: 0, stdout: "", stderr: ""))
        // Escalation is deliberately refused: the probe MEASURES `sudo -n true`, so a probe that
        // went out privileged would make its own answer come true. Under `.unavailable` a
        // privileged call spawns nothing, so one recorded call proves the unprivileged path.
        let runner = makeRunner(
            options: SSHOptions(controlPath: nil),
            escalation: .unavailable(reason: "not probed yet"), log: log)

        _ = await HostHandshake(runner: runner).probe(deadline: .seconds(5))

        #expect(log.callCount == 1)
        let remote = log.lastRemoteCommand
        #expect(
            remote
                == RemoteCommand.string(
                    executable: "/bin/sh", arguments: ["-c", HostHandshake.probeScript()]))
        for key in HostHandshake.requiredKeys {
            #expect(HostHandshake.probeScript().contains("\(key)=%s"))
        }
    }

    @Test("Given the probe script, the torture string travels as an argument, not as shell text")
    func tortureTravelsAsAnArgument() {
        let script = HostHandshake.probeScript()

        // `$0` rather than an interpolation: the string under test must never be re-parsed by the
        // inner shell, or the round trip would be verifying the wrong thing.
        #expect(script.contains(#"printf "echo=%s\n" "$0""#))
        #expect(script.contains(Subprocess.singleQuote(HostHandshake.echoProbe)))
    }

    @Test("Given a probe that burns the whole budget, the failure is a timeout, not a refusal")
    func deadlineBecomesTimedOut() async {
        let runner = SSHRunner(
            alias: "nixos", options: SSHOptions(controlPath: nil), escalation: .alreadyRoot,
            sshPath: SSHRunner.defaultSSHPath,
            spawn: { _, _, _ in
                try? await Task.sleep(for: .milliseconds(30))
                return CommandResult(
                    exitCode: Subprocess.timeoutExitCode, stdout: "", stderr: "timed out")
            })

        let state = await HostHandshake(runner: runner).probe(deadline: .milliseconds(5))

        #expect(state == .failed(.timedOut(after: .milliseconds(5))))
    }

    @Test("Given ssh giving up on its own, the failure carries ssh's words instead")
    func promptTransportFailureIsUnreachable() async {
        let runner = SSHRunner(
            alias: "nixos", options: SSHOptions(controlPath: nil), escalation: .alreadyRoot,
            sshPath: SSHRunner.defaultSSHPath,
            spawn: { _, _, _ in
                CommandResult(
                    exitCode: Subprocess.spawnFailureExitCode, stdout: "",
                    stderr: "The file “ssh” doesn’t exist.")
            })

        let state = await HostHandshake(runner: runner).probe(deadline: .seconds(20))

        #expect(state == .failed(.unreachable(diagnostic: "The file “ssh” doesn’t exist.")))
    }
}

// MARK: - the registry

@Suite("remote host registry")
struct RemoteHostRegistry {
    @Test("Given no stored blob, there are no remote hosts and nothing throws")
    func absentBlob() {
        #expect(HostRegistry.decode(nil).isEmpty)
    }

    @Test("Given a corrupt blob, the local Mac is not taken down with it")
    func corruptBlob() {
        #expect(HostRegistry.decode(Data("{not json".utf8)).isEmpty)
    }

    @Test("Given hosts, encoding and decoding is a round trip")
    func roundTrip() {
        let hosts = [
            RemoteHost(alias: "nixos", displayName: "NixOS box"),
            RemoteHost(alias: "Forgejo", displayName: "Forgejo"),
        ]

        #expect(HostRegistry.decode(HostRegistry.encode(hosts)) == hosts)
    }

    @Test("Given an alias already present, adding replaces it rather than duplicating the id")
    func addingReplaces() {
        let hosts = [RemoteHost(alias: "nixos", displayName: "old")]

        let updated = HostRegistry.adding(
            RemoteHost(alias: "nixos", displayName: "new"), to: hosts)

        #expect(updated.count == 1)
        #expect(updated[0].displayName == "new")
    }

    @Test("Given a new alias, adding appends it in order")
    func addingAppends() {
        let updated = HostRegistry.adding(
            RemoteHost(alias: "b", displayName: "B"),
            to: [RemoteHost(alias: "a", displayName: "A")])

        #expect(updated.map(\.alias) == ["a", "b"])
    }

    @Test("Given an alias, removing takes exactly that one")
    func removing() {
        let hosts = [
            RemoteHost(alias: "a", displayName: "A"), RemoteHost(alias: "b", displayName: "B"),
        ]

        #expect(HostRegistry.removing(alias: "a", from: hosts).map(\.alias) == ["b"])
    }
}
