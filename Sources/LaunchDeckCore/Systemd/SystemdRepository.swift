import Foundation

/// `definition(for:)` returns `Result<SystemdDefinition, String>` because the failure IS a string:
/// it is systemctl's or ssh's own words, shown to the user verbatim and never pattern-matched.
/// Wrapping them in a typed error would invite a `switch` that reads a diagnostic as a category,
/// which is exactly the guessing this app refuses to do.
extension String: @retroactive Error {}

/// Reads one systemd manager through a `CommandRunning` transport.
///
/// Three commands make one enumeration, because no single one of them is complete:
/// `list-units` knows runtime state but only for units systemd has loaded; `list-unit-files` knows
/// every installed unit but no runtime state at all; `show` knows everything but has to be asked
/// for names. On a stock Ubuntu box ~94 of ~300 units exist only in the file list, so dropping the
/// third command would leave a third of the list with no state to report.
public struct SystemdRepository: Sendable {
    private let runner: any CommandRunning
    private let host: HostID
    private let systemctlPath: String

    public init(runner: any CommandRunning, host: HostID, systemctlPath: String) {
        self.runner = runner
        self.host = host
        self.systemctlPath = systemctlPath
    }

    /// The properties every `show` asks for. `CanReload` is absent because `reload` is not one of
    /// the shipped operations; asking for a fact the UI cannot act on would be decoration.
    public static let showProperties = [
        "Id", "Description", "LoadState", "ActiveState", "SubState", "UnitFileState",
        "UnitFilePreset", "FragmentPath", "DropInPaths", "Type", "MainPID", "ExecMainStatus",
        "Result", "NRestarts", "TriggeredBy", "Following", "CanStart", "CanStop", "LoadError",
        "ActiveEnterTimestamp", "InactiveEnterTimestamp", "NeedDaemonReload",
    ]

    /// 250 units × 19 properties measured at 80 KB, so 100 units is ~32 KB of output and a ~3 KB
    /// argv — comfortably inside both a pipe and `ARG_MAX` on every host we can reach.
    static let showChunkSize = 100

    static let enumerationDeadline: Duration = .seconds(30)
    static let singleUnitDeadline: Duration = .seconds(15)

    // MARK: - Enumeration

    /// nil means UNENUMERATED, and is a different fact from an empty array.
    ///
    /// nil when: the transport failed; or `list-units` exited non-zero; or `list-units` parsed to
    /// zero rows. Zero rows is treated as failure for the same reason README gives for launchd —
    /// every Linux host runs services, so zero means the output format moved under us (the floor
    /// in the captures is 101 rows on NixOS, 201 on Ubuntu).
    public func loadUnits(scope: SystemdScope) async -> [SystemdUnit]? {
        let unitsOutcome = await runner.run(
            executable: systemctlPath,
            arguments: [
                scope.flag, "list-units", "--type=service", "--all", "--no-pager", "--no-legend",
                "--plain",
            ],
            deadline: Self.enumerationDeadline)
        guard let unitsResult = unitsOutcome.result, unitsResult.succeeded else { return nil }
        let listUnits = SystemctlParser.parseListUnits(unitsResult.stdout)
        guard !listUnits.isEmpty else { return nil }

        // A failure here is survivable: the file list adds names, it does not validate the ones we
        // already have. nil simply means those extra names are not known to exist.
        let filesOutcome = await runner.run(
            executable: systemctlPath,
            arguments: [
                scope.flag, "list-unit-files", "--type=service", "--no-pager", "--no-legend",
                "--plain",
            ],
            deadline: Self.enumerationDeadline)
        let unitFiles = filesOutcome.result.flatMap { result in
            result.succeeded ? SystemctlParser.parseListUnitFiles(result.stdout) : nil
        }

        var names = listUnits.map(\.unit)
        var seen = Set(names)
        for row in unitFiles ?? [] where seen.insert(row.unit).inserted { names.append(row.unit) }

        let show = await self.show(names: names, scope: scope)
        return Self.merge(
            listUnits: listUnits, unitFiles: unitFiles, show: show, host: host, scope: scope)
    }

    /// Re-reads ONE unit after a control operation. A full enumeration is three commands and
    /// ~100 KB; paying that per button press would make every click feel broken.
    public func reloadOne(_ unit: SystemdUnit) async -> SystemdUnit? {
        let show = await self.show(names: [unit.name], scope: unit.scope)
        guard show[unit.name] != nil else { return nil }
        // The previous row's columnar facts are passed back in so a property `show` does not
        // report is kept rather than silently downgraded to unknown by the refresh itself.
        return Self.merge(
            listUnits: [Self.listRow(from: unit)],
            unitFiles: [Self.unitFileRow(from: unit)],
            show: show, host: unit.host, scope: unit.scope)?.first
    }

    private func show(names: [String], scope: SystemdScope) async -> [String: [String: String]] {
        guard !names.isEmpty else { return [:] }
        var records: [String: [String: String]] = [:]
        let property = "--property=" + Self.showProperties.joined(separator: ",")
        for chunk in stride(from: 0, to: names.count, by: Self.showChunkSize) {
            let slice = Array(names[chunk..<min(chunk + Self.showChunkSize, names.count)])
            let outcome = await runner.run(
                executable: systemctlPath,
                arguments: [scope.flag, "show"] + slice + ["--no-pager", property],
                deadline: Self.enumerationDeadline)
            // A failed chunk contributes nothing rather than failing the enumeration: those units
            // fall back to their columnar state, and the ones with no columnar state stay unknown.
            guard let result = outcome.result, result.succeeded else { continue }
            records.merge(SystemctlParser.parseShow(result.stdout)) { _, new in new }
        }
        return records
    }

    // MARK: - Definition

    public func definition(for unit: SystemdUnit) async -> Result<SystemdDefinition, String> {
        let outcome = await runner.run(
            executable: systemctlPath,
            arguments: [unit.scope.flag, "cat", unit.name, "--no-pager"],
            deadline: Self.singleUnitDeadline)
        guard let result = outcome.result else { return .failure(outcome.message) }
        let definition = SystemctlParser.parseCat(result.stdout)
        // `systemctl cat` on a masked unit prints its notice and can still exit non-zero. Content
        // we understood is a better answer than an exit code, so the exit code only decides when
        // there is nothing to show.
        if definition.fragments.isEmpty && definition.maskedNotice == nil {
            return .failure(result.message)
        }
        return .success(definition)
    }

    // MARK: - Probes

    /// Which unit, by name, provides this host's SSH access — verified, not guessed. Debian and
    /// Ubuntu ship `ssh.service` (with `sshd.service` as an alias); RHEL and NixOS ship
    /// `sshd.service`. Only the names that come back loaded populate the lockout guard.
    public func probeTransportUnitNames() async -> Set<String> {
        let candidates = ["ssh.service", "sshd.service"]
        let outcome = await runner.run(
            executable: systemctlPath,
            arguments: [SystemdScope.system.flag, "show"] + candidates
                + ["--no-pager", "--property=Id,LoadState"],
            deadline: Self.singleUnitDeadline)
        // An empty set is returned for BOTH "the probe failed" and "neither name exists". That is
        // safe only because `SystemdUnit.risk` ORs this set with `networkHeuristicNames`: when the
        // probe says nothing, the labelled heuristic still raises the lockout guard on ssh/sshd.
        // Losing the probe therefore weakens the evidence, never removes the warning.
        guard let result = outcome.result, result.succeeded else { return [] }
        let records = SystemctlParser.parseShow(result.stdout)
        return Set(records.compactMap { id, record in record["LoadState"] == "loaded" ? id : nil })
    }

    // MARK: - Merge

    /// Pure union of the three commands, split out exactly like `JobRepository.merge` so the rules
    /// are testable with no live host.
    ///
    /// nil when `listUnits` is nil or empty — the UNKNOWN RULE, enforced at the layer that knows
    /// whether an enumeration happened at all.
    public static func merge(
        listUnits: [SystemdListUnitsRow]?,
        unitFiles: [SystemdUnitFileRow]?,
        show: [String: [String: String]],
        host: HostID,
        scope: SystemdScope
    ) -> [SystemdUnit]? {
        guard let listUnits, !listUnits.isEmpty else { return nil }

        let listByName = Dictionary(listUnits.map { ($0.unit, $0) }) { first, _ in first }
        let filesByName = Dictionary((unitFiles ?? []).map { ($0.unit, $0) }) { first, _ in first }

        var names = listUnits.map(\.unit)
        var seen = Set(names)
        for row in unitFiles ?? [] where seen.insert(row.unit).inserted { names.append(row.unit) }

        let units = names.map { name -> SystemdUnit in
            let listRow = listByName[name]
            let fileRow = filesByName[name]
            let record = show[name]

            return SystemdUnit(
                host: host,
                scope: scope,
                name: name,
                description: description(name: name, listRow: listRow, record: record),
                load: SystemdLoadState.parse(
                    winner(record?["LoadState"], listRow?.load) ?? ""),
                active: SystemdActiveState.parse(
                    winner(record?["ActiveState"], listRow?.active) ?? ""),
                sub: SystemdSubState(raw: winner(record?["SubState"], listRow?.sub) ?? ""),
                enablement: SystemdEnablement.parse(
                    winner(record?["UnitFileState"], fileRow?.state) ?? ""),
                vendorPreset: SystemdPreset.parse(
                    winner(record?["UnitFilePreset"], fileRow?.preset) ?? ""),
                detail: record.map { detail(from: $0) })
        }

        return units.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// `show` wins wherever it actually said something. An EMPTY property is systemd declining to
    /// answer, and declining to answer must not erase a fact another systemd command reported —
    /// that would turn "we know" into "we do not know" on the strength of silence.
    private static func winner(_ fromShow: String?, _ columnar: String?) -> String? {
        if let fromShow, !fromShow.isEmpty { return fromShow }
        if let columnar, !columnar.isEmpty { return columnar }
        return fromShow ?? columnar
    }

    private static func description(
        name: String, listRow: SystemdListUnitsRow?, record: [String: String]?
    ) -> String? {
        if let shown = record?["Description"], !shown.isEmpty, shown != name { return shown }
        return listRow?.description
    }

    private static func detail(from record: [String: String]) -> SystemdDetail {
        SystemdDetail(
            fragmentPath: nonEmpty(record["FragmentPath"]),
            dropInPaths: whitespaceList(record["DropInPaths"]),
            type: nonEmpty(record["Type"]),
            // MainPID=0 is systemd's value for every inactive unit. It is carried verbatim and
            // suppressed at the point of display, so nobody downstream has to know that 0 is a
            // sentinel rather than a process.
            mainPID: nonEmpty(record["MainPID"]).flatMap { pid_t($0) },
            execMainStatus: nonEmpty(record["ExecMainStatus"]).flatMap { Int32($0) },
            result: nonEmpty(record["Result"]),
            nRestarts: nonEmpty(record["NRestarts"]).flatMap { Int($0) },
            triggeredBy: whitespaceList(record["TriggeredBy"]),
            following: nonEmpty(record["Following"]),
            canStart: yesNo(record["CanStart"]),
            canStop: yesNo(record["CanStop"]),
            loadError: nonEmpty(record["LoadError"]),
            // Kept as the raw remote string: `Sat 2026-08-29 08:01:39 EEST` is in the host's locale
            // and timezone, and parsing it here would reinterpret it in this Mac's.
            activeEnterTimestamp: nonEmpty(record["ActiveEnterTimestamp"]),
            inactiveEnterTimestamp: nonEmpty(record["InactiveEnterTimestamp"]),
            needDaemonReload: yesNo(record["NeedDaemonReload"]))
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func whitespaceList(_ value: String?) -> [String] {
        guard let value else { return [] }
        return value.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
    }

    private static func yesNo(_ value: String?) -> Bool? {
        switch value {
        case "yes": return true
        case "no": return false
        default: return nil
        }
    }

    private static func listRow(from unit: SystemdUnit) -> SystemdListUnitsRow {
        SystemdListUnitsRow(
            unit: unit.name, load: unit.load.raw, active: unit.active.raw, sub: unit.sub.raw,
            description: unit.description)
    }

    private static func unitFileRow(from unit: SystemdUnit) -> SystemdUnitFileRow {
        SystemdUnitFileRow(
            unit: unit.name, state: unit.enablement.raw, preset: unit.vendorPreset.raw)
    }
}
