import LaunchDeckCore
import SwiftUI

/// READ-ONLY, deliberately.
///
/// `systemctl cat` concatenates a fragment plus every drop-in, so there is no single file to write
/// back and the plist editor's invariant — the bytes shown are the bytes written — cannot hold. On
/// NixOS the fragment lives in `/nix/store` and a "successful" edit is a lie the next
/// `nixos-rebuild` erases. So this is not a copy of `DefinitionTab`; it is a reader.
struct SystemdDefinitionTab: View {
    let unitName: String
    /// Re-keys the load when the selected unit changes.
    let unitID: String
    let load: () async -> Result<SystemdDefinition, String>

    private enum State {
        case loading
        case loaded(SystemdDefinition)
        case failed(String)
    }

    @SwiftUI.State private var state: State = .loading
    @SwiftUI.State private var collapsed: Set<String> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.md) {
                switch state {
                case .loading:
                    Text("Reading systemctl cat \(unitName)…")
                        .font(Theme.bodySm)
                        .foregroundStyle(Theme.body)
                case .failed(let message):
                    // The tool's own words, verbatim. An empty document here would read as "this
                    // unit has no configuration", which is a different and much worse claim.
                    Callout(
                        icon: "exclamationmark.triangle.fill", tint: Theme.warning,
                        text: "LaunchDeck could not read this unit's definition.")
                    Text(message)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .codeBlock()
                case .loaded(let definition):
                    if let notice = definition.maskedNotice {
                        // For a masked unit this sentence is the ENTIRE output of systemctl cat.
                        Callout(icon: "nosign", tint: Theme.warning, text: notice)
                    }
                    ForEach(definition.fragments, id: \.path) { fragment in
                        fragmentSection(fragment)
                    }
                    if definition.fragments.isEmpty && definition.maskedNotice == nil {
                        Text("systemctl cat returned nothing for this unit.")
                            .font(Theme.bodySm)
                            .foregroundStyle(Theme.body)
                    }
                }

                HStack(spacing: Theme.Space.sm) {
                    Button("Edit…") {}
                        .disabled(true)
                        .buttonStyle(OutlineButtonStyle())
                        .help(
                            "systemctl cat shows a unit file plus every drop-in that overrides it, "
                            + "so there is no single file LaunchDeck could write back. Edit the "
                            + "fragment or a drop-in on the host, then run daemon-reload.")
                    Text("Read-only")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.body)
                }
            }
            .padding(Theme.Space.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .themedCanvas()
        .task(id: unitID) {
            state = .loading
            switch await load() {
            case .success(let definition): state = .loaded(definition)
            case .failure(let message): state = .failed(message)
            }
        }
    }

    @ViewBuilder
    private func fragmentSection(_ fragment: SystemdDefinition.Fragment) -> some View {
        let isCollapsed = collapsed.contains(fragment.path)
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            Button {
                if isCollapsed { collapsed.remove(fragment.path) } else {
                    collapsed.insert(fragment.path)
                }
            } label: {
                HStack(spacing: Theme.Space.sm) {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(Theme.caption)
                        .foregroundStyle(Theme.body)
                    // The symlink half of the header is kept because on NixOS it is the only place
                    // the bytes actually live; hiding it would point the user at /etc.
                    Text(fragment.symlinkTarget.map { "\(fragment.path) → \($0)" } ?? fragment.path)
                        .font(Theme.codeSmall)
                        .foregroundStyle(Theme.codeInk)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)

            if !isCollapsed {
                Text(fragment.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .codeBlock()
            }
        }
    }
}
