import Foundation
import Testing

@testable import LaunchDeckCore

// No fixture files: the ssh argv is built in code and the subprocess tests run real short-lived
// children (`/bin/sleep`, `/bin/sh`) so the deadline and the pipe drain are exercised, not mocked.

@Suite("remote command quoting")
struct RemoteCommandQuoting {
    @Test("Given an argv, every word is quoted by the one quoting function this app has")
    func everyWordIsQuoted() {
        let executable = "/run/current-system/sw/bin/systemctl"
        let arguments = ["--system", "show", "sshd.service"]

        let built = RemoteCommand.string(executable: executable, arguments: arguments)

        #expect(
            built == ([executable] + arguments).map(Subprocess.singleQuote).joined(separator: " "))
        #expect(built == "'/run/current-system/sw/bin/systemctl' '--system' 'show' 'sshd.service'")
    }

    @Test("Given a word containing a quote or a space, the remote shell still sees one word")
    func hostileWords() {
        let built = RemoteCommand.string(
            executable: "/bin/echo", arguments: ["it's here", "a b", "$(rm -rf /)", "x;y"])

        #expect(built == "'/bin/echo' 'it'\\''s here' 'a b' '$(rm -rf /)' 'x;y'")
    }

    @Test("Given several invocations, they are joined so a failing step does not stop the rest")
    func sequenceJoinsWithSemicolons() {
        let built = RemoteCommand.sequence(
            executable: "/bin/systemctl",
            invocations: [["--system", "is-active", "a.service"], ["--version"]])

        #expect(built == "'/bin/systemctl' '--system' 'is-active' 'a.service'; "
            + "'/bin/systemctl' '--version'")
    }

    @Test("Given no invocations, the sequence is empty rather than a bare executable")
    func emptySequence() {
        #expect(RemoteCommand.sequence(executable: "/bin/systemctl", invocations: []) == "")
    }
}

@Suite("ssh arguments")
struct SSHArgumentBuilding {
    @Test("Given default options, the argv is batch-mode and never negotiates a pty")
    func defaults() {
        let argv = SSHArguments.build(
            alias: "nixos", options: SSHOptions(), remoteCommand: "'/bin/true'")

        #expect(argv.contains("BatchMode=yes"))
        #expect(argv.contains("ConnectTimeout=5"))
        #expect(argv.contains("ServerAliveInterval=5"))
        #expect(argv.contains("ServerAliveCountMax=2"))
        #expect(argv.contains("-t") == false)
        #expect(argv.contains("-T") == false)
        #expect(argv.contains { $0.contains("StrictHostKeyChecking") } == false)
    }

    @Test("Given an alias, it is passed after a double dash so it can never be read as an option")
    func aliasIsPositional() {
        let argv = SSHArguments.build(
            alias: "nixos", options: SSHOptions(), remoteCommand: "'/bin/true'")

        let separator = try! #require(argv.firstIndex(of: "--"))
        #expect(argv[separator + 1] == "nixos")
        #expect(argv[separator + 2] == "'/bin/true'")
        #expect(argv.count == separator + 3)
    }

    @Test("Given a usable control socket, all three multiplexing options are emitted together")
    func multiplexingIsAllOrNothing() {
        var options = SSHOptions()
        options.controlPath = "/Users/art/Library/Caches/LaunchDeck/cm/%C"

        let argv = SSHArguments.build(
            alias: "nixos", options: options, remoteCommand: "'/bin/true'")

        #expect(argv.contains("ControlMaster=auto"))
        #expect(argv.contains("ControlPath=/Users/art/Library/Caches/LaunchDeck/cm/%C"))
        #expect(argv.contains("ControlPersist=60"))
    }

    @Test("Given no control socket, none of the multiplexing options appear")
    func noSocketMeansNoMultiplexing() {
        let argv = SSHArguments.build(
            alias: "nixos", options: SSHOptions(), remoteCommand: "'/bin/true'")

        #expect(argv.contains { $0.hasPrefix("ControlMaster") } == false)
        #expect(argv.contains { $0.hasPrefix("ControlPath") } == false)
        #expect(argv.contains { $0.hasPrefix("ControlPersist") } == false)
    }
}

@Suite("control socket path")
struct ControlSocketPath {
    @Test("Given an ordinary cache directory, the socket sits under it with ssh's own token")
    func ordinaryHome() {
        let path = ControlSocket.path(
            cacheDirectory: URL(filePath: "/Users/art/Library/Caches/LaunchDeck"))

        #expect(path == "/Users/art/Library/Caches/LaunchDeck/cm/%C")
    }

    @Test("Given a prefix that would reach the sun_path cap, there is no socket at all")
    func tooLongYieldsNil() {
        // ssh refuses the WHOLE invocation on a too-long ControlPath, so a path is either usable
        // or absent; there is no degraded middle.
        let deep = URL(filePath: "/Users/" + String(repeating: "d", count: 120) + "/Caches")

        #expect(ControlSocket.path(cacheDirectory: deep) == nil)
    }

    @Test("Given a prefix at exactly the limit, the boundary is the 104th byte")
    func boundary() {
        // prefix = <directory>/cm/ ; ssh expands %C to exactly 40 characters.
        let atLimit = URL(filePath: "/" + String(repeating: "a", count: 58))  // 59 + 4 = 63
        let overLimit = URL(filePath: "/" + String(repeating: "a", count: 59))  // 60 + 4 = 64

        #expect(ControlSocket.path(cacheDirectory: atLimit) != nil)
        #expect(ControlSocket.path(cacheDirectory: overLimit) == nil)
        let path = try! #require(ControlSocket.path(cacheDirectory: atLimit))
        #expect(path.utf8.count - "%C".utf8.count + ControlSocket.tokenLength
            == ControlSocket.sunPathLimit - 1)
    }

    @Test("Given a rejected socket path, the built argv omits every multiplexing option")
    func rejectedPathDropsMultiplexing() {
        let deep = URL(filePath: "/Users/" + String(repeating: "d", count: 120) + "/Caches")
        var options = SSHOptions()
        options.controlPath = ControlSocket.path(cacheDirectory: deep)

        let argv = SSHArguments.build(
            alias: "nixos", options: options, remoteCommand: "'/bin/true'")

        #expect(argv.contains { $0.contains("ControlMaster") } == false)
        #expect(argv.contains { $0.contains("ControlPath") } == false)
        #expect(argv.contains { $0.contains("ControlPersist") } == false)
        #expect(argv.contains("BatchMode=yes"))
    }
}

@Suite("host alias validation")
struct HostAliasValidation {
    @Test("Given an ordinary ssh_config alias, it is accepted")
    func accepted() {
        for alias in ["nixos", "web-01.example.com", "my_box", "h1"] {
            #expect(HostAlias.validate(alias) == nil, "\(alias) should be accepted")
        }
    }

    @Test("Given an alias that could be read as an ssh option, it is rejected")
    func leadingDash() {
        #expect(HostAlias.validate("-oProxyCommand=touch /tmp/x") == .leadingDash)
    }

    @Test("Given an empty alias, it is rejected before it can reach an argv")
    func empty() {
        #expect(HostAlias.validate("") == .empty)
    }

    @Test("Given a character that would break a token or an argv, it is rejected by name")
    func illegalCharacters() {
        for (alias, character) in [
            ("a b", " "), ("user@host", "@"), ("a:b", ":"), ("a/b", "/"), ("a|b", "|"),
            ("a#b", "#"), ("a$b", "$"), ("a*b", "*"), ("a?b", "?"), ("a!b", "!"),
        ] {
            #expect(
                HostAlias.validate(alias) == .illegalCharacter(Character(character)),
                "\(alias) should be rejected")
        }
    }

    @Test("Given a rejection, it says which character and what is allowed")
    func rejectionExplainsItself() {
        #expect(AliasRejection.illegalCharacter("@").description.contains("@"))
        #expect(AliasRejection.leadingDash.description.isEmpty == false)
    }
}

@Suite("subprocess deadline and drain")
struct SubprocessBounds {
    @Test("Given a child that outlives the deadline, it is killed and reported as timed out")
    func deadlineKills() async {
        let clock = ContinuousClock()
        let start = clock.now

        let result = await Subprocess.run(
            executable: "/bin/sleep", arguments: ["30"], deadline: .seconds(1))

        #expect(clock.now - start < .seconds(10))
        // Never the signal number: that would read as a status the tool chose for itself.
        #expect(result.exitCode == Subprocess.timeoutExitCode)
        #expect(result.stderr.contains("timed out after"))
    }

    @Test("Given a timeout, whatever the child already printed is kept")
    func partialOutputSurvivesTheDeadline() async {
        let clock = ContinuousClock()
        let start = clock.now

        // The shell is killed but its `sleep` grandchild inherits the pipes and outlives it, so
        // this is also the test that the deadline is a real bound and not a hint.
        let result = await Subprocess.run(
            executable: "/bin/sh", arguments: ["-c", "echo hello; sleep 30"],
            deadline: .seconds(1))

        #expect(clock.now - start < .seconds(10))
        #expect(result.exitCode == Subprocess.timeoutExitCode)
        #expect(result.stdout.contains("hello"))
    }

    @Test("Given a child that fills the stderr pipe before writing stdout, it does not deadlock")
    func concurrentDrain() async {
        // Read sequentially, this hangs: we wait on stdout while the child blocks writing stderr.
        // The deadline is here so a regression fails the suite instead of hanging it.
        let result = await Subprocess.run(
            executable: "/bin/sh",
            arguments: ["-c", "yes launchdeck 2>/dev/null | head -n 20000 >&2; echo done"],
            deadline: .seconds(20))

        #expect(result.exitCode == 0)
        #expect(result.stdout == "done\n")
        #expect(result.stderr.utf8.count > 128 * 1024)
    }

    @Test("Given no deadline, the existing two-argument call still behaves exactly as before")
    func unboundedCallIsUnchanged() async {
        let result = await Subprocess.run(executable: "/bin/echo", arguments: ["hi"])

        #expect(result.exitCode == 0)
        #expect(result.stdout == "hi\n")
        #expect(result.succeeded)
    }

    @Test("Given an executable that does not exist, the failure is ours and not the tool's")
    func spawnFailure() async {
        let result = await Subprocess.run(
            executable: "/nonexistent/tool", arguments: [], deadline: .seconds(5))

        #expect(result.exitCode == Subprocess.spawnFailureExitCode)
    }
}

@Suite("local runner")
struct LocalRunnerBehaviour {
    @Test("Given this Mac, the runner names it as the local host")
    func hostID() {
        #expect(LocalRunner().hostID == .local)
    }

    @Test("Given a command that runs, the outcome carries the tool's own result")
    func ran() async {
        let outcome = await LocalRunner().run(
            executable: "/bin/echo", arguments: ["hi"], deadline: .seconds(10))

        #expect(outcome.result?.stdout == "hi\n")
        #expect(outcome.result?.exitCode == 0)
    }

    @Test("Given a command that never reached the machine, there is no result to report")
    func transportFailures() async {
        let missing = await LocalRunner().run(
            executable: "/nonexistent/tool", arguments: [], deadline: .seconds(5))
        let expired = await LocalRunner().run(
            executable: "/bin/sleep", arguments: ["30"], deadline: .seconds(1))

        // A missing binary and an expired deadline are transport facts, not exit statuses; a
        // caller must never be able to read either as "the tool said no".
        #expect(missing.result == nil)
        #expect(expired.result == nil)
        #expect(expired.message.contains("timed out after"))
    }

    @Test("Given a non-zero exit, that is the tool speaking and is reported as a result")
    func nonZeroExitIsNotATransportFailure() async {
        let outcome = await LocalRunner().run(
            executable: "/bin/sh", arguments: ["-c", "exit 255"], deadline: .seconds(10))

        #expect(outcome.result?.exitCode == 255)
    }
}
