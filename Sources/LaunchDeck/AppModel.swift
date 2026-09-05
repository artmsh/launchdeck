import Foundation
import LaunchDeckCore
import Observation

/// The one place UI state lives. All launchd interaction goes through `LaunchDeckCore`.
@MainActor
@Observable
final class AppModel {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case userAgents = "User Agents"
        case globalAgents = "Global Agents"
        case globalDaemons = "Global Daemons"
        case systemAgents = "System Agents"
        case systemDaemons = "System Daemons"
        case problems = "Needs attention"
        case crontab = "User Crontab"

        var id: String { rawValue }
    }

    let crontab = CrontabModel()
    private(set) var jobs: [Job] = []
    private(set) var isLoading = false
    var searchText = ""
    var filter: Filter = .userAgents
    var selectedJobID: Job.ID?
    var statusMessage: String?
    var statusIsError = false

    private let uid = getuid()
    private let searchPaths: [SearchPath]
    private let launchctl: LaunchctlRunning
    private let repository: JobRepository
    let controller: JobController
    let store: PlistStore

    init(launchctl: LaunchctlRunning = SystemLaunchctl()) {
        let home = URL(filePath: NSHomeDirectory())
        self.searchPaths = SearchPath.standard(home: home)
        self.launchctl = launchctl
        self.repository = JobRepository(
            launchctl: launchctl, uid: getuid(), searchPaths: searchPaths)
        self.controller = JobController(launchctl: launchctl)
        self.store = PlistStore(launchctl: launchctl)
    }

    var selectedJob: Job? {
        jobs.first { $0.id == selectedJobID }
    }

    /// Search matches the label and the plist path — people look for jobs by either.
    var visibleJobs: [Job] {
        jobs.filter { job in
            guard matches(job, filter) else { return false }
            guard !searchText.isEmpty else { return true }
            let needle = searchText.lowercased()
            if job.label.lowercased().contains(needle) { return true }
            return job.plistURL?.path(percentEncoded: false).lowercased().contains(needle) == true
        }
    }

    /// Pure — takes the filter as a parameter. An earlier version assigned `self.filter`
    /// to reuse this from `counts(for:)`, which wrote observable state during `body`
    /// evaluation and spun SwiftUI in an endless invalidation loop.
    private func matches(_ job: Job, _ filter: Filter) -> Bool {
        switch filter {
        case .crontab:
            return false
        case .all:
            return true
        case .problems:
            // The state this app exists to surface: defined but not actually running.
            return job.health == .notLoaded || job.health == .notLoadedDisabled
        case .userAgents:
            return directoryName(job) == "User Agents"
        case .globalAgents:
            return directoryName(job) == "Global Agents"
        case .globalDaemons:
            return directoryName(job) == "Global Daemons"
        case .systemAgents:
            return directoryName(job) == "System Agents"
        case .systemDaemons:
            return directoryName(job) == "System Daemons"
        }
    }

    func directoryName(_ job: Job) -> String {
        guard let url = job.plistURL else { return "Loaded only" }
        return SearchPath.displayName(forPlistAt: url, in: searchPaths) ?? "Other"
    }

    func counts(for filter: Filter) -> Int {
        jobs.count { matches($0, filter) }
    }

    func refresh() async {
        if filter == .crontab {
            guard !crontab.isDirty else {
                report(error: "Save your crontab edits first, or use Reload to discard them.")
                return
            }
            await crontab.load()
            return
        }
        isLoading = true
        defer { isLoading = false }
        jobs = await repository.loadJobs()
    }

    func rawPrint(_ job: Job) async -> String {
        await repository.rawPrint(job)
    }

    /// Every mutation refreshes afterwards — the tri-state is exactly what the user is
    /// checking, and a stale badge after a toggle is worse than no badge.
    func perform(_ operation: JobOperation, on job: Job) async {
        let outcome = await controller.perform(operation, on: job)
        report(outcome)
        await refresh()
    }

    func setEnabled(_ enabled: Bool, on job: Job) async {
        report(await controller.setEnabled(enabled, on: job))
        await refresh()
    }

    func reload(_ job: Job) async {
        report(await controller.reload(job))
        await refresh()
    }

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
