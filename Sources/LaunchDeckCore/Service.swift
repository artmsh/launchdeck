import Foundation

// MARK: - Hosts

/// Which machine a service lives on. `.local` is this Mac and is never removable.
public enum HostID: Hashable, Sendable, Codable, CustomStringConvertible {
    case local
    case remote(alias: String)

    /// Stable, collision-free namespace token. `HostAlias.validate` rejects `|`, `#` and
    /// whitespace, and `.local` maps to the literal "local", so this token never collides.
    public var token: String {
        switch self {
        case .local: return "local"
        case .remote(let alias): return "ssh:\(alias)"
        }
    }

    public var description: String {
        switch self {
        case .local: return "This Mac"
        case .remote(let alias): return alias
        }
    }

    public var isLocal: Bool { self == .local }
}

// MARK: - Identity

public enum ServiceBackend: String, Hashable, Sendable {
    case launchd
    case systemd
}

/// The selection identity for one row. Four parts, because none is unique on its own: two hosts
/// routinely run the same name, and `dbus.service` exists in a host's system *and* user managers
/// with different meanings.
public struct ServiceID: Hashable, Sendable {
    public let host: HostID
    public let backend: ServiceBackend
    /// launchd: `gui/501` or `system`. systemd: `system` or `user:<remote login>`.
    public let scope: String
    /// Fully qualified: a launchd `Label`, or a unit name *including* its `.service` suffix.
    public let name: String

    public init(host: HostID, backend: ServiceBackend, scope: String, name: String) {
        self.host = host
        self.backend = backend
        self.scope = scope
        self.name = name
    }

    public var stringValue: String { "\(host.token)|\(backend.rawValue)|\(scope)|\(name)" }
}

// MARK: - Health

/// The one-glance verdict, across backends. Deliberately not a boolean and deliberately carrying
/// its own display vocabulary, so the list row, the detail header and the theme all read one table.
public enum ServiceHealth: String, Hashable, Sendable, CaseIterable {
    case running
    case activeIdle
    case stopped
    case blocked
    case failed
    case noDefinition
    case unknown

    public var label: String {
        switch self {
        case .running: return "Running"
        case .activeIdle: return "Loaded"
        case .stopped: return "Not loaded"
        case .blocked: return "Disabled"
        case .failed: return "Failed"
        case .noDefinition: return "No definition"
        case .unknown: return "Unknown"
        }
    }

    /// SF Symbol. All seven are mutually distinct: state is never encoded by colour alone.
    public var symbolName: String {
        switch self {
        case .running: return "play.circle.fill"
        case .activeIdle: return "pause.circle.fill"
        case .stopped: return "circle.dashed"
        case .blocked: return "xmark.circle.fill"
        case .failed: return "exclamationmark.octagon.fill"
        case .noDefinition: return "questionmark.circle"
        case .unknown: return "circle.dotted"
        }
    }

    /// Full sentence, used for both `.help(_:)` and `.accessibilityLabel(_:)`.
    public var explanation: String {
        switch self {
        case .running: return "The manager holds this definition and a process is executing."
        case .activeIdle: return "Loaded, but not executing right now."
        case .stopped: return "A definition exists but the manager is not running it."
        case .blocked: return "Blocked — the override database or a mask refuses to start it."
        case .failed: return "The manager reports this unit as failed."
        case .noDefinition:
            return "The manager holds or references a name whose definition we could not find."
        case .unknown: return "LaunchDeck could not read this state and is not guessing."
        }
    }

    /// Colour cannot carry "we do not know", so `.unknown` also renders a literal word.
    /// Exactly one case is true.
    public var showsLiteralChip: Bool { self == .unknown }
}

extension JobHealth {
    /// launchd can never produce `.failed`: `lastExitStatus` is the last exit code, not a manager
    /// verdict, and asserting failure from it would be a new lie.
    public var serviceHealth: ServiceHealth {
        switch self {
        case .running: return .running
        case .loadedIdle: return .activeIdle
        case .notLoaded: return .stopped
        case .notLoadedDisabled: return .blocked
        case .orphanedDefinition: return .noDefinition
        case .unknown: return .unknown
        }
    }
}

// MARK: - Row projection

public struct ServiceBadge: Hashable, Sendable {
    public enum Tone: String, Hashable, Sendable { case warning, neutral }
    public let text: String
    public let tone: Tone
    public init(text: String, tone: Tone) { self.text = text; self.tone = tone }
}

/// Everything one list row draws. A PROJECTION each backend computes, not a contract each backend
/// must satisfy.
public struct ServiceSummary: Hashable, Sendable {
    public let id: ServiceID
    public let displayName: String
    public let subtitle: String
    /// The tool's OWN words, shown beside our interpretation: launchd `"loaded, pid 51335"`,
    /// systemd `"loaded / active (running)"`. Never invented, never translated.
    public let statusText: String
    public let health: ServiceHealth
    public let pid: pid_t?
    public let badges: [ServiceBadge]
    /// SIP-immutable launchd plist, or a systemd fragment we will not offer to edit.
    public let isReadOnlyDefinition: Bool
    public let needsAttention: Bool
    /// Lowercased. The search predicate matches this and nothing else.
    public let searchHaystack: String

    public init(
        id: ServiceID, displayName: String, subtitle: String, statusText: String,
        health: ServiceHealth, pid: pid_t?, badges: [ServiceBadge],
        isReadOnlyDefinition: Bool, needsAttention: Bool, searchHaystack: String
    ) {
        self.id = id
        self.displayName = displayName
        self.subtitle = subtitle
        self.statusText = statusText
        self.health = health
        self.pid = pid
        self.badges = badges
        self.isReadOnlyDefinition = isReadOnlyDefinition
        self.needsAttention = needsAttention
        self.searchHaystack = searchHaystack
    }
}

public enum ServiceRef: Identifiable, Hashable, Sendable {
    case launchd(Job)
    case systemd(SystemdUnit)

    public var id: ServiceID {
        switch self {
        case .launchd(let job):
            return ServiceID(
                host: .local, backend: .launchd,
                scope: job.domain.target, name: job.label)
        case .systemd(let unit):
            return ServiceID(
                host: unit.host, backend: .systemd,
                scope: unit.scope.identifier, name: unit.name)
        }
    }

    public var backend: ServiceBackend {
        switch self {
        case .launchd: return .launchd
        case .systemd: return .systemd
        }
    }

    /// `subtitle` is supplied by the caller because only the app layer knows the local search-path
    /// display names (`AppModel.directoryName(_:)`). Pass `nil` to fall back to the backend's own
    /// subtitle: systemd's `Description`, empty for launchd.
    public func summary(subtitle: String?) -> ServiceSummary {
        switch self {
        case .launchd(let job):
            let health = job.health.serviceHealth
            return ServiceSummary(
                id: id,
                displayName: job.label,
                subtitle: subtitle ?? "",
                statusText: Self.launchdStatusText(job.loadState),
                health: health,
                // No `== 0 ? nil` guard here: `LaunchctlParser` already nils a zero pid in the
                // print-services block, so a pid that reaches this point is a real one.
                pid: { if case .loaded(let pid, _) = job.loadState { return pid } else { return nil } }(),
                badges: job.overrideState == .disabled && job.loadState.isLoaded
                    ? [ServiceBadge(text: "override: disabled", tone: .warning)]
                    : [],
                isReadOnlyDefinition: job.tier == .immutable && job.existsOnDisk,
                // Byte-for-byte the `.problems` predicate this app shipped with; the one filter it
                // exists for, so it is pinned by test rather than re-derived per backend.
                needsAttention: health == .stopped || health == .blocked,
                searchHaystack: (job.label + " "
                    + (job.plistURL?.path(percentEncoded: false) ?? "")).lowercased())
        case .systemd(let unit):
            var badges: [ServiceBadge] = []
            if unit.load == .masked || unit.enablement == .masked
                || unit.enablement == .maskedRuntime
            {
                badges.append(ServiceBadge(text: "masked", tone: .warning))
            }
            if unit.load == .notFound {
                badges.append(ServiceBadge(text: "not-found", tone: .neutral))
            }
            if unit.detail?.needDaemonReload == true {
                badges.append(ServiceBadge(text: "needs daemon-reload", tone: .warning))
            }
            return ServiceSummary(
                id: id,
                displayName: unit.name,
                subtitle: subtitle ?? unit.description ?? "",
                statusText: "\(unit.load.raw) / \(unit.active.raw) (\(unit.sub.raw))",
                health: unit.health,
                // systemd reports `MainPID=0` for every inactive unit; rendering "PID 0" would be
                // a fact we invented.
                pid: unit.detail?.mainPID.flatMap { $0 == 0 ? nil : $0 },
                badges: badges,
                isReadOnlyDefinition: true,
                needsAttention: unit.needsAttention,
                searchHaystack: (unit.name + " " + (unit.description ?? "") + " "
                    + (unit.detail?.fragmentPath ?? "")).lowercased())
        }
    }

    /// Switches on `loadState`, not on `health`: this is launchctl's own vocabulary, and
    /// `.orphanedDefinition` is a fact about the disk, not something launchctl said.
    private static func launchdStatusText(_ state: LoadState) -> String {
        switch state {
        case .loaded(let pid, _):
            if let pid { return "loaded, pid \(pid)" }
            return "loaded, idle"
        case .notLoaded: return "not loaded"
        case .unknown: return "unknown"
        }
    }
}

/// A count that can be unknown. `Int` cannot say "we never reached that host", and `0` there is
/// present-and-empty one level up from the domain map.
public enum ServiceCount: Hashable, Sendable {
    case known(Int)
    case unknown

    public var display: String {
        switch self {
        case .known(let n): return "\(n)"
        case .unknown: return "—"
        }
    }
}
