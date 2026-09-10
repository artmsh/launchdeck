import LaunchDeckCore
import SwiftUI

/// One systemd unit, in the same three-tab shape as `JobDetailView`.
///
/// It takes plain data plus closures and never touches `AppModel`: the model knows about hosts,
/// escalation and transports, and none of that belongs in a view whose only job is to show what
/// systemd said. `ServiceDetailView` supplies the wiring.
struct SystemdDetailView: View {
    let unit: SystemdUnit
    let risk: SystemdRisk
    let elevation: PrivilegeEscalation
    /// nil when the host is not ready, or the handshake never found journalctl. The Logs tab then
    /// says so rather than showing an empty transcript.
    let logSource: LogSource?
    let definition: () async -> Result<SystemdDefinition, String>
    let perform: (SystemdOperation) -> Void

    init(
        unit: SystemdUnit,
        risk: SystemdRisk,
        elevation: PrivilegeEscalation,
        logSource: LogSource?,
        definition: @escaping () async -> Result<SystemdDefinition, String>,
        perform: @escaping (SystemdOperation) -> Void
    ) {
        self.unit = unit
        self.risk = risk
        self.elevation = elevation
        self.logSource = logSource
        self.definition = definition
        self.perform = perform
    }

    enum Tab: String, CaseIterable, Identifiable {
        case overview = "Overview"
        case definition = "Definition"
        case logs = "Logs"
        var id: String { rawValue }
    }

    @State private var tab: Tab = .overview
    @State private var pending: SystemdOperation?

    /// The em-dash tooltip, in one place. A field systemd did not report is not a field with a
    /// default value, and the difference has to be legible on hover as well as at a glance.
    private static let absentHelp = "systemd did not report this"

    var body: some View {
        VStack(spacing: 0) {
            header
            HairlineRule()
            Picker("", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(Theme.Space.md)

            switch tab {
            case .overview: overview
            case .definition:
                SystemdDefinitionTab(
                    unitName: unit.name, unitID: unit.id, load: definition)
            case .logs: logs
            }
        }
        .systemdConfirmation(pending: $pending, unit: unit, risk: risk, confirm: perform)
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.Space.md) {
            HStack(spacing: Theme.Space.sm) {
                // The same component the list row draws, so a unit that is honestly unknown there
                // cannot become confidently-something here.
                HealthBadge(health: unit.health)
                Text(unit.name)
                    .font(Theme.displayXs)
                    .foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                if unit.health.showsLiteralChip {
                    Text("UNKNOWN")
                        .tracking(Theme.eyebrowTracking)
                        .pillTag(tint: Theme.statusColor(unit.health))
                }
                Spacer()
            }

            // systemd's own vocabulary, not ours. Shown beside our interpretation so a user who
            // knows systemd can check our reading against the source.
            Text(statusText)
                .codeChip()

            HStack(spacing: Theme.Space.lg) {
                axis(title: "Runtime", value: unit.active.raw.isEmpty ? "—" : unit.active.raw) {
                    Button("Start") { request(.start) }
                        .disabled(unit.detail?.canStart == false)
                        .buttonStyle(OutlineButtonStyle())
                    // Takes capability away, so it keeps its role and the system's own red rather
                    // than being flattened into the same hairline chrome as Start.
                    Button("Stop", role: .destructive) { request(.stop) }
                        .disabled(unit.detail?.canStop == false)
                    Button("Restart", role: .destructive) { request(.restart) }
                }

                axis(title: "Unit file", value: enablementValue) {
                    if unit.enablement.isUserSwitchable {
                        if unit.enablement == .disabled {
                            Button("Enable") { request(.enableNow) }
                                .buttonStyle(OutlineButtonStyle())
                        } else {
                            Button("Disable", role: .destructive) { request(.disableNow) }
                        }
                    }
                }

                Spacer()
            }

            if let reason = unit.enablement.whyNotSwitchable {
                // The control is hidden rather than shown in a false position, so the sentence
                // explaining WHY has to be on screen — a silently missing button is its own lie.
                Callout(icon: "info.circle", tint: Theme.mute, text: reason)
            }
            if case .unavailable(let reason) = elevation, unit.scope == .system {
                Callout(
                    icon: "lock.slash", tint: Theme.warning,
                    text: "Control actions on \(unit.host.description) need privileged systemctl, "
                        + "and this host's login cannot run it non-interactively. \(reason) "
                        + "LaunchDeck never sends a password over SSH.")
            }
            if unit.detail?.needDaemonReload == true {
                Callout(
                    icon: "arrow.triangle.2.circlepath", tint: Theme.warning,
                    text: "The unit file on disk has changed since systemd read it. Until "
                        + "`systemctl daemon-reload` runs on the host, systemd is still running the "
                        + "old definition.")
            }
            if let loadError = unit.detail?.loadError {
                Callout(icon: "exclamationmark.triangle.fill", tint: Theme.warning, text: loadError)
            }
        }
        .padding(Theme.Space.lg)
    }

    private var statusText: String {
        ServiceRef.systemd(unit).summary(subtitle: nil).statusText
    }

    private var enablementValue: String {
        unit.enablement == .absent ? "—" : unit.enablement.raw
    }

    private func request(_ operation: SystemdOperation) {
        if SystemdGuard.requiresConfirmation(operation, risk: risk) {
            pending = operation
        } else {
            perform(operation)
        }
    }

    // MARK: - Overview

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.lg) {
                group("Unit file") {
                    fact("UnitFileState", unit.enablement == .absent ? nil : unit.enablement.raw)
                    fact("UnitFilePreset", unit.vendorPreset == .absent ? nil : unit.vendorPreset.raw)
                    fact("FragmentPath", unit.detail?.fragmentPath)
                    fact(
                        "DropInPaths",
                        (unit.detail?.dropInPaths).flatMap {
                            $0.isEmpty ? nil : $0.joined(separator: "\n")
                        })
                    fact("Type", unit.detail?.type)
                }

                group("Runtime") {
                    fact("LoadState", unit.load == .absent ? nil : unit.load.raw)
                    fact("ActiveState", unit.active == .absent ? nil : unit.active.raw)
                    fact("SubState", unit.sub.raw.isEmpty ? nil : unit.sub.raw)
                    // MainPID=0 is systemd's value for every inactive unit. "PID 0" is not a fact.
                    fact("MainPID", unit.detail?.mainPID.flatMap { $0 == 0 ? nil : String($0) })
                    fact("Result", unit.detail?.result)
                    fact("ExecMainStatus", unit.detail?.execMainStatus.map(String.init))
                    fact("NRestarts", unit.detail?.nRestarts.map(String.init))
                    timestamp("ActiveEnterTimestamp", unit.detail?.activeEnterTimestamp)
                    timestamp("InactiveEnterTimestamp", unit.detail?.inactiveEnterTimestamp)
                }

                group("Triggers") {
                    // Without this group, "enabled, inactive" reads as a defect. With it, the user
                    // sees "triggered by apt-daily.timer" and stops worrying.
                    fact(
                        "TriggeredBy",
                        (unit.detail?.triggeredBy).flatMap {
                            $0.isEmpty ? nil : $0.joined(separator: "\n")
                        })
                    fact("Following", unit.detail?.following)
                }

                Text("systemctl \(unit.scope.flag) show \(unit.name)")
                    .codeChip()
            }
            .padding(Theme.Space.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .themedCanvas()
    }

    @ViewBuilder
    private func group(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            Text(title).eyebrow()
            content()
        }
    }

    @ViewBuilder
    private func fact(_ title: String, _ value: String?) -> some View {
        LabeledContent(title) {
            if let value, !value.isEmpty {
                Text(value)
                    .font(Theme.code)
                    .foregroundStyle(Theme.codeInk)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("—")
                    .font(Theme.bodySm)
                    .foregroundStyle(Theme.body)
                    .help(Self.absentHelp)
                    .accessibilityLabel("\(title): \(Self.absentHelp)")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .foregroundStyle(Theme.body)
    }

    @ViewBuilder
    private func timestamp(_ title: String, _ value: String?) -> some View {
        LabeledContent(title) {
            if let value, !value.isEmpty {
                HStack(spacing: Theme.Space.sm) {
                    Text(value)
                        .font(Theme.code)
                        .foregroundStyle(Theme.codeInk)
                        .textSelection(.enabled)
                    // The host name is beside the timestamp because the string is in the REMOTE
                    // host's locale and timezone. Reading it as local time would be wrong by hours.
                    Text("on \(unit.host.description)")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.body)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("—")
                    .font(Theme.bodySm)
                    .foregroundStyle(Theme.body)
                    .help(Self.absentHelp)
                    .accessibilityLabel("\(title): \(Self.absentHelp)")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .foregroundStyle(Theme.body)
    }

    @ViewBuilder
    private func axis(
        title: String, value: String, @ViewBuilder control: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.xs) {
            Text(title).eyebrow()
            HStack(spacing: Theme.Space.sm) {
                Text(value).font(Theme.bodySmStrong).foregroundStyle(Theme.ink)
                control()
            }
        }
    }

    // MARK: - Logs

    @ViewBuilder
    private var logs: some View {
        if let logSource {
            // ONE source, unlike launchd's two: `journalctl -u` already interleaves PID 1's own
            // commentary with the unit's stdout, so there is nothing to pick between.
            LogTailView(source: logSource)
                .id(logSource.id)
        } else {
            ContentUnavailableView(
                "No journal", systemImage: "text.alignleft",
                description: Text(
                    "LaunchDeck has no journalctl on \(unit.host.description) to read from. "
                    + "That is not a statement about this unit's logs."))
        }
    }
}
