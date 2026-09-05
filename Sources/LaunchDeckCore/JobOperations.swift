import Foundation

/// The two independent axes a user can move.
///
/// They are genuinely separate operations in launchd: `bootstrap`/`bootout` load and unload
/// without touching the override database, and `enable`/`disable` write the override database
/// without loading or unloading. A single "Enable" toggle would be ambiguous.
public enum JobOperation: Sendable {
    /// Load the definition into the domain. Requires the plist to exist on disk.
    case bootstrap
    /// Unload the definition. Survives only until the next login/boot re-scans the directory.
    case bootout
    /// Clear the override-database block. Does not load anything.
    case enable
    /// Write an override-database block. Persists across reboots; does not unload.
    case disable
    /// Run now, regardless of schedule.
    case kickstart

    public var verb: String {
        switch self {
        case .bootstrap: return "bootstrap"
        case .bootout: return "bootout"
        case .enable: return "enable"
        case .disable: return "disable"
        case .kickstart: return "kickstart"
        }
    }

    public var affectsOverrideDatabase: Bool {
        self == .enable || self == .disable
    }
}

public struct OperationOutcome: Sendable {
    public let succeeded: Bool
    public let message: String
    public init(succeeded: Bool, message: String) {
        self.succeeded = succeeded
        self.message = message
    }
}

public struct JobController: Sendable {
    private let launchctl: LaunchctlRunning

    public init(launchctl: LaunchctlRunning) {
        self.launchctl = launchctl
    }

    /// Builds the argv for an operation. `bootstrap` is the odd one out: it takes a domain
    /// plus a *path*, where every other subcommand takes a service target.
    public static func arguments(for operation: JobOperation, job: Job) -> [String]? {
        switch operation {
        case .bootstrap:
            guard let url = job.plistURL else { return nil }
            return ["bootstrap", job.domain.target, url.path(percentEncoded: false)]
        case .bootout:
            return ["bootout", job.serviceTarget]
        case .enable:
            return ["enable", job.serviceTarget]
        case .disable:
            return ["disable", job.serviceTarget]
        case .kickstart:
            return ["kickstart", "-k", job.serviceTarget]
        }
    }

    /// `true` when the operation must go through an administrator prompt.
    ///
    /// The system domain is root-owned regardless of where the plist lives, so a system-domain
    /// operation needs authorization even for an otherwise user-readable file.
    public static func needsPrivilege(for job: Job) -> Bool {
        job.domain == .system
    }

    public func perform(_ operation: JobOperation, on job: Job) async -> OperationOutcome {
        guard let arguments = Self.arguments(for: operation, job: job) else {
            return OperationOutcome(
                succeeded: false,
                message:
                    "\(job.label) has no plist on disk, so there is nothing to bootstrap. "
                    + "It was submitted programmatically by another process.")
        }
        if operation == .bootstrap && job.bootstrapBlockedByOverride {
            return OperationOutcome(
                succeeded: false,
                message:
                    "\(job.label) is disabled in the override database. Enable it first — "
                    + "bootstrap on a disabled service is refused by launchd.")
        }

        let result: CommandResult
        if Self.needsPrivilege(for: job) {
            result = await launchctl.runPrivileged(
                arguments, prompt: "LaunchDeck needs to \(operation.verb) \(job.label).")
        } else {
            result = await launchctl.run(arguments)
        }
        return OperationOutcome(
            succeeded: result.succeeded,
            message: result.succeeded
                ? "\(operation.verb) \(job.label): ok" : result.message)
    }

    /// Applies the user-facing enabled state to both launchd axes. `launchctl enable` and
    /// `disable` only update the override database; on their own they leave an already loaded
    /// job running (or an enabled job unloaded), which is surprising for an Enable/Disable UI.
    public func setEnabled(_ enabled: Bool, on job: Job) async -> OperationOutcome {
        var commands = [[enabled ? "enable" : "disable", job.serviceTarget]]
        if enabled, !job.loadState.isLoaded, let url = job.plistURL {
            commands.append(["bootstrap", job.domain.target, url.path(percentEncoded: false)])
        } else if !enabled, job.loadState.isLoaded {
            commands.append(["bootout", job.serviceTarget])
        }

        let result: CommandResult
        if Self.needsPrivilege(for: job), commands.count > 1 {
            result = await launchctl.runPrivilegedSequence(
                commands,
                prompt: "LaunchDeck needs to \(enabled ? "enable" : "disable") \(job.label).")
        } else if Self.needsPrivilege(for: job) {
            result = await launchctl.runPrivileged(
                commands[0],
                prompt: "LaunchDeck needs to \(enabled ? "enable" : "disable") \(job.label).")
        } else {
            var last = CommandResult(exitCode: 0, stdout: "", stderr: "")
            for command in commands {
                last = await launchctl.run(command)
                if !last.succeeded { break }
            }
            result = last
        }

        let verb = enabled ? "enable" : "disable"
        return OperationOutcome(
            succeeded: result.succeeded,
            message: result.succeeded ? "\(verb) \(job.label): ok" : result.message)
    }

    /// Saving a plist for a *loaded* job is a no-op on its own — launchd holds the definition
    /// it was bootstrapped with and never re-reads the file. Any save has to cycle the job or
    /// the UI is lying about what took effect.
    public func reload(_ job: Job) async -> OperationOutcome {
        // A system-domain reload goes out as one authorization. Credentials do not cache
        // between osascript processes, so issued separately this would be three password
        // prompts — and up to six if the retry below fired.
        if Self.needsPrivilege(for: job) {
            guard let bootstrap = Self.arguments(for: .bootstrap, job: job) else {
                return await perform(.bootstrap, on: job)
            }
            let unloaded = job.withLoadState(.notLoaded)
            if unloaded.bootstrapBlockedByOverride {
                return await perform(.bootstrap, on: unloaded)
            }
            let result = await launchctl.runPrivilegedSequence(
                [["bootout", job.serviceTarget], bootstrap],
                prompt: "LaunchDeck needs to reload \(job.label).")
            return OperationOutcome(
                succeeded: result.succeeded,
                message: result.succeeded ? "reload \(job.label): ok" : result.message)
        }

        let out = await perform(.bootout, on: job)
        guard out.succeeded || out.message.contains("No such process") else { return out }

        // `bootout` returns before launchd has finished tearing the service down, so an
        // immediate `bootstrap` can come back with EIO / "operation already in progress"
        // while the old process is still exiting. Retry briefly rather than sleeping blindly.
        let unloaded = job.withLoadState(.notLoaded)
        var last = await perform(.bootstrap, on: unloaded)
        var delay = Self.reloadRetryBaseDelay
        for _ in 0..<Self.reloadRetryLimit where !last.succeeded && Self.isTeardownRace(last) {
            try? await Task.sleep(for: .milliseconds(delay))
            delay *= 2
            last = await perform(.bootstrap, on: unloaded)
        }
        return last
    }

    static let reloadRetryLimit = 4
    static let reloadRetryBaseDelay = 120

    /// launchd reports a still-tearing-down service as EIO or "already in progress"; both are
    /// transient. Anything else must surface immediately — including "service already loaded",
    /// which means the bootout did not take and so retrying can only reach the same failure.
    static func isTeardownRace(_ outcome: OperationOutcome) -> Bool {
        let message = outcome.message.lowercased()
        return message.contains("input/output error")
            || message.contains("operation already in progress")
    }
}
