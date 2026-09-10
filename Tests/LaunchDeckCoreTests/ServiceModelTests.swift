import Foundation
import Testing

@testable import LaunchDeckCore

// No fixture files are read here: every value is constructed in code. The journalctl meta lines in
// `journal log source` are quoted verbatim from the real capture
// `scratchpad/fixtures/journalctl-fancontrol-ubuntu.txt` (lines 3, 24 and 25) rather than copied as
// a fixture file, because that capture belongs to another unit's fixture set.

private func job(
    label: String = "com.art.job",
    domain: ServiceDomain = .gui(uid: 501),
    plistURL: URL? = URL(filePath: "/Users/art/Library/LaunchAgents/com.art.job.plist"),
    tier: PrivilegeTier = .userWritable,
    loadState: LoadState = .notLoaded,
    overrideState: OverrideState = .unset
) -> Job {
    Job(
        label: label, domain: domain, plistURL: plistURL, tier: tier,
        loadState: loadState, overrideState: overrideState)
}

private func unit(
    host: HostID = .remote(alias: "nixos"),
    scope: SystemdScope = .system,
    name: String = "sshd.service",
    description: String? = "SSH Daemon",
    load: SystemdLoadState = .loaded,
    active: SystemdActiveState = .active,
    sub: String = "running",
    enablement: SystemdEnablement = .enabled,
    vendorPreset: SystemdPreset = .absent,
    detail: SystemdDetail? = nil
) -> SystemdUnit {
    SystemdUnit(
        host: host, scope: scope, name: name, description: description, load: load,
        active: active, sub: SystemdSubState(raw: sub), enablement: enablement,
        vendorPreset: vendorPreset, detail: detail)
}

/// One row of the launchd health table. Carrying the expected `JobHealth` alongside the `Job` is
/// what stops the regression assertion below from passing vacuously on a mis-built job.
private struct LaunchdHealthCase: Sendable, CustomStringConvertible {
    let expected: JobHealth
    let job: Job
    var description: String { expected.label }
}

private let launchdHealthCases: [LaunchdHealthCase] = [
    LaunchdHealthCase(
        expected: .running, job: job(loadState: .loaded(pid: 51335, lastExitStatus: nil))),
    LaunchdHealthCase(
        expected: .loadedIdle, job: job(loadState: .loaded(pid: nil, lastExitStatus: 0))),
    LaunchdHealthCase(
        expected: .notLoaded, job: job(loadState: .notLoaded, overrideState: .unset)),
    LaunchdHealthCase(
        expected: .notLoadedDisabled, job: job(loadState: .notLoaded, overrideState: .disabled)),
    LaunchdHealthCase(
        expected: .orphanedDefinition, job: job(plistURL: nil, loadState: .notLoaded)),
    LaunchdHealthCase(expected: .unknown, job: job(loadState: .unknown)),
]

@Suite("launchd row projection")
struct LaunchdProjection {
    @Test(
        "Given every JobHealth, needsAttention still means exactly notLoaded or disabled",
        arguments: launchdHealthCases)
    fileprivate func problemsPredicateIsUnchanged(_ testCase: LaunchdHealthCase) {
        #expect(testCase.job.health == testCase.expected)

        let summary = ServiceRef.launchd(testCase.job).summary(subtitle: nil)

        #expect(
            summary.needsAttention
                == (testCase.job.health == .notLoaded
                    || testCase.job.health == .notLoadedDisabled))
    }

    @Test(
        "Given every JobHealth, the search haystack is still label plus plist path, lowercased",
        arguments: launchdHealthCases)
    fileprivate func searchHaystackIsUnchanged(_ testCase: LaunchdHealthCase) {
        let subject = testCase.job
        let summary = ServiceRef.launchd(subject).summary(subtitle: "User Agents")

        #expect(
            summary.searchHaystack
                == (subject.label + " "
                    + (subject.plistURL?.path(percentEncoded: false) ?? "")).lowercased())
    }

    @Test("Given a job with no plist, the haystack keeps its trailing separator")
    func haystackKeepsTrailingSpace() {
        let summary = ServiceRef.launchd(job(plistURL: nil)).summary(subtitle: nil)

        #expect(summary.searchHaystack == "com.art.job ")
    }

    @Test("Given a running job, statusText repeats launchctl's own words")
    func statusTextIsVerbatim() {
        let running = ServiceRef.launchd(
            job(loadState: .loaded(pid: 51335, lastExitStatus: nil))
        ).summary(subtitle: nil)
        let idle = ServiceRef.launchd(job(loadState: .loaded(pid: nil, lastExitStatus: 0)))
            .summary(subtitle: nil)
        let unreadable = ServiceRef.launchd(job(loadState: .unknown)).summary(subtitle: nil)

        #expect(running.statusText == "loaded, pid 51335")
        #expect(idle.statusText == "loaded, idle")
        #expect(unreadable.statusText == "unknown")
    }

    @Test("Given a job with no plist on disk, statusText is launchd's fact, not the disk's")
    func orphanStatusText() {
        let summary = ServiceRef.launchd(job(plistURL: nil)).summary(subtitle: nil)

        #expect(summary.statusText == "not loaded")
        #expect(summary.health == .noDefinition)
    }

    @Test("Given a loaded job that is disabled in the override database, it carries the badge")
    func overrideBadge() {
        let loaded = ServiceRef.launchd(
            job(loadState: .loaded(pid: 42, lastExitStatus: nil), overrideState: .disabled)
        ).summary(subtitle: nil)
        let notLoaded = ServiceRef.launchd(
            job(loadState: .notLoaded, overrideState: .disabled)
        ).summary(subtitle: nil)

        #expect(loaded.badges == [ServiceBadge(text: "override: disabled", tone: .warning)])
        // Not loaded plus disabled is already said by the `.blocked` badge; a second label would
        // be the same fact twice.
        #expect(notLoaded.badges.isEmpty)
    }

    @Test("Given a SIP-immutable plist that exists, the definition is read-only")
    func readOnlyDefinition() {
        let onDisk = ServiceRef.launchd(
            job(
                plistURL: URL(filePath: "/System/Library/LaunchDaemons/com.apple.x.plist"),
                tier: .immutable)
        ).summary(subtitle: nil)
        // A job launchd holds with no plist we can see has no definition to be read-only about.
        let missing = ServiceRef.launchd(job(plistURL: nil, tier: .immutable))
            .summary(subtitle: nil)

        #expect(onDisk.isReadOnlyDefinition)
        #expect(missing.isReadOnlyDefinition == false)
    }

    @Test("Given no subtitle, the launchd row shows an empty one rather than inventing a path")
    func subtitleFallback() {
        #expect(ServiceRef.launchd(job()).summary(subtitle: nil).subtitle == "")
        #expect(ServiceRef.launchd(job()).summary(subtitle: "User Agents").subtitle == "User Agents")
    }

    @Test("Given a launchd job, its identity carries the domain as the scope")
    func identity() {
        let id = ServiceRef.launchd(job(domain: .gui(uid: 501))).id

        #expect(id.host == .local)
        #expect(id.backend == .launchd)
        #expect(id.scope == "gui/501")
        #expect(id.name == "com.art.job")
        #expect(id.stringValue == "local|launchd|gui/501|com.art.job")
    }
}

@Suite("health vocabulary")
struct HealthVocabulary {
    @Test("Given the seven health states, no two share a symbol")
    func symbolsAreDistinct() {
        let symbols = Set(ServiceHealth.allCases.map(\.symbolName))

        #expect(symbols.count == ServiceHealth.allCases.count)
    }

    @Test("Given the seven health states, exactly one renders a literal word")
    func onlyUnknownShowsAChip() {
        let literal = ServiceHealth.allCases.filter(\.showsLiteralChip)

        #expect(literal == [.unknown])
    }

    @Test("Given every JobHealth, it maps to a ServiceHealth and never to failed")
    func launchdNeverFails() {
        let mapped: [ServiceHealth] = [
            JobHealth.running, .loadedIdle, .notLoaded, .notLoadedDisabled, .orphanedDefinition,
            .unknown,
        ].map(\.serviceHealth)

        #expect(mapped == [.running, .activeIdle, .stopped, .blocked, .noDefinition, .unknown])
        #expect(mapped.contains(.failed) == false)
    }

    @Test("Given a count that was never read, it renders an em dash and not a zero")
    func unknownCountIsNotZero() {
        #expect(ServiceCount.unknown.display == "\u{2014}")
        #expect(ServiceCount.known(0).display == "0")
        #expect(ServiceCount.unknown != ServiceCount.known(0))
    }
}

@Suite("systemd state words")
struct SystemdStateWords {
    @Test("Given an empty word, every state parses to absent rather than to its common value")
    func emptyIsAbsent() {
        #expect(SystemdLoadState.parse("") == .absent)
        #expect(SystemdActiveState.parse("") == .absent)
        #expect(SystemdEnablement.parse("") == .absent)
        #expect(SystemdPreset.parse("") == .absent)
    }

    @Test("Given the dash systemd prints for no unit file, enablement and preset are absent")
    func dashIsAbsent() {
        #expect(SystemdEnablement.parse("-") == .absent)
        #expect(SystemdPreset.parse("-") == .absent)
    }

    @Test("Given a word we have no case for, it is kept verbatim as unrecognised")
    func unrecognisedKeepsTheWord() {
        #expect(SystemdLoadState.parse("half-loaded") == .unrecognised("half-loaded"))
        #expect(SystemdActiveState.parse("refusing") == .unrecognised("refusing"))
        #expect(SystemdEnablement.parse("enabled-somehow") == .unrecognised("enabled-somehow"))
        #expect(SystemdPreset.parse("maybe") == .unrecognised("maybe"))
        #expect(SystemdLoadState.parse("half-loaded").raw == "half-loaded")
    }

    @Test("Given the words systemd actually prints, each round-trips to its own raw value")
    func rawRoundTrips() {
        for word in ["loaded", "not-found", "error", "masked", "bad-setting", "stub", "merged"] {
            #expect(SystemdLoadState.parse(word).raw == word)
        }
        for word in [
            "active", "reloading", "inactive", "failed", "activating", "deactivating",
            "maintenance",
        ] {
            #expect(SystemdActiveState.parse(word).raw == word)
        }
        for word in [
            "enabled", "enabled-runtime", "disabled", "masked", "masked-runtime", "linked",
            "linked-runtime", "alias", "static", "indirect", "generated", "transient", "bad",
        ] {
            #expect(SystemdEnablement.parse(word).raw == word)
        }
        for word in ["enabled", "disabled", "ignored"] {
            #expect(SystemdPreset.parse(word).raw == word)
        }
    }

    @Test("Given a state that cannot be switched, there is always a sentence saying why")
    func everyUnswitchableStateExplainsItself() {
        let unswitchable: [SystemdEnablement] = [
            .masked, .maskedRuntime, .linked, .linkedRuntime, .alias, .static, .indirect,
            .generated, .transient, .bad, .unrecognised("enabled-somehow"), .absent,
        ]

        for state in unswitchable {
            #expect(state.isUserSwitchable == false, "\(state.raw) must not be switchable")
            #expect(state.whyNotSwitchable != nil, "\(state.raw) must explain itself")
        }
        for state: SystemdEnablement in [.enabled, .enabledRuntime, .disabled] {
            #expect(state.isUserSwitchable)
            #expect(state.whyNotSwitchable == nil)
        }
    }

    @Test("Given an unrecognised unit-file state, the explanation quotes systemd's own word")
    func unrecognisedExplanationQuotesTheWord() {
        let explanation = SystemdEnablement.unrecognised("enabled-somehow").whyNotSwitchable

        #expect(explanation?.contains("enabled-somehow") == true)
    }
}

@Suite("systemd health")
struct SystemdHealth {
    @Test("Given a unit that is both masked and failed, failure wins")
    func failureIsCheckedFirst() {
        let subject = unit(load: .masked, active: .failed, sub: "failed", enablement: .masked)

        #expect(subject.health == .failed)
        #expect(subject.needsAttention)
    }

    @Test("Given a masked unit, it is blocked whichever axis reports the mask")
    func maskIsBlocked() {
        #expect(unit(load: .masked, active: .inactive, sub: "dead").health == .blocked)
        #expect(
            unit(load: .loaded, active: .inactive, sub: "dead", enablement: .masked).health
                == .blocked)
        #expect(
            unit(load: .loaded, active: .inactive, sub: "dead", enablement: .maskedRuntime).health
                == .blocked)
    }

    @Test("Given a dependency reference to a unit that does not exist, it is not a defect")
    func notFoundIsNoise() {
        let subject = unit(
            name: "auditd.service", description: nil, load: .notFound, active: .inactive,
            sub: "dead", enablement: .absent)

        #expect(subject.health == .noDefinition)
        #expect(subject.needsAttention == false)
    }

    @Test("Given a load state systemd never reported, the verdict is unknown and not stopped")
    func absentLoadIsUnknown() {
        #expect(unit(load: .absent, active: .absent, sub: "").health == .unknown)
        #expect(unit(load: .unrecognised("half-loaded"), active: .active).health == .unknown)
        #expect(unit(load: .loaded, active: .absent, sub: "").health == .unknown)
        #expect(unit(load: .loaded, active: .unrecognised("refusing"), sub: "").health == .unknown)
    }

    @Test("Given an active unit, running is decided by the sub state and nothing else")
    func activeSplitsOnSubState() {
        #expect(unit(active: .active, sub: "running").health == .running)
        #expect(unit(active: .active, sub: "exited").health == .activeIdle)
    }

    @Test("Given a transitional unit, it is loaded rather than guessed either way")
    func transitionalIsActiveIdle() {
        for state: SystemdActiveState in [.activating, .reloading, .deactivating, .maintenance] {
            #expect(unit(active: state, sub: "start").health == .activeIdle)
        }
    }

    @Test("Given an inactive unit, it is stopped")
    func inactiveIsStopped() {
        #expect(unit(active: .inactive, sub: "dead").health == .stopped)
    }

    @Test("Given a completed oneshot, it does not need attention")
    func completedOneshotIsQuiet() {
        let subject = unit(
            name: "apt-daily.service", active: .inactive, sub: "dead",
            detail: SystemdDetail(
                result: "success", activeEnterTimestamp: "",
                inactiveEnterTimestamp: "Wed 2026-09-09 18:36:03 EEST"))

        #expect(subject.needsAttention == false)
    }

    @Test("Given a unit whose last result was not success, it needs attention even while starting")
    func flappingRestartNeedsAttention() {
        let subject = unit(
            active: .activating, sub: "auto-restart",
            detail: SystemdDetail(result: "exit-code", nRestarts: 5))

        #expect(subject.health == .activeIdle)
        #expect(subject.needsAttention)
    }

    @Test("Given a broken unit file, it needs attention")
    func brokenUnitFileNeedsAttention() {
        #expect(unit(load: .error, active: .inactive, sub: "dead").needsAttention)
        #expect(unit(load: .badSetting, active: .inactive, sub: "dead").needsAttention)
    }
}

@Suite("systemd row projection")
struct SystemdProjection {
    @Test("Given a unit, statusText repeats systemd's three words verbatim")
    func statusTextIsVerbatim() {
        let summary = ServiceRef.systemd(unit()).summary(subtitle: nil)

        #expect(summary.statusText == "loaded / active (running)")
    }

    @Test("Given MainPID zero, the row shows no pid at all")
    func mainPIDZeroIsNothing() {
        let inactive = ServiceRef.systemd(
            unit(active: .inactive, sub: "dead", detail: SystemdDetail(mainPID: 0))
        ).summary(subtitle: nil)
        let running = ServiceRef.systemd(unit(detail: SystemdDetail(mainPID: 4242)))
            .summary(subtitle: nil)

        #expect(inactive.pid == nil)
        #expect(running.pid == 4242)
    }

    @Test("Given a masked, missing or stale unit, the row carries systemd's own labels")
    func badges() {
        let masked = ServiceRef.systemd(unit(load: .masked, active: .inactive, sub: "dead"))
            .summary(subtitle: nil)
        let missing = ServiceRef.systemd(unit(load: .notFound, active: .inactive, sub: "dead"))
            .summary(subtitle: nil)
        let stale = ServiceRef.systemd(unit(detail: SystemdDetail(needDaemonReload: true)))
            .summary(subtitle: nil)

        #expect(masked.badges == [ServiceBadge(text: "masked", tone: .warning)])
        #expect(missing.badges == [ServiceBadge(text: "not-found", tone: .neutral)])
        #expect(stale.badges == [ServiceBadge(text: "needs daemon-reload", tone: .warning)])
    }

    @Test("Given no description, the systemd row shows nothing rather than the unit id again")
    func subtitleFallsBackToDescription() {
        #expect(ServiceRef.systemd(unit()).summary(subtitle: nil).subtitle == "SSH Daemon")
        #expect(ServiceRef.systemd(unit(description: nil)).summary(subtitle: nil).subtitle == "")
        #expect(ServiceRef.systemd(unit()).summary(subtitle: "System units").subtitle
            == "System units")
    }

    @Test("Given a unit, the search haystack covers name, description and fragment path")
    func searchHaystack() {
        let summary = ServiceRef.systemd(
            unit(detail: SystemdDetail(fragmentPath: "/nix/store/AbC-sshd.service"))
        ).summary(subtitle: nil)

        #expect(summary.searchHaystack == "sshd.service ssh daemon /nix/store/abc-sshd.service")
    }

    @Test("Given a systemd unit, its definition is never offered for editing")
    func definitionsAreReadOnly() {
        #expect(ServiceRef.systemd(unit()).summary(subtitle: nil).isReadOnlyDefinition)
    }

    @Test("Given a systemd unit, its identity carries the host, the scope and the suffix")
    func identity() {
        let ref = ServiceRef.systemd(unit(host: .remote(alias: "nixos"), scope: .system))

        #expect(ref.backend == .systemd)
        #expect(ref.id.stringValue == "ssh:nixos|systemd|system|sshd.service")
        #expect(
            unit(scope: .user(remoteLogin: "root")).id == "ssh:nixos|user:root|sshd.service")
    }

    @Test("Given a host, its token never collides with another host's")
    func hostTokens() {
        #expect(HostID.local.token == "local")
        #expect(HostID.remote(alias: "nixos").token == "ssh:nixos")
        #expect(HostID.local.isLocal)
        #expect(HostID.remote(alias: "local").isLocal == false)
    }
}

@Suite("systemd risk")
struct SystemdRiskRules {
    @Test("Given the unit that carries this ssh session, stopping it is a lockout risk")
    func verifiedTransportUnit() {
        let subject = unit(name: "sshd.service")

        #expect(subject.risk(transportUnitNames: ["sshd.service"]) == .lockoutRisk)
    }

    @Test("Given a networking unit we did not verify, the heuristic still warns")
    func networkHeuristic() {
        #expect(unit(name: "tailscaled.service").risk(transportUnitNames: []) == .lockoutRisk)
        #expect(unit(name: "nftables.service").risk(transportUnitNames: []) == .lockoutRisk)
    }

    @Test("Given a fragment under the vendor directories, it is vendor owned")
    func vendorOwned() {
        for path in [
            "/usr/lib/systemd/system/cron.service", "/lib/systemd/system/cron.service",
            "/nix/store/abc-unit/cron.service",
        ] {
            let subject = unit(
                name: "cron.service", detail: SystemdDetail(fragmentPath: path))

            #expect(subject.risk(transportUnitNames: []) == .vendorOwned)
        }
    }

    @Test("Given an admin's own unit, acting on it is routine")
    func routine() {
        let subject = unit(
            name: "myapp.service",
            detail: SystemdDetail(fragmentPath: "/etc/systemd/system/myapp.service"))

        #expect(subject.risk(transportUnitNames: []) == .routine)
    }

    @Test("Given no fragment path at all, we do not claim ownership either way")
    func unknownFragment() {
        #expect(unit(name: "myapp.service").risk(transportUnitNames: []) == .routine)
    }
}

@Suite("journal log source")
struct JournalLogSource {
    private let source = LogSource.journal(
        host: .remote(alias: "nixos"), scope: .system, unit: "sshd.service",
        journalctlPath: "/run/current-system/sw/bin/journalctl",
        sshArguments: ["-o", "BatchMode=yes", "--", "nixos", "'journalctl' '-u' 'sshd.service'"])

    @Test("Given a journal source, its identity separates host, scope and unit")
    func identity() {
        #expect(source.id == "journal:ssh:nixos:system:sshd.service")
        #expect(source.title == "journal (sshd.service)")
    }

    @Test("Given a journal source, the tail runs ssh with the argv the transport built")
    func commandGoesThroughSSH() {
        let (executable, arguments) = source.command

        #expect(executable == "/usr/bin/ssh")
        #expect(arguments.first == "-o")
        #expect(arguments.contains("nixos"))
    }

    @Test("Given journalctl's own commentary, it is recognised as meta and not as a log line")
    func metaLines() {
        #expect(LogSource.isJournalMetaLine("-- No entries --"))
        #expect(LogSource.isJournalMetaLine("-- Boot 1f33d0bf81414219b03860e4a9de91ef --"))
        #expect(LogSource.isJournalMetaLine("-- Reboot --"))
        #expect(
            LogSource.isJournalMetaLine(
                "-- Journal begins at Wed 2026-07-15 20:39:35 UTC, ends at Fri 2026-09-09 ..."))
    }

    @Test("Given a real log line, it is not mistaken for commentary")
    func contentLines() {
        #expect(
            LogSource.isJournalMetaLine(
                "2026-07-15T20:39:35+00:00 homelab systemd[1]: fancontrol.service: Failed with "
                    + "result 'exit-code'.") == false)
        // The capture script's own separator, which is not journalctl output.
        #expect(LogSource.isJournalMetaLine("--- nonexistent ---") == false)
        #expect(LogSource.isJournalMetaLine("") == false)
    }
}
