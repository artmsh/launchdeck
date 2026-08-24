import Foundation
import Testing

@testable import LaunchDeckCore

private let uid: uid_t = 501

private func job(
    label: String = "com.art.job",
    domain: ServiceDomain = .gui(uid: uid),
    plistURL: URL? = URL(filePath: "/Users/art/Library/LaunchAgents/com.art.job.plist"),
    tier: PrivilegeTier = .userWritable,
    loadState: LoadState = .notLoaded,
    overrideState: OverrideState = .unset
) -> Job {
    Job(
        label: label, domain: domain, plistURL: plistURL, tier: tier,
        loadState: loadState, overrideState: overrideState)
}

@Suite("job health")
struct JobHealthState {
    @Test("Given a plist on disk that launchd never bootstrapped, it is notLoaded not disabled")
    func onDiskButNotBootstrapped() {
        let subject = job(loadState: .notLoaded, overrideState: .unset)

        #expect(subject.health == .notLoaded)
    }

    @Test("Given a job loaded with a pid, it is running")
    func running() {
        let subject = job(loadState: .loaded(pid: 51335, lastExitStatus: 0))

        #expect(subject.health == .running)
    }

    @Test("Given a job loaded without a pid, it is loaded and idle, not stopped")
    func loadedIdle() {
        let subject = job(loadState: .loaded(pid: nil, lastExitStatus: 0))

        #expect(subject.health == .loadedIdle)
    }

    @Test("Given an unloaded job blocked in the override database, it is disabled")
    func overrideDisabled() {
        let subject = job(loadState: .notLoaded, overrideState: .disabled)

        #expect(subject.health == .notLoadedDisabled)
    }

    @Test("Given a loaded job with no plist we can see, it is an orphaned definition")
    func orphaned() {
        let subject = job(plistURL: nil, loadState: .notLoaded)

        #expect(subject.health == .orphanedDefinition)
    }

    @Test("Given a domain we could not enumerate, it is unknown rather than notLoaded")
    func unknownDomain() {
        let subject = job(loadState: .unknown)

        #expect(subject.health == .unknown)
    }

    @Test("Given a job that is loaded, an override of disabled does not make it read as stopped")
    func loadedAndOverrideDisabledAreIndependentAxes() {
        let subject = job(
            loadState: .loaded(pid: 900, lastExitStatus: 0), overrideState: .disabled)

        #expect(subject.health == .running)
        #expect(subject.overrideState == .disabled)
    }
}

@Suite("service targets")
struct ServiceTargets {
    @Test("Given a gui domain, it builds gui/<uid>/<label>")
    func guiTarget() {
        #expect(ServiceDomain.gui(uid: 501).serviceTarget(label: "a.b") == "gui/501/a.b")
    }

    @Test("Given the system domain, it builds system/<label>")
    func systemTarget() {
        #expect(ServiceDomain.system.serviceTarget(label: "a.b") == "system/a.b")
    }

    @Test("Given a LaunchAgents directory under /System, it still resolves to the gui domain")
    func systemDirectoryIsStillGuiDomain() {
        let paths = SearchPath.standard(home: URL(filePath: "/Users/art"))
        let systemAgents = paths.first { $0.displayName == "System Agents" }!

        #expect(systemAgents.domain(uid: 501) == .gui(uid: 501))
        #expect(systemAgents.tier == .immutable)
    }

    @Test("Given a LaunchDaemons directory, it resolves to the system domain")
    func daemonsAreSystemDomain() {
        let paths = SearchPath.standard(home: URL(filePath: "/Users/art"))
        let globalDaemons = paths.first { $0.displayName == "Global Daemons" }!

        #expect(globalDaemons.domain(uid: 501) == .system)
        #expect(globalDaemons.tier == .rootWritable)
    }
}

@Suite("search path attribution")
struct SearchPathAttribution {
    private let paths = SearchPath.standard(home: URL(filePath: "/Users/art"))

    @Test("Given a plist in the user agents directory, it is attributed there")
    func userAgents() {
        let url = URL(filePath: "/Users/art/Library/LaunchAgents/com.art.job.plist")

        #expect(SearchPath.displayName(forPlistAt: url, in: paths) == "User Agents")
    }

    @Test("Given a directory URL carrying a trailing slash, it still matches")
    func trailingSlashDoesNotDefeatMatching() {
        // deletingLastPathComponent() produces ".../LaunchAgents/", which is not URL-equal
        // to the URL built from the plain path — the whole reason this compares strings.
        let url = URL(filePath: "/Users/art/Library/LaunchAgents/").appending(path: "a.plist")

        #expect(SearchPath.displayName(forPlistAt: url, in: paths) == "User Agents")
    }

    @Test("Given each standard directory, every one is attributed")
    func everyStandardDirectoryResolves() {
        for path in paths {
            let url = path.url.appending(path: "x.plist")

            #expect(SearchPath.displayName(forPlistAt: url, in: paths) == path.displayName)
        }
    }

    @Test("Given a plist outside the scanned directories, it is unattributed")
    func unknownDirectory() {
        let url = URL(filePath: "/opt/homebrew/Cellar/thing/x.plist")

        #expect(SearchPath.displayName(forPlistAt: url, in: paths) == nil)
    }

    @Test("Given a path with a redundant component, it is normalised before comparing")
    func standardizesPath() {
        let url = URL(filePath: "/Users/art/Library/../Library/LaunchAgents/a.plist")

        #expect(SearchPath.displayName(forPlistAt: url, in: paths) == "User Agents")
    }
}

@Suite("operation arguments")
struct OperationArguments {
    @Test("Given bootstrap, it passes the domain and the plist path, not a service target")
    func bootstrapTakesAPath() {
        let arguments = JobController.arguments(for: .bootstrap, job: job())

        #expect(
            arguments == [
                "bootstrap", "gui/501", "/Users/art/Library/LaunchAgents/com.art.job.plist",
            ])
    }

    @Test("Given bootstrap on a job with no plist, it yields no arguments")
    func bootstrapNeedsAPlist() {
        #expect(JobController.arguments(for: .bootstrap, job: job(plistURL: nil)) == nil)
    }

    @Test("Given bootout, it passes a service target")
    func bootoutTakesATarget() {
        #expect(
            JobController.arguments(for: .bootout, job: job()) == ["bootout", "gui/501/com.art.job"]
        )
    }

    @Test("Given enable, it passes a service target and does not load anything")
    func enableTakesATarget() {
        #expect(
            JobController.arguments(for: .enable, job: job()) == ["enable", "gui/501/com.art.job"])
        #expect(JobOperation.enable.affectsOverrideDatabase == true)
        #expect(JobOperation.bootstrap.affectsOverrideDatabase == false)
    }

    @Test("Given a system-domain job, it requires an administrator prompt")
    func systemNeedsPrivilege() {
        #expect(JobController.needsPrivilege(for: job(domain: .system)) == true)
        #expect(JobController.needsPrivilege(for: job()) == false)
    }
}

@Suite("bootstrap refusal")
struct BootstrapRefusal {
    @Test("Given an unloaded job disabled in the override database, bootstrap is pre-empted")
    func blockedByOverride() async {
        let subject = job(loadState: .notLoaded, overrideState: .disabled)
        #expect(subject.bootstrapBlockedByOverride == true)

        let controller = JobController(launchctl: FakeLaunchctl())
        let outcome = await controller.perform(.bootstrap, on: subject)

        #expect(outcome.succeeded == false)
        #expect(outcome.message.contains("Enable it first"))
    }

    @Test("Given a merely unset override, bootstrap is allowed to proceed")
    func unsetIsNotBlocked() async {
        let subject = job(loadState: .notLoaded, overrideState: .unset)
        #expect(subject.bootstrapBlockedByOverride == false)

        let fake = FakeLaunchctl()
        let outcome = await JobController(launchctl: fake).perform(.bootstrap, on: subject)

        #expect(outcome.succeeded == true)
        #expect(await fake.invocations.first?.first == "bootstrap")
    }

    @Test("Given a job with no plist, bootstrap explains why rather than failing opaquely")
    func orphanExplains() async {
        let controller = JobController(launchctl: FakeLaunchctl())
        let outcome = await controller.perform(.bootstrap, on: job(plistURL: nil))

        #expect(outcome.succeeded == false)
        #expect(outcome.message.contains("submitted programmatically"))
    }
}

@Suite("Apple-owned guard")
struct AppleOwnedGuard {
    @Test("Given an Apple label, it is flagged so the UI can require a typed confirmation")
    func appleLabels() {
        #expect(job(label: "com.apple.Siri.agent").isAppleOwned == true)
        #expect(job(label: "com.openssh.sshd").isAppleOwned == true)
    }

    @Test("Given a third-party label, it is not flagged")
    func thirdPartyLabels() {
        #expect(job(label: "com.art.slack-triage").isAppleOwned == false)
        #expect(job(label: "homebrew.mxcl.postgresql@17").isAppleOwned == false)
    }
}

actor FakeLaunchctl: LaunchctlRunning {
    private(set) var invocations: [[String]] = []
    var result = CommandResult(exitCode: 0, stdout: "", stderr: "")

    func run(_ arguments: [String]) async -> CommandResult {
        invocations.append(arguments)
        return result
    }

    func runPrivileged(_ arguments: [String], prompt: String) async -> CommandResult {
        invocations.append(["<privileged>"] + arguments)
        return result
    }
}
