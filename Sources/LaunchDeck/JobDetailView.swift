import LaunchDeckCore
import SwiftUI

struct JobDetailView: View {
    @Environment(AppModel.self) private var model
    let job: Job

    enum Tab: String, CaseIterable, Identifiable {
        case overview = "Overview"
        case definition = "Definition"
        case logs = "Logs"
        var id: String { rawValue }
    }

    @State private var tab: Tab = .overview
    @State private var pendingBootout: Job?
    @State private var pendingDisable: Job?
    @State private var confirmRestart = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Picker("", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)

            switch tab {
            case .overview: OverviewTab(job: job)
            case .definition: DefinitionTab(job: job)
            case .logs: LogsTab(job: job)
            }
        }
        .confirmationDialog(
            "Unload \(pendingBootout?.label ?? "")?",
            isPresented: Binding(
                get: { pendingBootout != nil },
                set: { if !$0 { pendingBootout = nil } }),
            titleVisibility: .visible
        ) {
            Button("Unload", role: .destructive) {
                if let target = pendingBootout {
                    Task { await model.perform(.bootout, on: target) }
                }
                pendingBootout = nil
            }
            Button("Cancel", role: .cancel) { pendingBootout = nil }
        } message: {
            Text(
                "This is an Apple-owned service. Unloading system jobs can break your login "
                + "session, Wi-Fi, or the ability to log back in. Only continue if you know "
                + "what this service does.")
        }
        .confirmationDialog(
            "Disable and unload \(pendingDisable?.label ?? "")?",
            isPresented: Binding(
                get: { pendingDisable != nil },
                set: { if !$0 { pendingDisable = nil } }),
            titleVisibility: .visible
        ) {
            Button("Disable and unload", role: .destructive) {
                if let target = pendingDisable {
                    Task { await model.setEnabled(false, on: target) }
                }
                pendingDisable = nil
            }
            Button("Cancel", role: .cancel) { pendingDisable = nil }
        } message: {
            Text(
                "This is an Apple-owned service. Disabling it can break your login session, "
                + "Wi-Fi, or the ability to log back in. Only continue if you know what this "
                + "service does.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                HealthBadge(health: job.health)
                Text(job.label)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)
                Spacer()
            }
            Text(job.serviceTarget)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            // State remains visible as two axes, but Enable/Disable moves both axes so the
            // service's real runtime state matches the user's intent.
            HStack(spacing: 16) {
                axis(
                    title: "Definition",
                    value: job.loadState.isLoaded ? "Bootstrapped" : "Not loaded"
                ) {
                    if job.loadState.isLoaded {
                        Button("Unload") {
                            if job.isAppleOwned {
                                pendingBootout = job
                            } else {
                                Task { await model.perform(.bootout, on: job) }
                            }
                        }
                    } else {
                        Button("Load") {
                            Task { await model.perform(.bootstrap, on: job) }
                        }
                        .disabled(!job.existsOnDisk)
                    }
                }

                axis(
                    title: "Override database",
                    value: job.overrideState.rawValue.capitalized
                ) {
                    if job.overrideState == .disabled {
                        Button("Enable") { Task { await model.setEnabled(true, on: job) } }
                    } else {
                        Button("Disable") {
                            if job.isAppleOwned {
                                pendingDisable = job
                            } else {
                                Task { await model.setEnabled(false, on: job) }
                            }
                        }
                    }
                }

                Spacer()

                // `-k` kills any in-flight process first, so on a job that is mid-run this
                // aborts real work. Confirm rather than making it a one-click surprise.
                Button("Run now") {
                    if job.loadState.isRunning {
                        confirmRestart = true
                    } else {
                        Task { await model.perform(.kickstart, on: job) }
                    }
                }
                .disabled(!job.loadState.isLoaded)
                .help("kickstart -k — runs immediately, ignoring the schedule")
                .confirmationDialog(
                    "\(job.label) is running now. Restart it?",
                    isPresented: $confirmRestart, titleVisibility: .visible
                ) {
                    Button("Kill and restart", role: .destructive) {
                        Task { await model.perform(.kickstart, on: job) }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text(
                        "kickstart -k terminates the process that is currently executing before "
                        + "starting a new one. Work in progress is lost.")
                }
            }

            if job.bootstrapBlockedByOverride {
                Callout(
                    icon: "exclamationmark.triangle.fill", tint: .orange,
                    text:
                        "Disabled in the override database. Enable will clear the override and "
                        + "load the definition from disk.")
            }
            if job.tier == .immutable && job.existsOnDisk {
                Callout(
                    icon: "lock.fill", tint: .secondary,
                    text:
                        "Under /System/Library. System Integrity Protection makes this "
                        + "read-only even for root; the definition cannot be edited.")
            }
            if !job.existsOnDisk {
                Callout(
                    icon: "questionmark.circle", tint: .secondary,
                    text:
                        "launchd holds this definition but no plist was found in the scanned "
                        + "directories — it was submitted programmatically by another process.")
            }
        }
        .padding(14)
    }

    @ViewBuilder
    private func axis(
        title: String, value: String, @ViewBuilder control: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Text(value).font(.callout.weight(.medium))
                control()
            }
        }
    }
}

struct Callout: View {
    let icon: String
    let tint: Color
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.1), in: .rect(cornerRadius: 6))
    }
}

struct OverviewTab: View {
    @Environment(AppModel.self) private var model
    let job: Job

    @State private var rawPrint = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let url = job.plistURL {
                    LabeledContent("Plist") {
                        HStack {
                            Text(url.path(percentEncoded: false))
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                            Button("Reveal") {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                            .buttonStyle(.link)
                        }
                    }
                }
                if case .loaded(let pid, let status) = job.loadState {
                    LabeledContent("PID", value: pid.map(String.init) ?? "not executing")
                    LabeledContent(
                        "Last exit", value: status.map(String.init) ?? "has not run this boot")
                }
                LabeledContent("Privilege", value: tierDescription)

                Text("launchctl print \(job.serviceTarget)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                Text(rawPrint.isEmpty ? "Loading…" : rawPrint)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 6))
            }
            .padding(14)
        }
        .task(id: job.id) { rawPrint = await model.rawPrint(job) }
    }

    private var tierDescription: String {
        switch job.tier {
        case .userWritable: return "Editable — user-owned"
        case .rootWritable: return "Editable with an administrator prompt"
        case .immutable: return "Read-only — protected by SIP"
        }
    }
}

#if canImport(AppKit)
import AppKit
#endif
