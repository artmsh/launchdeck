import Foundation
import Testing

@testable import LaunchDeckCore

private let uid: uid_t = 501
private let userAgents = SearchPath(
    url: URL(filePath: "/Users/art/Library/LaunchAgents"),
    tier: .userWritable, isDaemon: false, displayName: "User Agents")
private let globalDaemons = SearchPath(
    url: URL(filePath: "/Library/LaunchDaemons"),
    tier: .rootWritable, isDaemon: true, displayName: "Global Daemons")

private func discovered(_ label: String, in path: SearchPath = userAgents) -> DiscoveredPlist {
    DiscoveredPlist(
        url: path.url.appending(path: "\(label).plist"), searchPath: path, label: label)
}

/// A real directory with one real plist in it — `loadJobs()` scans the filesystem, so the
/// failure-shape tests need somewhere deterministic to scan that is not the test machine.
private struct TemporaryAgentsDirectory {
    let searchPath: SearchPath

    init(label: String) throws {
        let url = URL(filePath: NSTemporaryDirectory())
            .appending(path: "launchdeck-tests-\(label)-\(ProcessInfo.processInfo.processIdentifier)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let plist = ["Label": label, "ProgramArguments": ["/bin/echo"]] as [String: Any]
        let data = try PropertyListSerialization.data(
            fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: url.appending(path: "\(label).plist"))
        searchPath = SearchPath(
            url: url, tier: .userWritable, isDaemon: false, displayName: "Temp Agents")
    }

    func remove() { try? FileManager.default.removeItem(at: searchPath.url) }
}

private struct StubLaunchctl: LaunchctlRunning {
    var exitCode: Int32
    var stdout: String = ""

    func run(_ arguments: [String]) async -> CommandResult {
        CommandResult(exitCode: exitCode, stdout: stdout, stderr: "")
    }

    func runPrivileged(_ arguments: [String], prompt: String) async -> CommandResult {
        await run(arguments)
    }
}

@Suite("browse list union")
struct BrowseUnion {
    @Test("Given a plist on disk that launchd has not loaded, it appears as notLoaded")
    func onDiskOnly() {
        let jobs = JobRepository.merge(
            discovered: [discovered("com.art.triage")],
            loadedByDomain: [.gui(uid: uid): [:]],
            overridesByDomain: [:],
            uid: uid)

        #expect(jobs.count == 1)
        #expect(jobs[0].health == .notLoaded)
        #expect(jobs[0].existsOnDisk == true)
    }

    @Test("Given a loaded job with no plist on disk, it still appears in the list")
    func loadedOnly() {
        let jobs = JobRepository.merge(
            discovered: [],
            loadedByDomain: [
                .gui(uid: uid): [
                    "com.apple.xpc.thing": LoadedEntry(
                        label: "com.apple.xpc.thing", pid: 42, lastExitStatus: nil)
                ]
            ],
            overridesByDomain: [:],
            uid: uid)

        #expect(jobs.count == 1)
        #expect(jobs[0].existsOnDisk == false)
        #expect(jobs[0].health == .running)
    }

    @Test("Given a plist and a matching loaded entry, they merge into one row not two")
    func mergesRatherThanDuplicating() {
        let jobs = JobRepository.merge(
            discovered: [discovered("com.art.triage")],
            loadedByDomain: [
                .gui(uid: uid): [
                    "com.art.triage": LoadedEntry(
                        label: "com.art.triage", pid: 51335, lastExitStatus: 0)
                ]
            ],
            overridesByDomain: [:],
            uid: uid)

        #expect(jobs.count == 1)
        #expect(jobs[0].health == .running)
        #expect(jobs[0].existsOnDisk == true)
    }

    @Test("Given the same label in the gui and system domains, both rows survive")
    func sameLabelInTwoDomains() {
        let jobs = JobRepository.merge(
            discovered: [
                discovered("com.openssh.sshd"),
                discovered("com.openssh.sshd", in: globalDaemons),
            ],
            loadedByDomain: [:],
            overridesByDomain: [:],
            uid: uid)

        #expect(jobs.count == 2)
        #expect(Set(jobs.map(\.domain)) == [.gui(uid: uid), .system])
    }

    @Test("Given an unenumerable domain, its disk jobs read as unknown not notLoaded")
    func unenumerableDomain() {
        let jobs = JobRepository.merge(
            discovered: [discovered("com.vendor.daemon", in: globalDaemons)],
            loadedByDomain: [:],
            overridesByDomain: [:],
            uid: uid)

        #expect(jobs[0].health == .unknown)
    }

    /// The `merge` tests above can hand in any shape they like; these two pin the shape
    /// `loadJobs()` actually produces when a launchctl call fails, because an earlier version
    /// always inserted an empty dictionary and so could never reach `.unknown` in production.
    @Test("Given a launchctl invocation that fails, the domain is absent so jobs read unknown")
    func failedEnumerationIsAbsentNotEmpty() async throws {
        let directory = try TemporaryAgentsDirectory(label: "com.art.probe")
        defer { directory.remove() }

        let jobs = await JobRepository(
            launchctl: StubLaunchctl(exitCode: 1), uid: uid,
            searchPaths: [directory.searchPath]
        ).loadJobs()

        #expect(jobs.count == 1)
        #expect(jobs[0].loadState == .unknown)
    }

    @Test("Given launchctl output that parses to nothing, the domain counts as unenumerated")
    func emptyParseIsTreatedAsFailure() async throws {
        // launchd always has services loaded, so zero parsed rows means the output format
        // moved — not that every job on the machine stopped.
        let directory = try TemporaryAgentsDirectory(label: "com.art.probe")
        defer { directory.remove() }

        let jobs = await JobRepository(
            launchctl: StubLaunchctl(exitCode: 0, stdout: "totally unexpected output\n"),
            uid: uid, searchPaths: [directory.searchPath]
        ).loadJobs()

        #expect(jobs.count == 1)
        #expect(jobs[0].loadState == .unknown)
    }

    @Test("Given launchctl output that parses normally, jobs are not blanket-unknown")
    func healthyEnumerationIsNotUnknown() async throws {
        let directory = try TemporaryAgentsDirectory(label: "com.art.probe")
        defer { directory.remove() }

        let jobs = await JobRepository(
            launchctl: StubLaunchctl(
                exitCode: 0, stdout: "PID\tStatus\tLabel\n-\t0\tcom.art.probe\n"),
            uid: uid, searchPaths: [directory.searchPath]
        ).loadJobs()

        #expect(jobs[0].loadState == .loaded(pid: nil, lastExitStatus: 0))
    }

    @Test("Given an override entry, it is carried onto the merged job")
    func carriesOverride() {
        let jobs = JobRepository.merge(
            discovered: [discovered("com.art.triage")],
            loadedByDomain: [.gui(uid: uid): [:]],
            overridesByDomain: [.gui(uid: uid): ["com.art.triage": .disabled]],
            uid: uid)

        #expect(jobs[0].overrideState == .disabled)
        #expect(jobs[0].health == .notLoadedDisabled)
    }

    @Test("Given a plist whose Label differs from its filename, the Label is what is matched")
    func labelWinsOverFilename() {
        let odd = DiscoveredPlist(
            url: URL(filePath: "/Users/art/Library/LaunchAgents/misnamed.plist"),
            searchPath: userAgents, label: "com.art.real")

        let jobs = JobRepository.merge(
            discovered: [odd],
            loadedByDomain: [
                .gui(uid: uid): [
                    "com.art.real": LoadedEntry(label: "com.art.real", pid: 7, lastExitStatus: nil)
                ]
            ],
            overridesByDomain: [:],
            uid: uid)

        #expect(jobs.count == 1)
        #expect(jobs[0].health == .running)
    }

    @Test("Given many jobs, the list is sorted case-insensitively by label")
    func sorted() {
        let jobs = JobRepository.merge(
            discovered: [discovered("Zeta"), discovered("alpha"), discovered("Mid")],
            loadedByDomain: [.gui(uid: uid): [:]],
            overridesByDomain: [:],
            uid: uid)

        #expect(jobs.map(\.label) == ["alpha", "Mid", "Zeta"])
    }
}
