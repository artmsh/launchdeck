import Foundation

/// One row of loaded-job state, from whichever enumeration the domain supports.
public struct LoadedEntry: Hashable, Sendable {
    public let label: String
    public let pid: pid_t?
    public let lastExitStatus: Int32?

    public init(label: String, pid: pid_t?, lastExitStatus: Int32?) {
        self.label = label
        self.pid = pid
        self.lastExitStatus = lastExitStatus
    }
}

public enum LaunchctlParser {
    /// Parses `launchctl list` — tab-separated `PID<TAB>Status<TAB>Label` under a header row.
    /// Stable across releases; preferred for the `gui` domain.
    public static func parseList(_ output: String) -> [LoadedEntry] {
        var entries: [LoadedEntry] = []
        for line in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 3 else { continue }
            let label = String(fields[2]).trimmingCharacters(in: .whitespaces)
            if label.isEmpty || label == "Label" { continue }
            entries.append(
                LoadedEntry(
                    label: label,
                    pid: pid_t(fields[0].trimmingCharacters(in: .whitespaces)),
                    lastExitStatus: Int32(fields[1].trimmingCharacters(in: .whitespaces))))
        }
        return entries
    }

    /// Parses the `services = { … }` block of `launchctl print <domain>`.
    ///
    /// The only route to `system` load state without root. Rows look like
    /// `      411      - \tcom.apple.runningboardd`, where the middle column may also be a
    /// parenthesised reason such as `(pe)`. Format is not contractual — parse tolerantly and
    /// treat anything unrecognised as a skipped row rather than an error.
    public static func parsePrintServices(_ output: String) -> [LoadedEntry] {
        var entries: [LoadedEntry] = []
        var inBlock = false
        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if !inBlock {
                if line == "services = {" { inBlock = true }
                continue
            }
            if line == "}" { break }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: true)
            guard fields.count >= 2 else { continue }
            let label = String(fields[fields.count - 1]).trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty else { continue }
            let head = fields[0].split(separator: " ", omittingEmptySubsequences: true)
            guard let pidField = head.first else { continue }
            // A pid of 0 in this block means "not currently executing", unlike `list`'s "-".
            let pid = pid_t(pidField).flatMap { $0 == 0 ? nil : $0 }
            let status = head.count > 1 ? Int32(head[1]) : nil
            entries.append(LoadedEntry(label: label, pid: pid, lastExitStatus: status))
        }
        return entries
    }

    /// Parses `launchctl print-disabled <domain>` — `"label" => disabled|enabled` rows.
    /// A label absent from the output is ``OverrideState/unset``, not `.enabled`.
    public static func parseDisabled(_ output: String) -> [String: OverrideState] {
        var result: [String: OverrideState] = [:]
        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let arrow = line.range(of: "=>") else { continue }
            let rawLabel = line[..<arrow.lowerBound].trimmingCharacters(in: .whitespaces)
            let verdict = line[arrow.upperBound...].trimmingCharacters(in: .whitespaces)
            let label = rawLabel.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            guard !label.isEmpty, let state = OverrideState(rawValue: verdict) else { continue }
            result[label] = state
        }
        return result
    }
}
