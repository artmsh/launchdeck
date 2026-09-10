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
            HairlineRule()
            // Left native. Rebuilding a segmented control as a custom pill row costs keyboard
            // navigation and VoiceOver behaviour for a cosmetic gain.
            Picker("", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(Theme.Space.md)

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
        VStack(alignment: .leading, spacing: Theme.Space.md) {
            HStack(spacing: Theme.Space.sm) {
                HealthBadge(health: job.health.serviceHealth)
                Text(job.label)
                    .font(Theme.displayXs)
                    .foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                Spacer()
            }
            Text(job.serviceTarget)
                .codeChip()

            // State remains visible as two axes, but Enable/Disable moves both axes so the
            // service's real runtime state matches the user's intent.
            HStack(spacing: Theme.Space.lg) {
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
                        .buttonStyle(OutlineButtonStyle())
                    } else {
                        Button("Load") {
                            Task { await model.perform(.bootstrap, on: job) }
                        }
                        .disabled(!job.existsOnDisk)
                        .buttonStyle(OutlineButtonStyle())
                    }
                }

                axis(
                    title: "Override database",
                    value: job.overrideState.rawValue.capitalized
                ) {
                    if job.overrideState == .disabled {
                        Button("Enable") { Task { await model.setEnabled(true, on: job) } }
                            .buttonStyle(OutlineButtonStyle())
                    } else {
                        Button("Disable") {
                            if job.isAppleOwned {
                                pendingDisable = job
                            } else {
                                Task { await model.setEnabled(false, on: job) }
                            }
                        }
                        .buttonStyle(OutlineButtonStyle())
                    }
                }

                // The third switch, and the only one launchctl cannot see. `.noRecord` is "Not
                // listed", never "Enabled": almost every Apple daemon is in that state, and
                // badging it would drown the records where the two sources really disagree.
                axis(
                    title: "Login Items & Extensions",
                    value: btmVerdict.axisValue,
                    valueTint: btmVerdict.isDisagreement ? Theme.warning : Theme.ink
                ) {
                    switch btmVerdict {
                    case .sourceUnavailable:
                        Button("Retry") { Task { await model.refreshBackgroundItems() } }
                            .buttonStyle(OutlineButtonStyle())
                    case .noRecord:
                        EmptyView()
                    case .agrees, .disagrees, .dispositionUnknown:
                        Button("Open in Settings") { model.openLoginItemsSettings() }
                            .buttonStyle(OutlineButtonStyle())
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
                .buttonStyle(OutlineButtonStyle())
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
                    icon: "exclamationmark.triangle.fill", tint: Theme.warning,
                    text:
                        "Disabled in the override database. Enable will clear the override and "
                        + "load the definition from disk.")
            }
            if job.tier == .immutable && job.existsOnDisk {
                Callout(
                    icon: "lock.fill", tint: Theme.mute,
                    text:
                        "Under /System/Library. System Integrity Protection makes this "
                        + "read-only even for root; the definition cannot be edited.")
            }
            if !job.existsOnDisk {
                Callout(
                    icon: "questionmark.circle", tint: Theme.mute,
                    text:
                        "launchd holds this definition but no plist was found in the scanned "
                        + "directories — it was submitted programmatically by another process.")
            }
            if case .disagrees(let match, let disagreement) = btmVerdict {
                Callout(icon: "power", tint: Theme.warning, text: Self.disagreementText(
                    match: match, disagreement: disagreement, loadState: job.loadState))
            }
        }
        .padding(Theme.Space.lg)
    }

    private var btmVerdict: BTMVerdict { model.btmVerdict(for: job) }

    /// Named as System Settings names it, and as the BTM record names itself: the user has to
    /// find this row in a pane that does not list launchd labels.
    private static func disagreementText(
        match: BackgroundItemIndex.Match, disagreement: BTMDisagreement, loadState: LoadState
    ) -> String {
        let name = match.item.name ?? match.item.identifier
        switch disagreement {
        case .disabledInBTMButLoaded:
            return "launchd has this job bootstrapped, but it is switched off in System Settings › "
                + "General › Login Items & Extensions (as “\(name)”). It will not be started at "
                + "login, and launchctl does not report this."
        case .disabledInBTMAndNotLoaded:
            if case .unknown = loadState {
                return "Switched off in System Settings › General › Login Items & Extensions (as "
                    + "“\(name)”). LaunchDeck could not read launchd's view of this domain to "
                    + "compare."
            }
            return "Switched off in System Settings › General › Login Items & Extensions (as "
                + "“\(name)”). That is why it is not loaded — the launchd override database is a "
                + "separate switch and says nothing here."
        }
    }

    /// `valueTint` is defaulted, so the three axes that predate the BTM join are untouched.
    @ViewBuilder
    private func axis(
        title: String, value: String, valueTint: Color = Theme.ink,
        @ViewBuilder control: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(title).eyebrow()
            HStack(spacing: Theme.Space.sm) {
                Text(value).font(Theme.bodySmStrong).foregroundStyle(valueTint)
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
        HStack(alignment: .top, spacing: Theme.Space.sm) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text)
                .font(Theme.bodySm)
                .foregroundStyle(Theme.body)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Theme.Space.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.canvasSoft, in: .rect(cornerRadius: Theme.Radius.md))
        // A hairline in the tint, not a tinted wash: a 10% tint over the canvas is invisible,
        // and the design language rules with borders rather than fills.
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.md)
                .strokeBorder(tint.opacity(0.4), lineWidth: Theme.hairlineWidth)
        }
    }
}

struct OverviewTab: View {
    @Environment(AppModel.self) private var model
    let job: Job

    @State private var rawPrint = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.md) {
                if let url = job.plistURL {
                    LabeledContent("Plist") {
                        HStack {
                            Text(url.path(percentEncoded: false))
                                .codeChip()
                            // `.link` would be system blue. The only accent on screen is the
                            // status dot.
                            Button("Reveal") {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                            .buttonStyle(QuietButtonStyle())
                        }
                    }
                }
                if case .loaded(let pid, let status) = job.loadState {
                    LabeledContent("PID", value: pid.map(String.init) ?? "not executing")
                    LabeledContent(
                        "Last exit", value: status.map(String.init) ?? "has not run this boot")
                }
                LabeledContent("Privilege", value: tierDescription)
                    .foregroundStyle(Theme.ink)

                Text("launchctl print \(job.serviceTarget)")
                    .codeChip()
                Text(rawPrint.isEmpty ? "Loading…" : rawPrint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .codeBlock()
            }
            .padding(Theme.Space.lg)
        }
        .themedCanvas()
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
