import Foundation

/// Whether launchd currently holds a definition for this label.
///
/// Independent of ``OverrideState``: `bootstrap`/`bootout` move this axis and leave the
/// override database alone.
public enum LoadState: Hashable, Sendable {
    /// launchd knows the job. `pid` is nil when it is loaded but not currently executing;
    /// `lastExitStatus` is nil when it has not run yet this boot.
    case loaded(pid: pid_t?, lastExitStatus: Int32?)
    /// The plist exists on disk but launchd has no definition for it.
    case notLoaded
    /// We could not read the domain (system domain without the privilege to enumerate it).
    case unknown

    public var isLoaded: Bool {
        if case .loaded = self { return true }
        return false
    }

    public var isRunning: Bool {
        if case .loaded(let pid, _) = self { return pid != nil }
        return false
    }
}

/// The launchd override database verdict, from `launchctl print-disabled <domain>`.
///
/// This — *not* the plist's legacy `Disabled` key — is the source of truth. `enable`/`disable`
/// move this axis and do not load or unload anything.
public enum OverrideState: String, Hashable, Sendable {
    case enabled
    case disabled
    /// No entry in the override database. Behaves as enabled, but is not the same value:
    /// only an explicit `disabled` blocks a `bootstrap`.
    case unset
}

/// A launchd job as the union of what is on disk and what launchd has loaded.
///
/// Both halves are optional: a plist can sit on disk unloaded (the common misconfiguration),
/// and a loaded job can have no plist we can see (submitted programmatically, or defined in a
/// directory we did not scan).
public struct Job: Identifiable, Hashable, Sendable {
    public let label: String
    public let domain: ServiceDomain
    public let plistURL: URL?
    public let tier: PrivilegeTier
    public let loadState: LoadState
    public let overrideState: OverrideState

    public var id: String { domain.serviceTarget(label: label) }
    public var serviceTarget: String { domain.serviceTarget(label: label) }
    public var existsOnDisk: Bool { plistURL != nil }

    public init(
        label: String,
        domain: ServiceDomain,
        plistURL: URL?,
        tier: PrivilegeTier,
        loadState: LoadState,
        overrideState: OverrideState
    ) {
        self.label = label
        self.domain = domain
        self.plistURL = plistURL
        self.tier = tier
        self.loadState = loadState
        self.overrideState = overrideState
    }

    /// Apple's own jobs. Booting these out can brick a login session, so the UI gates them
    /// behind a typed-label confirmation.
    public var isAppleOwned: Bool {
        label.hasPrefix("com.apple.") || label.hasPrefix("com.openssh.")
            || label.hasPrefix("application.com.apple.")
    }

    /// A copy with a different load state, for reasoning about a job mid-operation — after a
    /// `bootout` the in-hand value still says "loaded" and would defeat the guards below.
    public func withLoadState(_ state: LoadState) -> Job {
        Job(
            label: label, domain: domain, plistURL: plistURL, tier: tier,
            loadState: state, overrideState: overrideState)
    }

    /// A `bootstrap` against an explicitly disabled service fails. Surface that up front
    /// instead of letting the user hit a confusing error.
    public var bootstrapBlockedByOverride: Bool {
        !loadState.isLoaded && overrideState == .disabled
    }
}

/// The one-glance summary the browse list shows. Deliberately not a boolean —
/// "on disk but never bootstrapped" is its own state and the most common real defect.
public enum JobHealth: Sendable {
    case running
    case loadedIdle
    case notLoaded
    case notLoadedDisabled
    case orphanedDefinition
    case unknown

    public var label: String {
        switch self {
        case .running: return "Running"
        case .loadedIdle: return "Loaded"
        case .notLoaded: return "Not loaded"
        case .notLoadedDisabled: return "Disabled"
        case .orphanedDefinition: return "No plist"
        case .unknown: return "Unknown"
        }
    }
}

extension Job {
    public var health: JobHealth {
        switch loadState {
        case .unknown: return .unknown
        case .loaded(let pid, _): return pid != nil ? .running : .loadedIdle
        case .notLoaded:
            if !existsOnDisk { return .orphanedDefinition }
            return overrideState == .disabled ? .notLoadedDisabled : .notLoaded
        }
    }
}
