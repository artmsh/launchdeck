import Foundation

/// The two independent axes a user can move on a systemd unit, and the two composites that move
/// both at once.
///
/// `mask`, `unmask`, `reload` and `daemon-reload` are deliberately absent. `mask` persists across
/// package upgrades and blocks dependency-driven starts, so a masked `sshd` on a remote box is a
/// reinstall; it needs a typed-name gate that exists nowhere else in this app. `daemon-reload` is a
/// manager-wide mutation. `reload` needs `CanReload` plumbing for marginal value over `restart`.
public enum SystemdOperation: String, Hashable, Sendable, CaseIterable {
    /// Runtime axis. Does not touch the unit file.
    case start
    case stop
    case restart
    /// Unit-file axis. Writes symlinks and does NOT start or stop anything — exactly as launchd's
    /// `enable`/`disable` do not load or unload.
    case enableUnit
    case disableUnit
    /// Both axes in ONE invocation. One call rather than two also means one `sudo -n` and one
    /// failure to report; it is the direct analogue of `JobController.setEnabled`.
    case enableNow
    case disableNow

    /// systemctl's own words, and what the status bar echoes.
    public var verb: String {
        switch self {
        case .start: return "start"
        case .stop: return "stop"
        case .restart: return "restart"
        case .enableUnit, .enableNow: return "enable"
        case .disableUnit, .disableNow: return "disable"
        }
    }

    /// True when the operation writes the unit-file axis and therefore survives a reboot.
    public var isPersistent: Bool {
        switch self {
        case .start, .stop, .restart: return false
        case .enableUnit, .disableUnit, .enableNow, .disableNow: return true
        }
    }

    /// True when the operation moves the runtime axis. Both are true for the composites, which is
    /// the whole reason they exist as separate cases.
    public var movesRuntime: Bool {
        switch self {
        case .start, .stop, .restart, .enableNow, .disableNow: return true
        case .enableUnit, .disableUnit: return false
        }
    }

    /// The enable/disable pair is the only one whose meaning depends on the unit-file state, so it
    /// is the only one gated on `SystemdEnablement.isUserSwitchable`.
    public var touchesEnablement: Bool { isPersistent }
}

public struct SystemdController: Sendable {
    private let runner: any CommandRunning
    private let systemctlPath: String
    private let escalation: PrivilegeEscalation

    public init(runner: any CommandRunning, systemctlPath: String, escalation: PrivilegeEscalation) {
        self.runner = runner
        self.systemctlPath = systemctlPath
        self.escalation = escalation
    }

    /// The argv AFTER the systemctl path. The scope flag is always present, for every operation and
    /// both scopes: an implicit scope resolves against the caller's manager and quietly hits the
    /// wrong service, which is live here because `dbus.service` exists in both.
    public static func arguments(for operation: SystemdOperation, unit: SystemdUnit) -> [String] {
        var argv = [unit.scope.flag, operation.verb]
        if operation == .enableNow || operation == .disableNow { argv.append("--now") }
        argv.append(unit.name)
        return argv
    }

    /// `--user` addresses the transport login's own manager, so it never needs elevation. A
    /// `--system` operation needs it unless the transport is already root.
    ///
    /// `.unavailable` still answers TRUE: elevation is needed, we simply cannot get it. Saying
    /// false there would let `perform` issue an unprivileged command that fails for a reason the
    /// user cannot read.
    public static func needsElevation(scope: SystemdScope, escalation: PrivilegeEscalation) -> Bool {
        switch scope {
        case .user: return false
        case .system:
            switch escalation {
            case .notNeeded, .alreadyRoot: return false
            case .sudoNonInteractive, .unavailable: return true
            }
        }
    }

    public func perform(_ operation: SystemdOperation, on unit: SystemdUnit) async
        -> OperationOutcome
    {
        // Refused before any argv is built, in the spirit of `Job.bootstrapBlockedByOverride`:
        // `systemctl enable` on a static or linked unit either errors or silently does nothing,
        // and either way the UI would have implied a switch that does not exist.
        if operation.touchesEnablement, let reason = unit.enablement.whyNotSwitchable {
            return OperationOutcome(
                succeeded: false,
                message: "\(unit.name) cannot be enabled or disabled. \(reason)")
        }

        let elevated = Self.needsElevation(scope: unit.scope, escalation: escalation)
        if elevated, case .unavailable(let reason) = escalation {
            // The app never prompts for a password, never sends one over SSH and never caches one.
            // Refusing out loud is the only honest remaining move.
            return OperationOutcome(
                succeeded: false,
                message:
                    "\(unit.name) needs privileged systemctl on \(unit.host.description), and this "
                    + "host's login cannot run it non-interactively. \(reason)")
        }

        let argv = Self.arguments(for: operation, unit: unit)
        let outcome =
            elevated
            ? await runner.runPrivileged(
                executable: systemctlPath, arguments: argv, deadline: Self.operationDeadline)
            : await runner.run(
                executable: systemctlPath, arguments: argv, deadline: Self.operationDeadline)

        guard let result = outcome.result else {
            return OperationOutcome(succeeded: false, message: outcome.message)
        }
        return OperationOutcome(
            succeeded: result.succeeded,
            message: result.succeeded
                ? "\(operation.verb) \(unit.name): ok" : result.message)
    }

    /// `systemctl start` on a unit with a long `ExecStartPre` blocks until the unit settles, so the
    /// bound is generous — it exists to stop a wedged transport hanging the UI, not to police the
    /// remote unit.
    static let operationDeadline: Duration = .seconds(60)
}
