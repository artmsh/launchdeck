import Foundation

/// A plist found by scanning a search path.
public struct DiscoveredPlist: Hashable, Sendable {
    public let url: URL
    public let searchPath: SearchPath
    /// The `Label` read from the file, falling back to the filename stem when unreadable.
    public let label: String

    public init(url: URL, searchPath: SearchPath, label: String) {
        self.url = url
        self.searchPath = searchPath
        self.label = label
    }
}

public enum PlistDiscovery {
    public static func scan(_ searchPaths: [SearchPath]) -> [DiscoveredPlist] {
        var found: [DiscoveredPlist] = []
        for searchPath in searchPaths {
            let contents =
                (try? FileManager.default.contentsOfDirectory(
                    at: searchPath.url, includingPropertiesForKeys: nil)) ?? []
            for url in contents where url.pathExtension == "plist" {
                found.append(
                    DiscoveredPlist(
                        url: url, searchPath: searchPath, label: readLabel(url: url)))
            }
        }
        return found
    }

    /// The Label key, not the filename — they disagree often enough to matter, and launchd
    /// only ever honours the Label.
    static func readLabel(url: URL) -> String {
        let stem = url.deletingPathExtension().lastPathComponent
        guard let data = try? Data(contentsOf: url),
            let plist = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil) as? [String: Any],
            let label = plist["Label"] as? String, !label.isEmpty
        else { return stem }
        return label
    }
}

/// Builds the browse list: plists on disk ∪ jobs launchd has loaded.
public struct JobRepository: Sendable {
    private let launchctl: LaunchctlRunning
    private let uid: uid_t
    private let searchPaths: [SearchPath]

    public init(launchctl: LaunchctlRunning, uid: uid_t, searchPaths: [SearchPath]) {
        self.launchctl = launchctl
        self.uid = uid
        self.searchPaths = searchPaths
    }

    public func loadJobs() async -> [Job] {
        let discovered = PlistDiscovery.scan(searchPaths)

        async let guiLoaded = fetchGuiLoaded()
        async let systemLoaded = fetchSystemLoaded()
        async let guiOverrides = fetchOverrides(domain: .gui(uid: uid))
        async let systemOverrides = fetchOverrides(domain: .system)

        // A domain we failed to enumerate is deliberately *absent* from this dictionary, not
        // present-and-empty. Present-and-empty would render every one of its jobs as a
        // confident "Not loaded" — the exact wrong answer in the filter this app exists for.
        var loadedByDomain: [ServiceDomain: [String: LoadedEntry]] = [:]
        loadedByDomain[.gui(uid: uid)] = await guiLoaded
        loadedByDomain[.system] = await systemLoaded
        let overridesByDomain: [ServiceDomain: [String: OverrideState]] = [
            .gui(uid: uid): await guiOverrides,
            .system: await systemOverrides,
        ]

        return Self.merge(
            discovered: discovered,
            loadedByDomain: loadedByDomain,
            overridesByDomain: overridesByDomain,
            uid: uid)
    }

    /// Pure merge, split out so the union rules are testable without a live launchd.
    public static func merge(
        discovered: [DiscoveredPlist],
        loadedByDomain: [ServiceDomain: [String: LoadedEntry]],
        overridesByDomain: [ServiceDomain: [String: OverrideState]],
        uid: uid_t
    ) -> [Job] {
        var jobs: [Job] = []
        var claimed: Set<String> = []

        for plist in discovered {
            let domain = plist.searchPath.domain(uid: uid)
            let loaded = loadedByDomain[domain]
            let entry = loaded?[plist.label]
            jobs.append(
                Job(
                    label: plist.label,
                    domain: domain,
                    plistURL: plist.url,
                    tier: plist.searchPath.tier,
                    loadState: state(for: entry, domainEnumerated: loaded != nil),
                    overrideState: overridesByDomain[domain]?[plist.label] ?? .unset))
            claimed.insert(domain.serviceTarget(label: plist.label))
        }

        // Jobs launchd has loaded with no plist we can see: submitted programmatically, or
        // defined somewhere outside the scanned directories. They are real and must be listed.
        for (domain, entries) in loadedByDomain {
            for (label, entry) in entries
            where !claimed.contains(domain.serviceTarget(label: label)) {
                jobs.append(
                    Job(
                        label: label,
                        domain: domain,
                        plistURL: nil,
                        tier: .immutable,
                        loadState: state(for: entry, domainEnumerated: true),
                        overrideState: overridesByDomain[domain]?[label] ?? .unset))
            }
        }

        return jobs.sorted {
            $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending
        }
    }

    private static func state(for entry: LoadedEntry?, domainEnumerated: Bool) -> LoadState {
        guard domainEnumerated else { return .unknown }
        guard let entry else { return .notLoaded }
        return .loaded(pid: entry.pid, lastExitStatus: entry.lastExitStatus)
    }

    /// nil means "could not enumerate". A parse that yields nothing counts as failure too:
    /// launchd always has services loaded, so zero rows means the output format moved, not
    /// that the domain is empty.
    private func fetchGuiLoaded() async -> [String: LoadedEntry]? {
        let result = await launchctl.run(["list"])
        guard result.succeeded else { return nil }
        return Self.index(LaunchctlParser.parseList(result.stdout))
    }

    /// `launchctl list` covers only the caller's domain, so the system domain goes through
    /// `print`'s services block — the only enumeration available without root.
    private func fetchSystemLoaded() async -> [String: LoadedEntry]? {
        let result = await launchctl.run(["print", "system"])
        guard result.succeeded else { return nil }
        return Self.index(LaunchctlParser.parsePrintServices(result.stdout))
    }

    private static func index(_ entries: [LoadedEntry]) -> [String: LoadedEntry]? {
        guard !entries.isEmpty else { return nil }
        return Dictionary(
            entries.map { ($0.label, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func fetchOverrides(domain: ServiceDomain) async -> [String: OverrideState] {
        let result = await launchctl.run(["print-disabled", domain.target])
        guard result.succeeded else { return [:] }
        return LaunchctlParser.parseDisabled(result.stdout)
    }

    /// Raw `launchctl print` for the detail pane. Shown as text only — its format is not
    /// contractual and nothing is parsed out of it.
    public func rawPrint(_ job: Job) async -> String {
        let result = await launchctl.run(["print", job.serviceTarget])
        return result.succeeded ? result.stdout : result.message
    }
}
