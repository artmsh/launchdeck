import Foundation

/// Builds the single string a remote shell will be handed. Pure — it runs nothing.
///
/// Every word goes through ``Subprocess/singleQuote(_:)``, the same function the local privileged
/// path already uses. One quoting function, or the two drift and one of them is wrong.
public enum RemoteCommand {
    public static func string(executable: String, arguments: [String]) -> String {
        ([executable] + arguments).map(Subprocess.singleQuote).joined(separator: " ")
    }

    /// Joined with `;` rather than `&&`: a probe legitimately contains steps that fail (a tool that
    /// is not installed), and the later steps must still run. The shell's exit status is the last
    /// command's.
    public static func sequence(executable: String, invocations: [[String]]) -> String {
        invocations
            .map { string(executable: executable, arguments: $0) }
            .joined(separator: "; ")
    }
}

/// The ssh flags LaunchDeck is willing to set. Everything else is left to the user's `ssh_config`,
/// which is where host policy belongs.
public struct SSHOptions: Hashable, Sendable {
    public var connectTimeout: Int
    public var serverAliveInterval: Int
    public var serverAliveCountMax: Int
    /// Our own bound on the whole invocation, enforced by `Subprocess.run(deadline:)` — ssh's
    /// `ConnectTimeout` only covers reaching the host.
    public var deadline: Duration
    /// nil means multiplexing is off for this invocation. See ``ControlSocket``.
    public var controlPath: String?
    public var controlPersist: Int

    public init(
        connectTimeout: Int = 5,
        serverAliveInterval: Int = 5,
        serverAliveCountMax: Int = 2,
        deadline: Duration = .seconds(20),
        controlPath: String? = nil,
        controlPersist: Int = 60
    ) {
        self.connectTimeout = connectTimeout
        self.serverAliveInterval = serverAliveInterval
        self.serverAliveCountMax = serverAliveCountMax
        self.deadline = deadline
        self.controlPath = controlPath
        self.controlPersist = controlPersist
    }
}

public enum SSHArguments {
    /// The argv after `/usr/bin/ssh`. No `-t`, no `-T`, no `StrictHostKeyChecking` override: host
    /// key policy is the user's, and silently accepting a changed key is exactly the failure mode
    /// ssh exists to prevent.
    public static func build(alias: String, options: SSHOptions, remoteCommand: String) -> [String] {
        var arguments = [
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=\(options.connectTimeout)",
            "-o", "ServerAliveInterval=\(options.serverAliveInterval)",
            "-o", "ServerAliveCountMax=\(options.serverAliveCountMax)",
        ]
        // All three or none: ssh refuses the entire invocation when `ControlPath` expands too long,
        // so half-configured multiplexing is a total outage, not a slow path.
        if let controlPath = options.controlPath {
            arguments += [
                "-o", "ControlMaster=auto",
                "-o", "ControlPath=\(controlPath)",
                "-o", "ControlPersist=\(options.controlPersist)",
            ]
        }
        // `--` before the alias: an alias is user data and must never be read as an option.
        arguments += ["--", alias, remoteCommand]
        return arguments
    }
}

/// Where the ControlMaster socket lives, and whether it may exist at all.
public enum ControlSocket {
    public static let directoryName = "cm"
    /// ssh expands `%C` to exactly 40 hex characters (measured).
    public static let tokenLength = 40
    /// `sun_path`. Handed a longer expansion, ssh prints `ControlPath too long (… >= 104 bytes)`
    /// and *does not run the command at all* — it does not fall back to an unmultiplexed
    /// connection. So a path that would reach the cap must drop multiplexing entirely.
    public static let sunPathLimit = 104

    public static func directory(in cacheDirectory: URL) -> URL {
        cacheDirectory.appending(path: directoryName)
    }

    /// nil when the expansion would reach the cap, i.e. when the prefix exceeds 63 bytes.
    public static func path(cacheDirectory: URL) -> String? {
        let prefix = directory(in: cacheDirectory).path(percentEncoded: false) + "/"
        guard prefix.utf8.count + tokenLength < sunPathLimit else { return nil }
        return prefix + "%C"
    }
}

/// Why an alias cannot be used as an ssh destination.
public enum AliasRejection: Hashable, Sendable, CustomStringConvertible {
    case empty
    case leadingDash
    case illegalCharacter(Character)

    public var description: String {
        switch self {
        case .empty: return "A host name cannot be empty."
        case .leadingDash: return "A host name cannot start with “-”: ssh would read it as an option."
        case .illegalCharacter(let character):
            return "“\(character)” is not allowed in a host name. Use letters, digits, “.”, “_” "
                + "and “-”."
        }
    }
}

public enum HostAlias {
    /// Deliberately narrower than ssh accepts. An alias is a key in `ServiceID.stringValue` and in
    /// `HostID.token`, both of which are `|`- and `:`-separated, and it is pasted into an argv; the
    /// characters that would break either are simply not offered.
    public static func validate(_ alias: String) -> AliasRejection? {
        if alias.isEmpty { return .empty }
        if alias.hasPrefix("-") { return .leadingDash }
        for character in alias where !isAllowed(character) {
            return .illegalCharacter(character)
        }
        return nil
    }

    private static func isAllowed(_ character: Character) -> Bool {
        guard character.isASCII else { return false }
        return character.isLetter || character.isNumber || character == "."
            || character == "_" || character == "-"
    }
}
