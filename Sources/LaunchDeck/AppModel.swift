import AppKit
import Foundation
import LaunchDeckCore
import Observation

/// The one place UI state lives. Every backend interaction goes through `LaunchDeckCore`.
///
/// The absent-key discipline is load-bearing throughout: `systemdUnits` and `hostStates` have no
/// "empty means empty" case, so a source that was never read is a missing key rather than a
/// confident zero.
@MainActor
@Observable
final class AppModel {
    // MARK: - Sources

    let crontab = CrontabModel()
    private(set) var jobs: [Job] = []
    /// The local launchd enumeration has no failure arm — `loadJobs()` returns a non-optional
    /// array — so "never enumerated" needs its own flag, or the sidebar would show a confident 0
    /// for the whole first second of every launch.
    private(set) var hasEnumeratedLocalJobs = false
    private(set) var backgroundItems: BackgroundItemState = .unavailable(.notLoaded)
    private(set) var hosts: [RemoteHost] = []
    /// A host absent from this map has never been probed. `.probing` is NOT `.failed`.
    private(set) var hostStates: [HostID: HostState] = [:]
    /// A host absent from this map is UNENUMERATED. There is no empty-array-means-empty case:
    /// a host with zero units never reaches here, because a zero-row parse is a failure.
    private(set) var systemdUnits: [HostID: [SystemdUnit]] = [:]
    /// Names the connect-time probe verified. Empty is a real answer here — `SystemdUnit.risk`
    /// falls back to the labelled heuristic — so this one needs no absent/empty distinction.
    private(set) var transportUnits: [HostID: Set<String>] = [:]

    // MARK: - UI state

    var selection: SidebarSelection = .localDefault
    var rowSelection: RowSelection?
    var searchText = ""
    /// Default false — `developer`-kind BTM rows are grouping records, not user settings.
    var showsBTMGroupingRecords = false
    private(set) var isLoading = false
    private(set) var isLoadingBackgroundItems = false
    var statusMessage: String?
    var statusIsError = false

    // MARK: - Collaborators

    private let searchPaths: [SearchPath]
    private let launchctl: LaunchctlRunning
    private let repository: JobRepository
    private let backgroundItemStore: BackgroundItemStore
    private let defaults: UserDefaults
    private let sshOptions: SSHOptions
    /// The reverse of `BackgroundItemIndex`: BTM record → local job. Rebuilt with the job list so
    /// the Autostart detail pane's "Show job" link costs a dictionary lookup, not a scan of ~900
    /// jobs per rendered row.
    private var jobsByPlistPath: [String: Job] = [:]
    private var jobsByLabel: [String: Job] = [:]
    /// Projections are cached per host because they are pure in their source: nine sidebar counts
    /// plus the status bar plus the row list would otherwise re-project ~1000 jobs — lowercasing a
    /// search haystack for each — on every keystroke in the search field.
    private var summaryCache: [HostID: [ServiceSummary]] = [:]
    let controller: JobController
    let store: PlistStore

    init(
        launchctl: LaunchctlRunning = SystemLaunchctl(),
        backgroundItemStore: BackgroundItemStore = BackgroundItemStore(),
        defaults: UserDefaults = .standard
    ) {
        let home = URL(filePath: NSHomeDirectory())
        self.searchPaths = SearchPath.standard(home: home)
        self.launchctl = launchctl
        self.repository = JobRepository(
            launchctl: launchctl, uid: getuid(), searchPaths: searchPaths)
        self.controller = JobController(launchctl: launchctl)
        self.store = PlistStore(launchctl: launchctl)
        self.backgroundItemStore = backgroundItemStore
        self.defaults = defaults
        self.sshOptions = Self.makeSSHOptions()
        self.hosts = HostRegistry.decode(defaults.data(forKey: HostRegistry.defaultsKey))
    }

    /// ssh refuses the *entire* invocation when `ControlPath` expands past `sun_path`, so a socket
    /// path we cannot guarantee is dropped rather than passed and hoped for. The directory is ours
    /// to create: ssh will not make it, and mode 0700 is not a default worth inheriting.
    private static func makeSSHOptions() -> SSHOptions {
        var options = SSHOptions()
        guard
            let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return options }
        let base = caches.appending(path: "LaunchDeck")
        guard let path = ControlSocket.path(cacheDirectory: base) else { return options }
        try? FileManager.default.createDirectory(
            at: ControlSocket.directory(in: base), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        options.controlPath = path
        return options
    }

    // MARK: - Derived

    /// Every row for the current selection, already projected. Empty for `.crontab`/`.autostart`.
    var visibleRows: [ServiceSummary] {
        guard selection.section.listsServices, let rows = summaries(for: selection) else {
            return []
        }
        let needle = searchText.lowercased()
        return
            rows
            .filter { matches($0, selection.section) }
            .filter { needle.isEmpty || $0.searchHaystack.contains(needle) }
            .sorted {
                $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
    }

    /// Resolved against the whole source rather than `visibleRows`, so typing in the search field
    /// does not deselect the row the user is reading — and a `rowSelection` carried over from
    /// another section resolves to nil on its own, without a `didSet` racing the sidebar.
    var selectedService: ServiceRef? {
        guard case .service(let id) = rowSelection, let refs = sourceRefs(for: selection) else {
            return nil
        }
        return refs.first { $0.id == id }
    }

    var selectedBackgroundItem: BackgroundItem? {
        guard case .backgroundItem(let uuid) = rowSelection,
            case .indexed(let index) = backgroundItems
        else { return nil }
        return index.snapshot.items.first { $0.uuid == uuid }
    }

    /// `.unknown` whenever the source behind this row was not read. NEVER 0 in that case.
    func count(for section: SidebarSection, on host: HostID) -> ServiceCount {
        guard section.listsServices else { return .unknown }
        guard let rows = summaries(for: SidebarSelection(host: host, section: section)) else {
            return .unknown
        }
        return .known(rows.count { matches($0, section) })
    }

    /// Unchanged from the launchd-only app. Local search paths only.
    func directoryName(_ job: Job) -> String {
        guard let url = job.plistURL else { return "Loaded only" }
        return SearchPath.displayName(forPlistAt: url, in: searchPaths) ?? "Other"
    }

    /// The words the content column shows instead of "No results" when nothing was enumerated.
    /// A named reason, never an empty list: the two are different facts.
    func unenumeratedReason(for selection: SidebarSelection) -> String {
        guard !selection.host.isLocal else {
            return "LaunchDeck has not finished reading launchd on this Mac."
        }
        switch hostStates[selection.host] {
        case .probing: return "Checking the connection to \(selection.host.description)…"
        case .failed(let failure): return failure.description
        case .ready:
            return "\(selection.host.description) answered, but systemd did not return a unit "
                + "list LaunchDeck could read."
        case nil:
            return "\(selection.host.description) has not been contacted yet."
        }
    }

    /// nil means UNENUMERATED. The one place the sidebar count, the row list, the status bar and
    /// the empty-state overlay all read their "do we know anything at all" answer from.
    private func sourceRefs(for selection: SidebarSelection) -> [ServiceRef]? {
        guard isEnumerated(selection) else { return nil }
        if selection.host.isLocal { return jobs.map(ServiceRef.launchd) }
        return (systemdUnits[selection.host] ?? []).map(ServiceRef.systemd)
    }

    /// The "do we know anything at all" predicate itself, with no array built to answer it.
    private func isEnumerated(_ selection: SidebarSelection) -> Bool {
        guard selection.section.listsServices else { return false }
        if selection.host.isLocal { return hasEnumeratedLocalJobs }
        // A host mid-probe or failed reports `—`, even while its last good rows stay on screen:
        // the rows are what we last saw, and the count is what we know right now.
        return hostStates[selection.host]?.capabilities != nil
            && systemdUnits[selection.host] != nil
    }

    /// The projected rows behind `selection`, or nil for the same UNENUMERATED case `sourceRefs`
    /// reports. Reads the cache: nine sidebar counts, the status bar and the row list all call
    /// this on every keystroke, and re-projecting ~1000 jobs (lowercasing a haystack each time)
    /// per call is the difference between a responsive search field and a stuttering one.
    private func summaries(for selection: SidebarSelection) -> [ServiceSummary]? {
        guard isEnumerated(selection) else { return nil }
        return summaryCache[selection.host] ?? []
    }

    /// Called from every place a host's source is replaced. The cache is a pure function of
    /// `jobs`/`systemdUnits`, so it is rebuilt with them rather than invalidated lazily — a lazy
    /// fill would have to mutate during `body`, which `@Observable` reads as a write cycle.
    private func rebuildSummaries(for host: HostID) {
        if host.isLocal {
            summaryCache[host] = jobs.map { ServiceRef.launchd($0) }.map(summary(for:))
        } else {
            summaryCache[host] = systemdUnits[host]?.map { ServiceRef.systemd($0) }
                .map(summary(for:))
        }
    }

    private func summary(for ref: ServiceRef) -> ServiceSummary {
        switch ref {
        case .launchd(let job): return ref.summary(subtitle: directoryName(job))
        case .systemd: return ref.summary(subtitle: nil)
        }
    }

    /// `.problems` is `needsAttention` and nothing else. A per-backend clause here is how the one
    /// filter this app exists for silently acquires a launchd-shaped definition.
    private func matches(_ summary: ServiceSummary, _ section: SidebarSection) -> Bool {
        switch section {
        case .all, .systemdSystem: return true
        case .problems: return summary.needsAttention
        case .crontab, .autostart: return false
        case .userAgents, .globalAgents, .globalDaemons, .systemAgents, .systemDaemons:
            return summary.subtitle == section.searchPathDisplayName
        }
    }

    // MARK: - Refresh

    /// Toolbar ⌘R. Refreshes the CURRENT selection's source only, so a slow host cannot make a
    /// local refresh feel broken.
    func refresh() async {
        switch selection.section {
        case .crontab:
            guard !crontab.isDirty else {
                report(error: "Save your crontab edits first, or use Reload to discard them.")
                return
            }
            await crontab.load()
        case .autostart:
            // Deliberately not awaited: `sfltool dumpbtm` has been measured writing nothing for
            // 90 seconds, and ⌘R must return to the user immediately whatever it is doing.
            Task { await refreshBackgroundItems() }
        default:
            if selection.host.isLocal {
                await refreshLocalJobs()
            } else {
                await refreshHost(selection.host)
            }
        }
    }

    /// Launch. Local launchd first, then every registered host concurrently, each with its own
    /// deadline. One host's failure never clears another's rows.
    func refreshAll() async {
        await refreshLocalJobs()
        let ids = hosts.map { HostID.remote(alias: $0.alias) }
        guard !ids.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            for id in ids {
                group.addTask { await self.refreshHost(id) }
            }
        }
    }

    func refreshLocalJobs() async {
        isLoading = true
        defer { isLoading = false }
        jobs = await repository.loadJobs()
        hasEnumeratedLocalJobs = true
        var byPath: [String: Job] = [:]
        var byLabel: [String: Job] = [:]
        for job in jobs {
            if let url = job.plistURL {
                let key = SearchPath.comparablePath(url)
                if byPath[key] == nil { byPath[key] = job }
            }
            if byLabel[job.label] == nil { byLabel[job.label] = job }
        }
        jobsByPlistPath = byPath
        jobsByLabel = byLabel
        rebuildSummaries(for: .local)
    }

    func refreshHost(_ id: HostID) async {
        guard case .remote(let alias) = id else { return await refreshLocalJobs() }
        hostStates[id] = .probing
        let state = await HostHandshake(runner: runner(alias: alias)).probe()
        hostStates[id] = state
        guard let capabilities = state.capabilities,
            let systemctl = capabilities.toolPaths["systemctl"]
        else { return }
        let repository = SystemdRepository(
            runner: runner(alias: alias, escalation: capabilities.escalation), host: id,
            systemctlPath: systemctl)
        // Assigned only on success. A failed enumeration leaves the previous rows alone and lets
        // `hostStates` carry the bad news — replacing them with `[]` would report a host with no
        // services, which is a claim no failure entitles us to make.
        if let units = await repository.loadUnits(scope: .system) {
            systemdUnits[id] = units
            rebuildSummaries(for: id)
        }
        transportUnits[id] = await repository.probeTransportUnitNames()
    }

    /// Independent, non-blocking lane. Never awaited by `refresh()` or by any mutation.
    func refreshBackgroundItems() async {
        guard !isLoadingBackgroundItems else { return }
        isLoadingBackgroundItems = true
        defer { isLoadingBackgroundItems = false }
        backgroundItems = await backgroundItemStore.load()
    }

    // MARK: - Joins

    func btmVerdict(for job: Job) -> BTMVerdict {
        backgroundItems.verdict(for: job)
    }

    /// Reverse of `btmVerdict`, keyed the same way `BackgroundItemIndex` keys its own tables so
    /// the two directions cannot disagree about what a match is.
    func matchedJob(for item: BackgroundItem) -> Job? {
        guard item.kind.isLaunchdBacked else { return nil }
        if let url = item.absolutePlistURL,
            let job = jobsByPlistPath[SearchPath.comparablePath(url)]
        {
            return job
        }
        if let label = item.strippedLabel, let job = jobsByLabel[label] { return job }
        return nil
    }

    /// The only mutation LaunchDeck offers for a BTM record: `sfltool` has no per-item
    /// enable/disable verb at all, and the pane itself declares this URL scheme.
    func openLoginItemsSettings() {
        guard
            let url = URL(
                string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")
        else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Injection for the model-free systemd views

    func transportUnitNames(for host: HostID) -> Set<String> {
        transportUnits[host] ?? []
    }

    func escalation(for host: HostID) -> PrivilegeEscalation {
        guard !host.isLocal else { return .notNeeded }
        guard let capabilities = hostStates[host]?.capabilities else {
            return .unavailable(
                reason: "LaunchDeck has not finished checking this host's connection yet.")
        }
        return capabilities.escalation
    }

    /// nil unless the host is `.ready` and the handshake actually found journalctl — a Logs tab
    /// that says so beats one that shows an empty transcript.
    func journalSource(for unit: SystemdUnit) -> LogSource? {
        guard case .remote(let alias) = unit.host,
            let capabilities = hostStates[unit.host]?.capabilities,
            let journalctl = capabilities.toolPaths["journalctl"]
        else { return nil }
        let remote = RemoteCommand.string(
            executable: journalctl,
            arguments: [unit.scope.flag, "-u", unit.name, "-n", "200", "--follow", "--no-pager"])
        return .journal(
            host: unit.host, scope: unit.scope, unit: unit.name, journalctlPath: journalctl,
            sshArguments: SSHArguments.build(
                alias: alias, options: sshOptions, remoteCommand: remote))
    }

    func definition(for unit: SystemdUnit) async -> Result<SystemdDefinition, String> {
        guard case .remote(let alias) = unit.host,
            let capabilities = hostStates[unit.host]?.capabilities,
            let systemctl = capabilities.toolPaths["systemctl"]
        else {
            return .failure(hostNotReadyMessage(for: unit.host))
        }
        return await SystemdRepository(
            runner: runner(alias: alias, escalation: capabilities.escalation), host: unit.host,
            systemctlPath: systemctl
        ).definition(for: unit)
    }

    // MARK: - Mutation

    /// Every mutation refreshes afterwards — the tri-state is exactly what the user is
    /// checking, and a stale badge after a toggle is worse than no badge.
    func perform(_ operation: JobOperation, on job: Job) async {
        let outcome = await controller.perform(operation, on: job)
        report(outcome)
        await refreshLocalJobs()
    }

    func setEnabled(_ enabled: Bool, on job: Job) async {
        report(await controller.setEnabled(enabled, on: job))
        await refreshLocalJobs()
    }

    func reload(_ job: Job) async {
        report(await controller.reload(job))
        await refreshLocalJobs()
    }

    /// Re-reads ONLY the affected unit and patches that row. A full systemd enumeration is three
    /// commands and ~100 KB; paying that per button press would make every click feel broken.
    func perform(_ operation: SystemdOperation, on unit: SystemdUnit) async {
        guard case .remote(let alias) = unit.host,
            let capabilities = hostStates[unit.host]?.capabilities,
            let systemctl = capabilities.toolPaths["systemctl"]
        else {
            // Refused before any argv is built, in the spirit of `Job.bootstrapBlockedByOverride`.
            report(
                OperationOutcome(succeeded: false, message: hostNotReadyMessage(for: unit.host)))
            return
        }
        let transport = runner(alias: alias, escalation: capabilities.escalation)
        let outcome = await SystemdController(
            runner: transport, systemctlPath: systemctl, escalation: capabilities.escalation
        ).perform(operation, on: unit)
        report(outcome)

        let repository = SystemdRepository(
            runner: transport, host: unit.host, systemctlPath: systemctl)
        guard let refreshed = await repository.reloadOne(unit),
            var units = systemdUnits[unit.host],
            let index = units.firstIndex(where: { $0.id == unit.id })
        else { return }
        units[index] = refreshed
        systemdUnits[unit.host] = units
        rebuildSummaries(for: unit.host)
    }

    func rawPrint(_ job: Job) async -> String {
        await repository.rawPrint(job)
    }

    // MARK: - Hosts

    func addHost(alias: String, displayName: String) async {
        guard HostAlias.validate(alias) == nil else { return }
        let name = displayName.trimmingCharacters(in: .whitespaces)
        let host = RemoteHost(alias: alias, displayName: name.isEmpty ? alias : name)
        hosts = HostRegistry.adding(host, to: hosts)
        persistHosts()
        await refreshHost(.remote(alias: alias))
    }

    func removeHost(_ id: HostID) {
        guard case .remote(let alias) = id else { return }
        hosts = HostRegistry.removing(alias: alias, from: hosts)
        hostStates[id] = nil
        systemdUnits[id] = nil
        summaryCache[id] = nil
        transportUnits[id] = nil
        persistHosts()
        if selection.host == id {
            selection = .localDefault
            rowSelection = nil
        }
    }

    func probeHost(_ id: HostID) async {
        await refreshHost(id)
    }

    /// Used by the add sheet to check a host BEFORE it is saved. A host is never added blind.
    func testConnection(alias: String) async -> HostState {
        await HostHandshake(runner: runner(alias: alias)).probe()
    }

    private func persistHosts() {
        defaults.set(HostRegistry.encode(hosts), forKey: HostRegistry.defaultsKey)
    }

    /// The default escalation refuses: a runner built before the handshake has completed has no
    /// business escalating anything.
    private func runner(
        alias: String,
        escalation: PrivilegeEscalation = .unavailable(
            reason: "LaunchDeck has not finished checking this host's connection yet.")
    ) -> SSHRunner {
        SSHRunner(alias: alias, options: sshOptions, escalation: escalation)
    }

    private func hostNotReadyMessage(for host: HostID) -> String {
        switch hostStates[host] {
        case .probing:
            return "LaunchDeck is still checking the connection to \(host.description)."
        case .failed(let failure):
            return "\(host.description) is not reachable. \(failure.description)"
        case .ready:
            return "\(host.description) answered, but LaunchDeck found no systemctl on it."
        case nil:
            return "\(host.description) has not been contacted yet."
        }
    }

    // MARK: - Status

    func report(_ outcome: OperationOutcome) {
        statusMessage = outcome.message
        statusIsError = !outcome.succeeded
    }

    func report(error: String) {
        statusMessage = error
        statusIsError = true
    }

    func report(info: String) {
        statusMessage = info
        statusIsError = false
    }
}
