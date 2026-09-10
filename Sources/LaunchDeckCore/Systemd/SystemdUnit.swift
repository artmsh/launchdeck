import Foundation

/// Which manager on the host. Only `.system` is enumerated in this batch, but the type and the
/// argv builder are scope-generic so the user manager is a UI change, not a refactor.
public enum SystemdScope: Hashable, Sendable {
    case system
    case user(remoteLogin: String)

    /// Always passed explicitly, even though `--system` is systemd's default: an implicit scope
    /// resolves against the caller's manager and quietly hits the wrong service. Same discipline as
    /// README "Domains are not directories".
    public var flag: String {
        switch self {
        case .system: return "--system"
        case .user: return "--user"
        }
    }

    /// Goes into `ServiceID.scope`.
    public var identifier: String {
        switch self {
        case .system: return "system"
        case .user(let login): return "user:\(login)"
        }
    }

    /// The login name is not decoration: `--user` addresses the *transport login's* manager, which
    /// is root on a root transport and uid 1000 elsewhere. "systemd (user)" would assert nothing.
    public var displayName: String {
        switch self {
        case .system: return "System units"
        case .user(let login): return "User units (\(login))"
        }
    }
}

// MARK: - State words
//
// Every state enum carries BOTH `.unrecognised(String)` (a word we have no case for) and `.absent`
// (systemd reported nothing). Both render as unknown with the raw word in the tooltip. Nothing
// defaults: a missing word is never silently read as the common one.

public enum SystemdLoadState: Hashable, Sendable {
    case loaded, notFound, error, masked, badSetting, stub, merged
    case unrecognised(String)
    case absent

    public var raw: String {
        switch self {
        case .loaded: return "loaded"
        case .notFound: return "not-found"
        case .error: return "error"
        case .masked: return "masked"
        case .badSetting: return "bad-setting"
        case .stub: return "stub"
        case .merged: return "merged"
        case .unrecognised(let word): return word
        case .absent: return ""
        }
    }

    public static func parse(_ word: String) -> Self {
        switch word.trimmingCharacters(in: .whitespaces) {
        case "": return .absent
        case "loaded": return .loaded
        case "not-found": return .notFound
        case "error": return .error
        case "masked": return .masked
        case "bad-setting": return .badSetting
        case "stub": return .stub
        case "merged": return .merged
        case let other: return .unrecognised(other)
        }
    }
}

public enum SystemdActiveState: Hashable, Sendable {
    case active, reloading, inactive, failed, activating, deactivating, maintenance
    case unrecognised(String)
    case absent

    public var raw: String {
        switch self {
        case .active: return "active"
        case .reloading: return "reloading"
        case .inactive: return "inactive"
        case .failed: return "failed"
        case .activating: return "activating"
        case .deactivating: return "deactivating"
        case .maintenance: return "maintenance"
        case .unrecognised(let word): return word
        case .absent: return ""
        }
    }

    public static func parse(_ word: String) -> Self {
        switch word.trimmingCharacters(in: .whitespaces) {
        case "": return .absent
        case "active": return .active
        case "reloading": return .reloading
        case "inactive": return .inactive
        case "failed": return .failed
        case "activating": return .activating
        case "deactivating": return .deactivating
        case "maintenance": return .maintenance
        case let other: return .unrecognised(other)
        }
    }
}

/// SubState is open-ended per unit type. Carried and displayed, never enumerated.
public struct SystemdSubState: Hashable, Sendable {
    public let raw: String
    public var isRunning: Bool { raw == "running" }
    public init(raw: String) { self.raw = raw }
}

public enum SystemdEnablement: Hashable, Sendable {
    case enabled, enabledRuntime, disabled, masked, maskedRuntime, linked, linkedRuntime
    case alias, `static`, indirect, generated, transient, bad
    case unrecognised(String)
    case absent

    public var raw: String {
        switch self {
        case .enabled: return "enabled"
        case .enabledRuntime: return "enabled-runtime"
        case .disabled: return "disabled"
        case .masked: return "masked"
        case .maskedRuntime: return "masked-runtime"
        case .linked: return "linked"
        case .linkedRuntime: return "linked-runtime"
        case .alias: return "alias"
        case .static: return "static"
        case .indirect: return "indirect"
        case .generated: return "generated"
        case .transient: return "transient"
        case .bad: return "bad"
        case .unrecognised(let word): return word
        case .absent: return ""
        }
    }

    public static func parse(_ word: String) -> Self {
        switch word.trimmingCharacters(in: .whitespaces) {
        case "", "-": return .absent
        case "enabled": return .enabled
        case "enabled-runtime": return .enabledRuntime
        case "disabled": return .disabled
        case "masked": return .masked
        case "masked-runtime": return .maskedRuntime
        case "linked": return .linked
        case "linked-runtime": return .linkedRuntime
        case "alias": return .alias
        case "static": return .static
        case "indirect": return .indirect
        case "generated": return .generated
        case "transient": return .transient
        case "bad": return .bad
        case let other: return .unrecognised(other)
        }
    }

    /// Only these three can honestly be moved by `enable`/`disable`.
    public var isUserSwitchable: Bool {
        self == .enabled || self == .enabledRuntime || self == .disabled
    }

    /// Non-nil for every case where `isUserSwitchable` is false. The Enable control is HIDDEN with
    /// this as help text rather than shown in a false position.
    public var whyNotSwitchable: String? {
        switch self {
        case .enabled, .enabledRuntime, .disabled: return nil
        case .masked:
            return "This unit is masked. Unmask it before enable or disable can mean anything."
        case .maskedRuntime:
            return "This unit is masked until the next boot. Unmask it before enable or disable "
                + "can mean anything."
        case .linked:
            return "The unit file is a symlink from outside systemd's unit directories; "
                + "enable and disable are managed wherever that link is made."
        case .linkedRuntime:
            return "The unit file is a symlink made for this boot only; enable and disable are "
                + "managed wherever that link is made."
        case .alias:
            return "This name is an alias for another unit. Enable or disable the unit it "
                + "points at."
        case .static:
            return "This unit has no [Install] section; systemd cannot enable or disable it."
        case .indirect:
            return "This unit is enabled only indirectly, through another unit's [Install] "
                + "section."
        case .generated:
            return "A generator produced this unit at boot; there is no unit file to enable."
        case .transient:
            return "This unit exists only in memory; it has no unit file to enable."
        case .bad:
            return "systemd reports this unit file as bad; enable and disable would act on a "
                + "definition it cannot read."
        case .unrecognised(let word):
            return "systemd reported the unit-file state “\(word)”, which LaunchDeck does not "
                + "recognise."
        case .absent:
            return "systemd did not report a unit-file state for this unit."
        }
    }
}

public enum SystemdPreset: Hashable, Sendable {
    case enabled, disabled, ignored
    case unrecognised(String)
    /// `-` and `""` both land here — 178/297 of Ubuntu's preset column, 100% of NixOS's is
    /// `ignored`, so neither is an edge case worth defaulting.
    case absent

    public var raw: String {
        switch self {
        case .enabled: return "enabled"
        case .disabled: return "disabled"
        case .ignored: return "ignored"
        case .unrecognised(let word): return word
        case .absent: return ""
        }
    }

    public static func parse(_ word: String) -> Self {
        switch word.trimmingCharacters(in: .whitespaces) {
        case "", "-": return .absent
        case "enabled": return .enabled
        case "disabled": return .disabled
        case "ignored": return .ignored
        case let other: return .unrecognised(other)
        }
    }
}

// MARK: - The unit

/// Timestamps stay RAW strings: `ActiveEnterTimestamp=Sat 2026-08-29 08:01:39 EEST` is in the
/// remote host's locale and timezone. Parsing to a Date would silently reinterpret it in the Mac's.
public struct SystemdDetail: Hashable, Sendable {
    public let fragmentPath: String?
    public let dropInPaths: [String]
    public let type: String?
    public let mainPID: pid_t?
    public let execMainStatus: Int32?
    public let result: String?
    public let nRestarts: Int?
    public let triggeredBy: [String]
    public let following: String?
    public let canStart: Bool?
    public let canStop: Bool?
    public let loadError: String?
    public let activeEnterTimestamp: String?
    public let inactiveEnterTimestamp: String?
    public let needDaemonReload: Bool?

    /// Every field defaults to absent, so a parser that saw a partial `show` block builds a value
    /// carrying only what systemd actually said.
    public init(
        fragmentPath: String? = nil,
        dropInPaths: [String] = [],
        type: String? = nil,
        mainPID: pid_t? = nil,
        execMainStatus: Int32? = nil,
        result: String? = nil,
        nRestarts: Int? = nil,
        triggeredBy: [String] = [],
        following: String? = nil,
        canStart: Bool? = nil,
        canStop: Bool? = nil,
        loadError: String? = nil,
        activeEnterTimestamp: String? = nil,
        inactiveEnterTimestamp: String? = nil,
        needDaemonReload: Bool? = nil
    ) {
        self.fragmentPath = fragmentPath
        self.dropInPaths = dropInPaths
        self.type = type
        self.mainPID = mainPID
        self.execMainStatus = execMainStatus
        self.result = result
        self.nRestarts = nRestarts
        self.triggeredBy = triggeredBy
        self.following = following
        self.canStart = canStart
        self.canStop = canStop
        self.loadError = loadError
        self.activeEnterTimestamp = activeEnterTimestamp
        self.inactiveEnterTimestamp = inactiveEnterTimestamp
        self.needDaemonReload = needDaemonReload
    }
}

public struct SystemdUnit: Identifiable, Hashable, Sendable {
    public let host: HostID
    public let scope: SystemdScope
    /// Always carries the `.service` suffix. Never a bare stem.
    public let name: String
    /// nil when systemd echoed the unit id back as the description (its own no-unit-file
    /// fallback), so the UI shows no description rather than a fake one.
    public let description: String?
    public let load: SystemdLoadState
    public let active: SystemdActiveState
    public let sub: SystemdSubState
    public let enablement: SystemdEnablement
    public let vendorPreset: SystemdPreset
    public let detail: SystemdDetail?

    public var id: String { "\(host.token)|\(scope.identifier)|\(name)" }

    public init(
        host: HostID,
        scope: SystemdScope,
        name: String,
        description: String? = nil,
        load: SystemdLoadState,
        active: SystemdActiveState,
        sub: SystemdSubState,
        enablement: SystemdEnablement,
        vendorPreset: SystemdPreset,
        detail: SystemdDetail? = nil
    ) {
        self.host = host
        self.scope = scope
        self.name = name
        self.description = description
        self.load = load
        self.active = active
        self.sub = sub
        self.enablement = enablement
        self.vendorPreset = vendorPreset
        self.detail = detail
    }
}

extension SystemdUnit {
    /// Evaluated in this exact order. `.failed` is first because it is the one actionable fact and
    /// a unit can be both masked and last-failed.
    public var health: ServiceHealth {
        if active == .failed { return .failed }
        if load == .masked || enablement == .masked || enablement == .maskedRuntime {
            return .blocked
        }
        if load == .notFound || load == .error || load == .badSetting { return .noDefinition }
        if case .unrecognised = load { return .unknown }
        if load == .absent { return .unknown }
        if case .unrecognised = active { return .unknown }
        if active == .absent { return .unknown }
        if active == .active { return sub.isRunning ? .running : .activeIdle }
        if active == .activating || active == .reloading
            || active == .deactivating || active == .maintenance
        {
            return .activeIdle
        }
        return .stopped  // active == .inactive
    }

    /// Deliberately EXCLUDES "enabled but never started". The obvious rule
    /// (enabled && inactive && ActiveEnterTimestamp empty) is empirically false:
    /// `apt-daily.service` has `Result=success`, a populated `InactiveEnterTimestamp` and an EMPTY
    /// `ActiveEnterTimestamp`. A completed oneshot is indistinguishable from one that never ran, so
    /// the app says nothing rather than guessing.
    /// Also EXCLUDES `load == .notFound` (21/201 rows on Ubuntu): ordinary dependency-reference
    /// noise, not a defect. It gets `.noDefinition` instead, mirroring `.orphanedDefinition` sitting
    /// outside `.problems` today.
    public var needsAttention: Bool {
        if health == .failed { return true }
        if load == .error || load == .badSetting { return true }
        if let result = detail?.result, result != "success" { return true }  // flapping auto-restart
        return false
    }
}

public enum SystemdRisk: Hashable, Sendable { case routine, vendorOwned, lockoutRisk }

extension SystemdUnit {
    /// `transportUnitNames` are names the connect-time probe VERIFIED exist on this host.
    /// The wider network set is a clearly-labelled heuristic, never asserted.
    public func risk(transportUnitNames: Set<String>) -> SystemdRisk {
        if transportUnitNames.contains(name) || Self.networkHeuristicNames.contains(name) {
            return .lockoutRisk
        }
        // A checkable fact from `show`, and the honest analogue of `Job.isAppleOwned` — which is a
        // name prefix only because launchd offers nothing better.
        if let path = detail?.fragmentPath,
            path.hasPrefix("/usr/lib/systemd/") || path.hasPrefix("/lib/systemd/")
                || path.hasPrefix("/nix/store/")
        {
            return .vendorOwned
        }
        return .routine
    }

    public static let networkHeuristicNames: Set<String> = [
        "NetworkManager.service", "systemd-networkd.service", "dhcpcd.service",
        "tailscaled.service", "zerotier-one.service", "netbird.service",
        "firewalld.service", "nftables.service",
    ]
}
