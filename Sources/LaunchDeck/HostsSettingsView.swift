import LaunchDeckCore
import SwiftUI

/// Add and remove remote hosts.
///
/// One field, because a host *is* an `~/.ssh/config` alias: hostname, user, port and key already
/// live there, and a second copy here would be a silently divergent source of truth for
/// connection parameters. The Test connection button runs the real handshake before the host is
/// saved — a host is never added blind, because an alias that does not resolve looks exactly like
/// one that does until something tries it.
struct HostsSettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var alias = ""
    @State private var probe: HostState?
    @State private var isProbing = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.lg) {
            Text("Remote hosts")
                .font(Theme.displayXs)
                .foregroundStyle(Theme.ink)

            List {
                Section {
                    HStack {
                        Image(systemName: "desktopcomputer")
                        Text("This Mac")
                        Spacer()
                        // Not removable, and not presented as if it might be: no configuration
                        // can produce a LaunchDeck with no hosts.
                        Text("always shown").font(Theme.caption).foregroundStyle(Theme.body)
                    }
                    .listRowBackground(Color.clear)
                } header: {
                    Text("This Mac").eyebrow()
                }
                if !model.hosts.isEmpty {
                    Section {
                        ForEach(model.hosts) { host in
                            HStack {
                                HostBadge(state: model.hostStates[.remote(alias: host.alias)])
                                Text(host.displayName).foregroundStyle(Theme.ink)
                                Spacer()
                                // Destructive, so it keeps its role and the system's own red.
                                Button("Remove", role: .destructive) {
                                    model.removeHost(.remote(alias: host.alias))
                                }
                            }
                            .listRowBackground(Color.clear)
                        }
                    } header: {
                        Text("Added").eyebrow()
                    }
                }
            }
            .themedCanvas()
            .frame(minHeight: 140)

            HairlineRule()

            VStack(alignment: .leading, spacing: Theme.Space.sm) {
                Text("Add a host").font(Theme.bodySmStrong).foregroundStyle(Theme.ink)
                HStack {
                    TextField("ssh alias from ~/.ssh/config", text: $alias)
                        .textFieldStyle(.plain)
                        .font(Theme.bodySm)
                        .foregroundStyle(Theme.ink)
                        .tint(Theme.ink)
                        .themedFieldBackground()
                        .onChange(of: alias) { probe = nil }
                    Button("Test connection") {
                        Task {
                            isProbing = true
                            probe = await model.testConnection(alias: trimmedAlias)
                            isProbing = false
                        }
                    }
                    .disabled(rejection != nil || isProbing)
                    .buttonStyle(OutlineButtonStyle())
                    Button("Add") {
                        let alias = trimmedAlias
                        Task { await model.addHost(alias: alias, displayName: alias) }
                        self.alias = ""
                        probe = nil
                    }
                    .disabled(rejection != nil || isProbing)
                    .buttonStyle(OutlineButtonStyle())
                }
                if let rejection, !trimmedAlias.isEmpty {
                    Label(rejection.description, systemImage: "exclamationmark.triangle")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.warning)
                }
                if isProbing {
                    HStack(spacing: Theme.Space.sm) {
                        ProgressView().controlSize(.small)
                        Text("Checking \(trimmedAlias)…")
                            .font(Theme.caption)
                            .foregroundStyle(Theme.body)
                    }
                }
                if let probe {
                    verdict(probe)
                }
                Text(
                    "Authentication is your ssh agent, keys and ~/.ssh/config. LaunchDeck never "
                    + "asks for a password and never stores one."
                )
                .font(Theme.caption)
                .foregroundStyle(Theme.body)
                .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(OutlineButtonStyle())
            }
        }
        .padding(Theme.Space.lg)
        .frame(width: 520, height: 480)
        .background(Theme.canvas)
    }

    @ViewBuilder
    private func verdict(_ state: HostState) -> some View {
        switch state {
        case .ready(let capabilities):
            VStack(alignment: .leading, spacing: Theme.Space.xxs) {
                Label(
                    "\(capabilities.uname), as \(capabilities.userName)",
                    systemImage: "checkmark.circle.fill"
                )
                // Ink, not emerald — the check mark carries "this worked".
                .foregroundStyle(Theme.success)
                Text(escalationSummary(capabilities.escalation))
                    .foregroundStyle(Theme.body)
            }
            .font(Theme.caption)
        case .probing:
            Text("Checking…").font(Theme.caption).foregroundStyle(Theme.body)
        case .failed(let failure):
            Label(failure.description, systemImage: "xmark.circle.fill")
                .font(Theme.caption)
                .foregroundStyle(Theme.warning)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Stated at add time, not discovered at the first refused button press.
    private func escalationSummary(_ escalation: PrivilegeEscalation) -> String {
        switch escalation {
        case .alreadyRoot: return "Connects as root — no sudo needed."
        case .notNeeded: return "No elevation needed."
        case .sudoNonInteractive(let path): return "Passwordless sudo at \(path)."
        case .unavailable(let reason): return "Read-only. \(reason)"
        }
    }

    private var trimmedAlias: String {
        alias.trimmingCharacters(in: .whitespaces)
    }

    private var rejection: AliasRejection? {
        HostAlias.validate(trimmedAlias)
    }
}
