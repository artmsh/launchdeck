import AppKit
import LaunchDeckCore
import SwiftUI

/// One BTM record, in full. Every modelled field, then every field we did not model — a future
/// macOS key reaches the screen instead of being silently dropped by an allowlist.
struct BackgroundItemDetailView: View {
    let item: BackgroundItem
    let matchedJobLabel: String?
    let onShowJob: (() -> Void)?

    /// Sanctioned by the pane itself: `LoginItems.appex` declares
    /// `allowsXAppleSystemPreferencesURLScheme`. It is the only mutation LaunchDeck offers,
    /// because `sfltool` has no per-item enable/disable verb at all.
    private static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.md) {
                header
                HairlineRule()
                fields
                if item.kind == .developer {
                    Callout(
                        icon: "person.crop.circle", tint: Theme.mute,
                        text:
                            "A grouping record: it names the developer its items belong to. Its "
                            + "disposition is not a switch the user set, so LaunchDeck does not "
                            + "render it as an enablement.")
                }
                if (item.kind == .agent || item.kind == .daemon) && item.hasBundleRelativeURL {
                    Callout(
                        icon: "shippingbox", tint: Theme.mute,
                        text:
                            "Registered by its app with SMAppService. Its plist lives inside the "
                            + "app bundle, not in a launchd search directory, so LaunchDeck "
                            + "cannot show or edit the definition.")
                }
                if !item.embeddedIdentifiers.isEmpty {
                    section("Embedded item identifiers") {
                        ForEach(item.embeddedIdentifiers, id: \.self) { identifier in
                            Text(identifier)
                                .font(Theme.code)
                                .foregroundStyle(Theme.codeInk)
                                .textSelection(.enabled)
                        }
                    }
                }
                if !item.otherFields.isEmpty {
                    section("Other fields reported by sfltool") {
                        ForEach(item.otherFields.sorted(by: { $0.key < $1.key }), id: \.key) {
                            key, value in
                            LabeledContent(key) {
                                Text(value).textSelection(.enabled)
                            }
                            .font(Theme.bodySm)
                            .foregroundStyle(Theme.body)
                        }
                    }
                }
                section("As reported by sfltool") {
                    Text(
                        "Type: \(item.typeRaw)\nFlags: \(item.flagsRaw)\n"
                        + "Disposition: \(item.dispositionRaw)")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .codeBlock()
                }
            }
            .padding(Theme.Space.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .themedCanvas()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Theme.Space.md) {
            Text(item.name ?? item.strippedLabel ?? item.identifier)
                .font(Theme.displayXs)
                .foregroundStyle(Theme.ink)
                .textSelection(.enabled)
            Text(item.identifier)
                .codeChip()

            HStack(spacing: Theme.Space.lg) {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    Text("Login Items & Extensions").eyebrow()
                    Text(dispositionValue)
                        .font(Theme.bodySmStrong)
                        .foregroundStyle(dispositionTint)
                }
                Spacer()
                Button("Open Login Items & Extensions") {
                    NSWorkspace.shared.open(Self.settingsURL)
                }
                .buttonStyle(OutlineButtonStyle())
                if let url = item.absolutePlistURL {
                    Button("Reveal plist") {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .buttonStyle(OutlineButtonStyle())
                }
                if let onShowJob {
                    Button("Show launchd job", action: onShowJob)
                        .buttonStyle(OutlineButtonStyle())
                }
            }
            if let matchedJobLabel {
                Text("Matches the launchd job \(matchedJobLabel).")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.body)
            }
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            LabeledContent("UUID") {
                Text(item.uuid)
                    .font(Theme.code)
                    .foregroundStyle(Theme.codeInk)
                    .textSelection(.enabled)
            }
            LabeledContent("Kind", value: item.kind.displayName)
            if let name = item.name {
                LabeledContent("Name", value: name)
            }
            if let developer = item.developerName {
                LabeledContent("Developer name", value: developer)
            }
            if let team = item.teamIdentifier {
                LabeledContent("Team identifier", value: team)
            }
            if let bundle = item.bundleIdentifier {
                LabeledContent("Bundle identifier", value: bundle)
            }
            if let label = item.strippedLabel {
                LabeledContent("launchd label claimed", value: label)
            }
            if let urlRaw = item.urlRaw {
                LabeledContent("URL") {
                    Text(urlRaw)
                        .font(Theme.code)
                        .foregroundStyle(Theme.codeInk)
                        .textSelection(.enabled)
                }
            }
            if let executable = item.executablePath {
                LabeledContent("Executable path") {
                    Text(executable)
                        .font(Theme.code)
                        .foregroundStyle(Theme.codeInk)
                        .textSelection(.enabled)
                }
            }
            if let generation = item.generation {
                LabeledContent("Generation", value: "\(generation)")
            }
            if let parent = item.parentIdentifier {
                LabeledContent("Parent identifier", value: parent)
            }
            if let uid = item.sectionUID {
                LabeledContent("Recorded for UID", value: "\(uid)")
            }
        }
        .font(Theme.bodySm)
        .foregroundStyle(Theme.body)
    }

    @ViewBuilder
    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.sm) {
            Text(title).eyebrow()
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A grouping record's disposition is data, not a setting, so it is shown as `—` here and
    /// verbatim in the raw block below.
    private var dispositionValue: String {
        if item.kind == .developer { return "—" }
        switch item.disposition {
        case .enabled: return "Enabled"
        case .disabled: return "Disabled"
        case .unrecognized: return "Unknown"
        }
    }

    private var dispositionTint: Color {
        if item.kind == .developer { return Theme.body }
        switch item.disposition {
        case .enabled: return Theme.ink
        case .disabled: return Theme.warning
        case .unrecognized: return Theme.statusColor(.unknown)
        }
    }
}
