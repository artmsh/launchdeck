import Foundation

// MARK: - The persisted registry

/// A remote host is an `~/.ssh/config` alias and a display name. Nothing else.
///
/// Deliberately no hostname/user/port/identityFile fields: ssh already resolves all of that from
/// the user's own config, and duplicating it here would create a second, silently divergent source
/// of truth for connection parameters — the same class of bug as reading a plist's legacy
/// `Disabled` key instead of the override database.
public struct RemoteHost: Hashable, Sendable, Codable, Identifiable {
    public let alias: String
    public var displayName: String

    public var id: String { alias }

    public init(alias: String, displayName: String) {
        self.alias = alias
        self.displayName = displayName
    }
}

/// Nothing secret is stored: an ssh alias is already plaintext in the user's own `~/.ssh/config`.
/// No key material, no passwords, no `known_hosts` entries — LaunchDeck keeps one string per host.
public enum HostRegistry {
    public static let defaultsKey = "LaunchDeck.remoteHosts"

    /// Total by construction. A corrupt or absent blob yields no remote hosts rather than throwing:
    /// a decode failure must never be able to take the local Mac's sidebar down with it.
    public static func decode(_ data: Data?) -> [RemoteHost] {
        guard let data, let hosts = try? JSONDecoder().decode([RemoteHost].self, from: data) else {
            return []
        }
        return hosts
    }

    public static func encode(_ hosts: [RemoteHost]) -> Data {
        (try? JSONEncoder().encode(hosts)) ?? Data("[]".utf8)
    }

    /// Re-adding an existing alias REPLACES it rather than appending. `RemoteHost.id` is the alias
    /// and the sidebar iterates these by id, so two rows sharing one id is a rendering bug, not a
    /// duplicate the user asked for.
    public static func adding(_ host: RemoteHost, to hosts: [RemoteHost]) -> [RemoteHost] {
        guard let existing = hosts.firstIndex(where: { $0.alias == host.alias }) else {
            return hosts + [host]
        }
        var updated = hosts
        updated[existing] = host
        return updated
    }

    public static func removing(alias: String, from hosts: [RemoteHost]) -> [RemoteHost] {
        hosts.filter { $0.alias != alias }
    }
}

// MARK: - What one round trip told us

/// Every field is something a command actually said. Nothing is inferred from the alias, from the
/// OS name, or from a previous session.
public struct HostCapabilities: Hashable, Sendable {
    /// Reported by `uname -s`, never assumed.
    public let uname: String
    public let uid: uid_t
    public let userName: String
    public let escalation: PrivilegeEscalation
    /// Absolute paths of the tools that exist, resolved by `command -v` on the far side. An absent
    /// key means the tool is not there. There is no `""` sentinel and no `/usr/bin/<tool>`
    /// fallback: `systemctl` lives at `/run/current-system/sw/bin/systemctl` on NixOS, so any
    /// hardcoded path is already wrong on a host reachable from this machine today.
    public let toolPaths: [String: String]
    /// The quoting round trip came back byte-identical.
    public let quotingVerified: Bool

    public init(
        uname: String, uid: uid_t, userName: String, escalation: PrivilegeEscalation,
        toolPaths: [String: String], quotingVerified: Bool
    ) {
        self.uname = uname
        self.uid = uid
        self.userName = userName
        self.escalation = escalation
        self.toolPaths = toolPaths
        self.quotingVerified = quotingVerified
    }
}

public enum HostFailure: Hashable, Sendable, CustomStringConvertible {
    /// ssh never reached a usable remote shell. `diagnostic` is shown verbatim and never parsed,
    /// because its wording is not contractual.
    case unreachable(diagnostic: String)
    /// We hit our own wall-clock deadline. Distinct from `unreachable`: ssh's `ConnectTimeout`
    /// only bounds reaching the host, not a command that is live but slow.
    case timedOut(after: Duration)
    /// The round trip did not come back byte-identical. The remote login shell does not implement
    /// POSIX single quoting (fish and csh do not) and we refuse to send it argv.
    case quotingUnsafe
    /// Remote launchd is out of scope, so a Mac on the far end is a host we decline rather than a
    /// host we mishandle.
    case unsupportedPlatform(uname: String)
    /// The handshake worked and found no service manager LaunchDeck understands.
    case noSupportedServiceManager(uname: String)

    public var description: String {
        switch self {
        case .unreachable(let diagnostic): return diagnostic
        case .timedOut(let limit): return "No answer within \(limit)."
        case .quotingUnsafe:
            return "This host's login shell did not return arguments unchanged. LaunchDeck only "
                + "sends commands to shells that implement POSIX quoting."
        case .unsupportedPlatform(let uname):
            return "LaunchDeck does not manage remote \(uname) hosts yet."
        case .noSupportedServiceManager(let uname):
            return "LaunchDeck found no service manager it understands on this host (uname: "
                + "\(uname))."
        }
    }
}

/// `.probing` is deliberately not `.failed`: a probe in flight must render as a spinner, and it
/// must not blank a good snapshot into a wrong one.
public enum HostState: Hashable, Sendable {
    case probing
    case ready(HostCapabilities)
    case failed(HostFailure)

    public var capabilities: HostCapabilities? {
        if case .ready(let capabilities) = self { return capabilities }
        return nil
    }
}

// MARK: - The handshake

/// One round trip that decides whether a host is usable at all, and how it gets root.
///
/// The probe's output is the one format in this app that *we* control, so it is the one place a
/// self-describing format is available — and a positional one would be indefensible, because
/// `command -v systemctl || true` finding nothing emits an empty line whose absence shifts every
/// line after it. Keys make "we asked and it is not there" (`tool.systemctl=`) distinguishable
/// from "the round trip died before that step" (no `tool.systemctl` line at all). The first is a
/// fact; the second is unknown, and unknown fails the host.
public struct HostHandshake: Sendable {
    /// Sent out and expected back byte-for-byte. Every character in it is one a naive quoting
    /// implementation gets wrong; none of them is a newline, because a newline in the value would
    /// break the line-oriented reply this same probe is verifying.
    public static let echoProbe = #"a b|c"d|e'f|$HOME|`id`|$(id)|k;rm -rf /|*|~|i\j|!x|ünïcode"#

    /// Absent means the probe did not get that far, which is unknown, which fails the host.
    public static let requiredKeys = [
        "uid", "user", "uname", "sudo", "sudo.nopasswd", "tool.systemctl", "tool.journalctl",
        "echo",
    ]

    private let runner: any CommandRunning

    public init(runner: any CommandRunning) {
        self.runner = runner
    }

    /// `/bin/sh` explicitly rather than the login shell: it exists on every host probed, including
    /// the busybox and dash ones. The login shell still evaluates the outer string, which is
    /// exactly what the `echo=` round trip checks.
    public static func probeScript(echoProbe: String = HostHandshake.echoProbe) -> String {
        RemoteCommand.sequence(executable: "/bin/sh", invocations: probeSteps(echoProbe: echoProbe))
    }

    /// One `sh -c` per key, joined by `RemoteCommand.sequence`. Separate steps rather than one
    /// script because the `;` join is precisely the property we want: `sudo -n true` failing must
    /// not stop `tool.systemctl` from being reported.
    static func probeSteps(echoProbe: String) -> [[String]] {
        [
            ["-c", #"printf "uid=%s\n" "$(id -u)""#],
            ["-c", #"printf "user=%s\n" "$(id -un)""#],
            ["-c", #"printf "uname=%s\n" "$(uname -s)""#],
            ["-c", #"printf "sudo=%s\n" "$(command -v sudo || true)""#],
            [
                "-c",
                #"printf "sudo.nopasswd=%s\n" "$(command -v sudo >/dev/null 2>&1 && sudo -n true >/dev/null 2>&1 && echo yes || echo no)""#,
            ],
            ["-c", #"printf "tool.systemctl=%s\n" "$(command -v systemctl || true)""#],
            ["-c", #"printf "tool.journalctl=%s\n" "$(command -v journalctl || true)""#],
            // The torture string travels as `$0` so it is never re-parsed by the inner shell: it
            // is one argv element handed straight to printf, which is the property under test.
            ["-c", #"printf "echo=%s\n" "$0""#, echoProbe],
        ]
    }

    public func probe(deadline: Duration = .seconds(20)) async -> HostState {
        let clock = ContinuousClock()
        let started = clock.now
        let outcome = await runner.run(
            executable: "/bin/sh", arguments: ["-c", Self.probeScript()], deadline: deadline)
        switch outcome {
        case .ran(let result):
            return Self.interpret(probe: result, echoExpected: Self.echoProbe)
        case .transportFailure(let diagnostic):
            // Observed, not pattern-matched: a transport failure that consumed the whole budget is
            // our deadline firing, and anything faster is ssh (or the spawn) giving up on its own.
            // Matching the timeout's wording would make our own diagnostic string contractual.
            if clock.now - started >= deadline {
                return .failed(.timedOut(after: deadline))
            }
            return .failed(.unreachable(diagnostic: diagnostic))
        }
    }

    /// Pure. Every handshake test lands here; no ssh required.
    public static func interpret(probe: CommandResult, echoExpected: String) -> HostState {
        guard probe.succeeded else {
            return .failed(.unreachable(diagnostic: diagnostic(from: probe)))
        }

        let fields = parse(probe.stdout)
        for key in requiredKeys where fields[key] == nil {
            // Our words, not ssh's — and, like ssh's, only ever displayed. A truncated reply is
            // unknown, and unknown is a failed host, never a half-populated capability set.
            return .failed(
                .unreachable(
                    diagnostic: "The connection check did not report “\(key)”, so LaunchDeck does "
                        + "not know what this host offers.\n\n"
                        + probe.stdout.trimmingCharacters(in: .whitespacesAndNewlines)))
        }

        // Checked before anything else is trusted: if the bytes came back altered, then `uname`,
        // `uid` and every tool path came back through the same broken channel.
        guard fields["echo"] == echoExpected else { return .failed(.quotingUnsafe) }

        let uname = fields["uname"] ?? ""
        guard uname != "Darwin" else { return .failed(.unsupportedPlatform(uname: uname)) }

        guard let uid = uid_t(fields["uid"] ?? "") else {
            return .failed(
                .unreachable(
                    diagnostic: "The connection check reported an unreadable user id "
                        + "(“\(fields["uid"] ?? "")”)."))
        }

        var toolPaths: [String: String] = [:]
        for (key, tool) in [("sudo", "sudo"), ("tool.systemctl", "systemctl"),
            ("tool.journalctl", "journalctl")]
        {
            // An empty value is a real answer — the tool is not installed — and it earns no key.
            if let path = fields[key], !path.isEmpty { toolPaths[tool] = path }
        }

        guard toolPaths["systemctl"] != nil else {
            return .failed(.noSupportedServiceManager(uname: uname))
        }

        return .ready(
            HostCapabilities(
                uname: uname,
                uid: uid,
                userName: fields["user"] ?? "",
                escalation: escalation(
                    uid: uid, sudoPath: toolPaths["sudo"],
                    nonInteractive: fields["sudo.nopasswd"] == "yes"),
                toolPaths: toolPaths,
                quotingVerified: true))
    }

    /// `key=value`, split at the FIRST `=` so a value may contain one. Anything else — a banner
    /// the login shell printed, a `#` comment in a stored capture — is ignored rather than guessed
    /// at.
    static func parse(_ stdout: String) -> [String: String] {
        var fields: [String: String] = [:]
        for line in stdout.split(separator: "\n", omittingEmptySubsequences: true) {
            guard !line.hasPrefix("#"), let separator = line.firstIndex(of: "=") else { continue }
            let key = String(line[line.startIndex..<separator])
            guard !key.isEmpty else { continue }
            fields[key] = String(line[line.index(after: separator)...])
        }
        return fields
    }

    /// The verdict is `sudo -n true`'s exit status. sudo's own stderr is never matched against a
    /// pattern — its wording is not contractual, and a locale can change it.
    static func escalation(uid: uid_t, sudoPath: String?, nonInteractive: Bool)
        -> PrivilegeEscalation
    {
        if uid == 0 { return .alreadyRoot }
        guard let sudoPath else {
            return .unavailable(
                reason: "There is no sudo on this host, so LaunchDeck cannot get administrator "
                    + "rights here. It will not ask for a password.")
        }
        guard nonInteractive else {
            return .unavailable(
                reason: "sudo on this host wants a password, and LaunchDeck will not ask for one. "
                    + "Add a NOPASSWD sudoers rule, or use this host read-only.")
        }
        return .sudoNonInteractive(sudoPath: sudoPath)
    }

    private static func diagnostic(from probe: CommandResult) -> String {
        let stderr = probe.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return stderr.isEmpty ? probe.message : stderr
    }
}
