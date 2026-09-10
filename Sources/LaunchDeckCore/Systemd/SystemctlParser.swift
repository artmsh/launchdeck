import Foundation

/// One row of `systemctl list-units --type=service --all`.
///
/// The state words stay RAW here. Turning them into enums is the merge's job, because only the
/// merge knows whether a second command already answered the same question better.
public struct SystemdListUnitsRow: Hashable, Sendable {
    public let unit: String
    public let load: String
    public let active: String
    public let sub: String
    /// nil when systemd echoed the unit id back as the description. That is its own no-unit-file
    /// fallback (`auditd.service not-found inactive dead auditd.service`), not a description, and
    /// repeating the name in the subtitle column would look like a fact we read somewhere.
    public let description: String?

    public init(unit: String, load: String, active: String, sub: String, description: String?) {
        self.unit = unit
        self.load = load
        self.active = active
        self.sub = sub
        self.description = description
    }
}

/// One row of `systemctl list-unit-files --type=service`.
public struct SystemdUnitFileRow: Hashable, Sendable {
    public let unit: String
    public let state: String
    /// nil on systemd < v245, which emits only two columns. A missing column is not `-`.
    public let preset: String?

    public init(unit: String, state: String, preset: String?) {
        self.unit = unit
        self.state = state
        self.preset = preset
    }
}

/// The output of `systemctl cat`: the fragment plus every drop-in, in systemd's own order.
public struct SystemdDefinition: Hashable, Sendable {
    public struct Fragment: Hashable, Sendable {
        public let path: String
        /// The `-> target` half of the header, which NixOS uses for every unit in `/etc`. Carried
        /// so the Definition tab can show where the bytes actually live.
        public let symlinkTarget: String?
        public let text: String

        public init(path: String, symlinkTarget: String?, text: String) {
            self.path = path
            self.symlinkTarget = symlinkTarget
            self.text = text
        }
    }

    public let fragments: [Fragment]
    /// systemctl's own sentence when there is nothing to show — for a masked unit the ENTIRE
    /// output is `# Unit console-getty.service is masked.` The Definition tab renders this rather
    /// than a blank document, because blankness would read as "no configuration".
    public let maskedNotice: String?

    public init(fragments: [Fragment], maskedNotice: String?) {
        self.fragments = fragments
        self.maskedNotice = maskedNotice
    }
}

/// Pure. No I/O, no live host.
public enum SystemctlParser {

    // MARK: - list-units

    /// Parses the columnar `--no-legend --plain` form, and survives the form without `--plain`.
    ///
    /// Columns are parsed by whitespace splitting, never by offset: the padding is content
    /// dependent (dropping `--all` re-flowed the same rows to single spaces), so an offset-based
    /// parse would work on one capture and silently shred the next.
    public static func parseListUnits(_ output: String) -> [SystemdListUnitsRow] {
        var rows: [SystemdListUnitsRow] = []
        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            // The legend footer ("N loaded units listed.") is prose, not a row.
            guard !line.hasPrefix("Legend:"), !line.hasPrefix("To show all") else { continue }

            var fields = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            if let first = fields.first, isStatusMarker(first) { fields.removeFirst() }
            // Fewer than four columns is a line we cannot attribute. Filling the gap with a blank
            // would put an invented state on screen; skipping is the only honest option.
            guard fields.count >= 4 else { continue }

            let unit = fields[0]
            let description = fields.count > 4
                ? fields[4...].joined(separator: " ") : ""
            // systemctl truncates to the terminal width with `…` whenever it thinks it has a tty.
            // A truncated unit name addresses the wrong service and a truncated description is a
            // half-sentence, so the row is dropped rather than guessed at.
            guard !unit.contains("…"), !endsTruncated(description) else { continue }

            rows.append(
                SystemdListUnitsRow(
                    unit: unit,
                    load: fields[1],
                    active: fields[2],
                    sub: fields[3],
                    description: (description.isEmpty || description == unit) ? nil : description))
        }
        return rows
    }

    /// systemd prefixes a row with `●`, `×`, `→`, `↻` or, under `LC_ALL=C`, the ASCII `*`. The set
    /// is not fixed across versions, so the rule is structural: a leading whitespace-delimited
    /// token of exactly one non-alphanumeric character. No unit name can look like that.
    private static func isStatusMarker(_ token: String) -> Bool {
        guard token.count == 1, let character = token.first else { return false }
        return !character.isLetter && !character.isNumber
    }

    private static func endsTruncated(_ text: String) -> Bool {
        text.hasSuffix("…") || text.hasSuffix("...")
    }

    // MARK: - list-unit-files

    public static func parseListUnitFiles(_ output: String) -> [SystemdUnitFileRow] {
        var rows: [SystemdUnitFileRow] = []
        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            guard !line.hasPrefix("Legend:"), !line.hasPrefix("To show all") else { continue }

            var fields = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            if let first = fields.first, isStatusMarker(first) { fields.removeFirst() }
            guard fields.count >= 2 else { continue }
            let unit = fields[0]
            guard !unit.contains("…") else { continue }

            rows.append(
                SystemdUnitFileRow(
                    unit: unit,
                    state: fields[1],
                    // Pre-v245 emits two columns. Absent is not `-`, and `-` is not "disabled";
                    // both reach `.absent` later, but only one of them was actually printed.
                    preset: fields.count >= 3 ? fields[2] : nil))
        }
        return rows
    }

    // MARK: - show

    /// `key=value` records separated by blank lines, keyed by the record's own `Id`.
    ///
    /// Two verified properties drive the shape: records come back in systemd's property order, not
    /// the requested one, so nothing may be read by position; and a value can contain `=`
    /// (`LoadError=org.freedesktop.systemd1.NoSuchUnit "Unit no-such.service not found."`), so the
    /// split is on the FIRST `=` only.
    public static func parseShow(_ output: String) -> [String: [String: String]] {
        var records: [String: [String: String]] = [:]
        var current: [String: String] = [:]

        func flush() {
            // A record with no `Id=` cannot be attributed. Handing its properties to a neighbour
            // would put one unit's runtime state under another unit's name.
            if let id = current["Id"], !id.isEmpty { records[id] = current }
            current = [:]
        }

        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                flush()
                continue
            }
            guard let separator = line.firstIndex(of: "=") else { continue }
            let key = String(line[line.startIndex..<separator])
            let value = String(line[line.index(after: separator)...])
            guard !key.isEmpty else { continue }
            current[key] = value
        }
        flush()
        return records
    }

    // MARK: - cat

    public static func parseCat(_ output: String) -> SystemdDefinition {
        var fragments: [SystemdDefinition.Fragment] = []
        var notice: String?
        var path: String?
        var symlinkTarget: String?
        var body: [String] = []
        // systemctl separates fragments with a blank line, so a `#` line that names a path is a
        // new header only at the top of the output or straight after one. Without that anchor an
        // ordinary INI comment naming an absolute path would split the file in two.
        var atRecordBoundary = true

        func flush() {
            guard let openPath = path else { return }
            while body.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { body.removeLast() }
            fragments.append(
                SystemdDefinition.Fragment(
                    path: openPath, symlinkTarget: symlinkTarget,
                    text: body.joined(separator: "\n")))
            path = nil
            symlinkTarget = nil
            body = []
        }

        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if atRecordBoundary, trimmed.hasPrefix("#") {
                let comment = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                if comment.hasPrefix("/") {
                    flush()
                    let (headerPath, target) = splitSymlinkHeader(comment)
                    path = headerPath
                    symlinkTarget = target
                    atRecordBoundary = false
                    continue
                }
                if path == nil, notice == nil, !comment.isEmpty {
                    // Not a path, and no fragment is open: systemctl is talking to us rather than
                    // quoting a file. The masked case is the verified instance.
                    notice = comment
                    continue
                }
            }

            if path != nil { body.append(line) }
            atRecordBoundary = trimmed.isEmpty
        }
        flush()

        return SystemdDefinition(fragments: fragments, maskedNotice: notice)
    }

    private static func splitSymlinkHeader(_ comment: String) -> (String, String?) {
        guard let arrow = comment.range(of: " -> ") else { return (comment, nil) }
        let path = String(comment[comment.startIndex..<arrow.lowerBound])
        let target = String(comment[arrow.upperBound...])
        return (path, target.isEmpty ? nil : target)
    }
}
