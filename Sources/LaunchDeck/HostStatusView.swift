import LaunchDeckCore
import SwiftUI

/// Why a host is not usable, in ssh's words and then in ours.
///
/// The advice is a best-effort match on text ssh does not promise to keep stable, so the raw
/// diagnostic is always shown as well: when the routing misses, the user still has the only
/// authoritative thing we have.
struct HostStatusView: View {
    let host: HostID
    let failure: HostFailure
    let onRetry: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.lg) {
                HStack(spacing: Theme.Space.sm) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning)
                    Text(host.description)
                        .font(Theme.displayXs)
                        .foregroundStyle(Theme.ink)
                        .textSelection(.enabled)
                }
                Text(advice)
                    .font(Theme.bodySm)
                    .foregroundStyle(Theme.body)
                    .fixedSize(horizontal: false, vertical: true)

                if let diagnostic {
                    VStack(alignment: .leading, spacing: Theme.Space.xs) {
                        Text("What ssh said").eyebrow()
                        Text(diagnostic)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .codeBlock()
                    }
                }

                Button("Try again", action: onRetry)
                    .buttonStyle(OutlineButtonStyle())
                Spacer()
            }
            .padding(Theme.Space.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .themedCanvas()
    }

    /// Verbatim and unparsed. `.timedOut` has none by construction — ssh was still running when
    /// our own deadline fired — so the block is omitted rather than filled with our own words
    /// dressed up as the tool's.
    private var diagnostic: String? {
        guard case .unreachable(let text) = failure else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var advice: String {
        let alias = host.description
        switch failure {
        case .timedOut(let limit):
            return "\(alias) did not answer within \(limit). Check the host is awake and on the "
                + "network."
        case .quotingUnsafe:
            return "\(alias)'s login shell did not return arguments unchanged. LaunchDeck only "
                + "sends commands to shells that implement POSIX single quoting — fish and csh do "
                + "not. Set a POSIX shell for this host in ~/.ssh/config or on the host itself."
        case .unsupportedPlatform(let uname):
            return "\(alias) reports itself as \(uname). LaunchDeck manages launchd on this Mac "
                + "and systemd on remote Linux hosts; it does not manage remote \(uname) hosts."
        case .noSupportedServiceManager(let uname):
            return "\(alias) answered (\(uname)) but has no systemctl LaunchDeck could find. "
                + "There is nothing here it knows how to read."
        case .unreachable(let text):
            return Self.unreachableAdvice(alias: alias, diagnostic: text)
        }
    }

    /// Each key below maps to an ssh outcome verified against a real host. It is matching on
    /// non-contractual text, so every arm degrades to the generic sentence rather than to a wrong
    /// instruction.
    private static func unreachableAdvice(alias: String, diagnostic: String) -> String {
        if diagnostic.contains("Could not resolve hostname") {
            return "ssh cannot resolve “\(alias)”. Is it defined in ~/.ssh/config?"
        }
        if diagnostic.contains("Host key verification failed") {
            return "The host key for “\(alias)” is not in known_hosts. Run `ssh \(alias)` once in "
                + "Terminal and accept the key. LaunchDeck will not accept it for you."
        }
        if diagnostic.contains("Permission denied") {
            return "ssh could not authenticate to “\(alias)” without a prompt. Add the key to "
                + "your agent (`ssh-add`) or point at it in ~/.ssh/config. LaunchDeck never asks "
                + "for a password."
        }
        if diagnostic.contains("Connection refused") {
            return "“\(alias)” refused the connection. Check the host is up and sshd is running "
                + "on the port ~/.ssh/config names."
        }
        if diagnostic.contains("Operation timed out") || diagnostic.contains("Host is down") {
            return "“\(alias)” did not answer. Check the host is awake and on the network."
        }
        return "LaunchDeck could not open a usable shell on “\(alias)”. ssh's own message is "
            + "below; running `ssh \(alias)` in Terminal reproduces it."
    }
}
