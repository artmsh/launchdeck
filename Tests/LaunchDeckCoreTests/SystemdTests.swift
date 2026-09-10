import Foundation
import Testing

@testable import LaunchDeckCore

// Every fixture loaded by name below is a VERBATIM capture from a live host (`nixos` over ssh, or
// the Ubuntu box the design captured from); none has been edited. Inline inputs in this file are
// SYNTHESISED — they exist for shapes no capture in hand contains: systemctl's status markers under
// a pty, its truncation ellipsis, the pre-v245 two-column `list-unit-files` form, a `show` record
// with no `Id=`, a drop-in pair in `systemctl cat`, and a future state word.

private func fixture(_ name: String) throws -> String {
    let url = try #require(
        Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil),
        "missing fixture \(name)")
    return try String(contentsOf: url, encoding: .utf8)
}

private func unit(
    _ name: String = "test.service",
    load: SystemdLoadState = .loaded,
    active: SystemdActiveState = .inactive,
    sub: String = "dead",
    enablement: SystemdEnablement = .enabled,
    preset: SystemdPreset = .absent,
    detail: SystemdDetail? = nil
) -> SystemdUnit {
    SystemdUnit(
        host: .remote(alias: "nixos"), scope: .system, name: name,
        load: load, active: active, sub: SystemdSubState(raw: sub),
        enablement: enablement, vendorPreset: preset, detail: detail)
}

@Suite("systemctl list-units parsing")
struct ListUnitsParsing {
    @Test("Given real list-units output, it parses every row and invents none")
    func parsesUbuntuFixture() throws {
        let rows = SystemctlParser.parseListUnits(try fixture("systemctl-list-units-ubuntu.txt"))

        #expect(rows.count == 201)
        #expect(rows.allSatisfy { $0.unit.hasSuffix(".service") })
    }

    @Test("Given a description with punctuation, it keeps the whole remainder verbatim")
    func keepsDescriptionRemainder() throws {
        let rows = SystemctlParser.parseListUnits(try fixture("systemctl-list-units-nixos.txt"))
        let byName = Dictionary(rows.map { ($0.unit, $0) }) { first, _ in first }

        #expect(byName["forgejo.service"]?.description == "Forgejo (Beyond coding. We forge.)")
        #expect(
            byName["dnsobs.service"]?.description == "dnsobs — RouterOS DNS query collector and UI")
    }

    @Test("Given the marker form (no --plain), it yields the same unit set as the plain capture")
    func stripsMarkersFromRealCapture() throws {
        let marked = SystemctlParser.parseListUnits(
            try fixture("systemctl-list-units-marker-ubuntu.txt"))
        let plain = SystemctlParser.parseListUnits(try fixture("systemctl-list-units-ubuntu.txt"))

        #expect(marked.count == plain.count)
        #expect(Set(marked.map(\.unit)) == Set(plain.map(\.unit)))
    }

    @Test("Given each marker glyph systemd can emit, it strips it")
    func stripsEveryMarkerGlyph() {
        // SYNTHESISED. `*` is the fallback systemd uses under LC_ALL=C, which is the locale we set.
        for glyph in ["●", "×", "→", "↻", "*"] {
            let rows = SystemctlParser.parseListUnits(
                "\(glyph) marked.service loaded active running Marked")

            #expect(rows.count == 1)
            #expect(rows.first?.unit == "marked.service")
            #expect(rows.first?.description == "Marked")
        }
    }

    @Test("Given content-dependent column padding, both widths parse identically")
    func paddingIsIrrelevant() {
        // SYNTHESISED: the wide `--all` padding against the narrow form observed without `--all`.
        let wide = SystemctlParser.parseListUnits(
            "cron.service           loaded    active   running Regular background program processing")
        let narrow = SystemctlParser.parseListUnits(
            "cron.service loaded active running Regular background program processing")

        #expect(wide == narrow)
        #expect(wide.first?.sub == "running")
    }

    @Test("Given a description that echoes the unit name, description is nil")
    func echoedDescriptionIsNil() throws {
        let rows = SystemctlParser.parseListUnits(try fixture("systemctl-list-units-ubuntu.txt"))
        let auditd = try #require(rows.first { $0.unit == "auditd.service" })

        #expect(auditd.load == "not-found")
        #expect(auditd.description == nil)
    }

    @Test("Given a row with fewer than four columns, it skips the row rather than filling blanks")
    func skipsShortRow() {
        #expect(SystemctlParser.parseListUnits("broken.service loaded").isEmpty)
    }

    @Test("Given systemctl's truncation ellipsis, it skips the row")
    func skipsTruncatedRow() {
        // SYNTHESISED: only reachable if a transport allocates a pty. The guard is what keeps a
        // half-written unit name from ever addressing a service.
        #expect(
            SystemctlParser.parseListUnits(
                "very-long-name….service loaded active running Desc"
            ).isEmpty)
        #expect(
            SystemctlParser.parseListUnits(
                "cron.service loaded active running Regular background program…"
            ).isEmpty)
    }
}

@Suite("systemctl list-unit-files parsing")
struct ListUnitFilesParsing {
    @Test("Given the Ubuntu fixture, every row parses and the state histogram matches")
    func parsesUbuntuHistogram() throws {
        let rows = SystemctlParser.parseListUnitFiles(
            try fixture("systemctl-list-unit-files-ubuntu.txt"))
        var histogram: [String: Int] = [:]
        for row in rows { histogram[row.state, default: 0] += 1 }

        #expect(rows.count == 297)
        #expect(histogram["static"] == 153)
        #expect(histogram["enabled"] == 74)
        #expect(histogram["alias"] == 25)
    }

    @Test("Given `-` in the PRESET column, the preset is absent, not disabled")
    func dashPresetIsAbsent() {
        let rows = SystemctlParser.parseListUnitFiles("apport-autoreport.service static -")

        #expect(rows.first?.preset == "-")
        #expect(SystemdPreset.parse(rows[0].preset ?? "") == .absent)
    }

    @Test("Given the NixOS fixture, `linked` and `ignored` are recognised words, not unknowns")
    func nixosLinkedAndIgnored() throws {
        let rows = SystemctlParser.parseListUnitFiles(
            try fixture("systemctl-list-unit-files-nixos.txt"))

        #expect(rows.count == 146)
        #expect(rows.filter { $0.state == "linked" }.count == 66)
        #expect(rows.allSatisfy { SystemdEnablement.parse($0.state) != .unrecognised($0.state) })
        #expect(
            rows.filter { $0.preset == "ignored" }.allSatisfy {
                SystemdPreset.parse($0.preset ?? "") == .ignored
            })
    }

    @Test("Given an unknown future state word, it is unrecognised and the unit reads unknown")
    func futureStateWord() {
        // SYNTHESISED: no capture can contain a word systemd has not shipped yet.
        let rows = SystemctlParser.parseListUnitFiles("future.service quantum-enabled -")
        let state = SystemdEnablement.parse(rows[0].state)

        #expect(state == .unrecognised("quantum-enabled"))
        #expect(state.isUserSwitchable == false)
        #expect(state.whyNotSwitchable != nil)
    }

    @Test("Given the pre-v245 two-column form, it parses with an absent preset")
    func twoColumnForm() {
        // SYNTHESISED: RHEL 8 (systemd 239) and Debian 10 (241) print no PRESET column.
        let rows = SystemctlParser.parseListUnitFiles("legacy.service enabled")

        #expect(rows.count == 1)
        #expect(rows[0].preset == nil)
        #expect(SystemdPreset.parse(rows[0].preset ?? "") == .absent)
    }
}

@Suite("systemctl show parsing")
struct ShowParsing {
    @Test("Given a multi-unit capture, it returns one record per Id")
    func recordsKeyedById() throws {
        let records = SystemctlParser.parseShow(
            try fixture("systemctl-show-multi-missing-nixos.txt"))

        #expect(Set(records.keys) == ["sshd.service", "no-such.service", "dbus-broker.service"])
    }

    @Test("Given a value containing `=`, it splits on the first one only")
    func splitsOnFirstEquals() throws {
        let records = SystemctlParser.parseShow(
            try fixture("systemctl-show-multi-missing-nixos.txt"))

        #expect(
            records["no-such.service"]?["LoadError"]
                == "org.freedesktop.systemd1.NoSuchUnit \"Unit no-such.service not found.\"")
    }

    @Test("Given a nonexistent unit at exit 0, it is not-found with an ABSENT unit-file state")
    func nonexistentUnitIsAbsentNotDisabled() throws {
        let records = SystemctlParser.parseShow(
            try fixture("systemctl-show-multi-missing-nixos.txt"))
        let merged = try #require(
            SystemdRepository.merge(
                listUnits: [
                    SystemdListUnitsRow(
                        unit: "no-such.service", load: "not-found", active: "inactive",
                        sub: "dead", description: nil)
                ],
                unitFiles: nil, show: records, host: .remote(alias: "nixos"), scope: .system))
        let missing = try #require(merged.first)

        #expect(missing.load == .notFound)
        #expect(missing.enablement == .absent)
        #expect(missing.enablement != .disabled)
        #expect(missing.health == .noDefinition)
    }

    @Test("Given an omitted timestamp and an empty one, both read as nil")
    func absentTimestampsAgree() throws {
        // The unfiltered capture OMITS ActiveEnterTimestamp for nix-daemon entirely; the
        // --property= capture PRINTS it empty for apt-daily. Two shapes, one meaning.
        let full = SystemctlParser.parseShow(try fixture("systemctl-show-nixos.txt"))
        let filtered = SystemctlParser.parseShow(
            try fixture("systemctl-show-timestamps-ubuntu.txt"))

        #expect(full["nix-daemon.service"]?["ActiveEnterTimestamp"] == nil)
        #expect(filtered["apt-daily.service"]?["ActiveEnterTimestamp"] == "")

        let nixDaemon = try #require(
            SystemdRepository.merge(
                listUnits: [
                    SystemdListUnitsRow(
                        unit: "nix-daemon.service", load: "loaded", active: "inactive",
                        sub: "dead", description: nil)
                ],
                unitFiles: nil, show: full, host: .remote(alias: "nixos"), scope: .system)?.first)
        let aptDaily = try #require(
            SystemdRepository.merge(
                listUnits: [
                    SystemdListUnitsRow(
                        unit: "apt-daily.service", load: "loaded", active: "inactive",
                        sub: "dead", description: nil)
                ],
                unitFiles: nil, show: filtered, host: .remote(alias: "homelab"), scope: .system)?
                .first)

        #expect(nixDaemon.detail?.activeEnterTimestamp == nil)
        #expect(aptDaily.detail?.activeEnterTimestamp == nil)
    }

    @Test("Given a record with no Id, it is discarded rather than attributed to a neighbour")
    func recordWithoutIdIsDropped() {
        // SYNTHESISED: no capture omits Id, and the failure mode — one unit's runtime state shown
        // under another unit's name — is exactly the kind this app exists to refuse.
        let records = SystemctlParser.parseShow(
            """
            Id=real.service
            ActiveState=active

            ActiveState=failed
            SubState=failed
            """)

        #expect(records.count == 1)
        #expect(records["real.service"]?["ActiveState"] == "active")
    }
}

@Suite("systemd unit health")
struct UnitHealth {
    @Test("Given each real capture, health reads the state systemd reported")
    func tableFromCapture() throws {
        let records = SystemctlParser.parseShow(
            try fixture("systemctl-show-timestamps-ubuntu.txt"))
        let rows = ["apt-daily", "apparmor", "fancontrol", "console-getty"].map {
            SystemdListUnitsRow(
                unit: "\($0).service", load: "loaded",
                active: records["\($0).service"]?["ActiveState"] ?? "",
                sub: records["\($0).service"]?["SubState"] ?? "", description: nil)
        }
        let units = try #require(
            SystemdRepository.merge(
                listUnits: rows, unitFiles: nil, show: records,
                host: .remote(alias: "homelab"), scope: .system))
        let byName = Dictionary(units.map { ($0.name, $0) }) { first, _ in first }

        #expect(byName["fancontrol.service"]?.health == .failed)
        #expect(byName["apparmor.service"]?.health == .activeIdle)
        #expect(byName["apt-daily.service"]?.health == .stopped)
        #expect(byName["console-getty.service"]?.health == .stopped)
    }

    @Test("Given each inline state combination, health reads the documented case")
    func tableInline() {
        #expect(unit(load: .masked).health == .blocked)
        #expect(unit(load: .notFound).health == .noDefinition)
        #expect(unit(active: .active, sub: "running").health == .running)
        #expect(unit(active: .active, sub: "exited").health == .activeIdle)
        #expect(unit(active: .activating, sub: "auto-restart").health == .activeIdle)
        #expect(unit(load: .unrecognised("quantum")).health == .unknown)
        #expect(unit(active: .unrecognised("quantum")).health == .unknown)
        #expect(unit(active: .absent).health == .unknown)
        #expect(unit(load: .absent).health == .unknown)
    }

    @Test("Given a unit that is both masked and last-failed, it reports failed")
    func failedBeatsMasked() {
        #expect(unit(load: .masked, active: .failed, sub: "failed").health == .failed)
    }
}

@Suite("systemd needs attention")
struct NeedsAttention {
    @Test("Given the failed capture, it needs attention")
    func failedUnit() throws {
        let records = SystemctlParser.parseShow(
            try fixture("systemctl-show-timestamps-ubuntu.txt"))
        let fancontrol = try #require(records["fancontrol.service"])

        #expect(fancontrol["Result"] == "exit-code")
        #expect(unit(active: .failed, sub: "failed").needsAttention)
    }

    @Test("Given a completed oneshot with an EMPTY ActiveEnterTimestamp, it does NOT need attention")
    func completedOneshotIsQuiet() throws {
        // The regression test for the whole 'enabled but never started' trap: apt-daily ran today
        // (InactiveEnterTimestamp is set, Result=success) yet ActiveEnterTimestamp is empty. Any
        // inference from that emptiness fails here.
        let records = SystemctlParser.parseShow(
            try fixture("systemctl-show-timestamps-ubuntu.txt"))
        let aptDaily = try #require(
            SystemdRepository.merge(
                listUnits: [
                    SystemdListUnitsRow(
                        unit: "apt-daily.service", load: "loaded", active: "inactive",
                        sub: "dead", description: nil)
                ],
                unitFiles: nil, show: records, host: .remote(alias: "homelab"), scope: .system)?
                .first)

        #expect(aptDaily.detail?.activeEnterTimestamp == nil)
        #expect(aptDaily.detail?.inactiveEnterTimestamp == "Wed 2026-09-09 18:36:03 EEST")
        #expect(aptDaily.detail?.result == "success")
        #expect(aptDaily.enablement == .static)
        #expect(aptDaily.needsAttention == false)
    }

    @Test("Given a timer-triggered inactive unit, it does not need attention")
    func timerTriggeredIsQuiet() throws {
        let records = SystemctlParser.parseShow(
            try fixture("systemctl-show-timestamps-ubuntu.txt"))
        let aptDaily = try #require(records["apt-daily.service"])

        #expect(aptDaily["TriggeredBy"] == "apt-daily.timer")
        #expect(
            unit(
                enablement: .enabled,
                detail: SystemdDetail(result: "success", triggeredBy: ["apt-daily.timer"])
            ).needsAttention == false)
    }

    @Test("Given not-found dependency noise, it does not need attention")
    func notFoundIsNotADefect() throws {
        let rows = SystemctlParser.parseListUnits(try fixture("systemctl-list-units-ubuntu.txt"))
        let notFound = rows.filter { $0.load == "not-found" }

        #expect(notFound.count == 21)
        #expect(unit(load: .notFound).needsAttention == false)
        #expect(unit(load: .notFound).health == .noDefinition)
    }

    @Test("Given a flapping auto-restart unit, it needs attention even though it is not failed")
    func flappingAutoRestart() {
        let flapping = unit(
            active: .activating, sub: "auto-restart",
            detail: SystemdDetail(result: "exit-code"))

        #expect(flapping.health != .failed)
        #expect(flapping.needsAttention)
    }
}

@Suite("systemd merge")
struct Merge {
    private let host = HostID.remote(alias: "nixos")

    @Test("Given a unit known only to list-unit-files, its ActiveState is absent, not stopped")
    func fileOnlyUnitIsUnknown() throws {
        let units = try #require(
            SystemdRepository.merge(
                listUnits: [
                    SystemdListUnitsRow(
                        unit: "loaded.service", load: "loaded", active: "active", sub: "running",
                        description: nil)
                ],
                unitFiles: [
                    SystemdUnitFileRow(unit: "loaded.service", state: "enabled", preset: "-"),
                    SystemdUnitFileRow(unit: "file-only.service", state: "disabled", preset: "-"),
                ],
                show: [:], host: host, scope: .system))
        let fileOnly = try #require(units.first { $0.name == "file-only.service" })

        #expect(fileOnly.active == .absent)
        #expect(fileOnly.active != .inactive)
        #expect(fileOnly.health == .unknown)
        #expect(fileOnly.enablement == .disabled)
    }

    @Test("Given a unit known only to list-units, its enablement is absent and the row survives")
    func loadedWithNoUnitFile() throws {
        let units = try #require(
            SystemdRepository.merge(
                listUnits: [
                    SystemdListUnitsRow(
                        unit: "transient.service", load: "loaded", active: "active",
                        sub: "running", description: "Made at runtime")
                ],
                unitFiles: [], show: [:], host: host, scope: .system))

        #expect(units.count == 1)
        #expect(units[0].enablement == .absent)
        #expect(units[0].vendorPreset == .absent)
        #expect(units[0].health == .running)
    }

    @Test("Given disagreeing sources, show wins over the columnar state")
    func showWins() throws {
        let units = try #require(
            SystemdRepository.merge(
                listUnits: [
                    SystemdListUnitsRow(
                        unit: "cron.service", load: "loaded", active: "inactive", sub: "dead",
                        description: "Stale description")
                ],
                unitFiles: [SystemdUnitFileRow(unit: "cron.service", state: "disabled", preset: "-")],
                show: [
                    "cron.service": [
                        "Id": "cron.service", "LoadState": "loaded", "ActiveState": "active",
                        "SubState": "running", "UnitFileState": "enabled",
                        "Description": "Regular background program processing",
                    ]
                ],
                host: host, scope: .system))

        #expect(units[0].active == .active)
        #expect(units[0].sub.raw == "running")
        #expect(units[0].enablement == .enabled)
        #expect(units[0].description == "Regular background program processing")
        #expect(units[0].health == .running)
    }

    @Test("Given list-units parsed to zero rows, the whole scope is nil, not empty")
    func zeroRowsIsUnenumerated() {
        #expect(
            SystemdRepository.merge(
                listUnits: [], unitFiles: [SystemdUnitFileRow(unit: "a.service", state: "enabled", preset: nil)],
                show: [:], host: host, scope: .system) == nil)
        #expect(
            SystemdRepository.merge(
                listUnits: nil, unitFiles: nil, show: [:], host: host, scope: .system) == nil)
    }

    @Test("Given show returned nothing, units keep their columnar state and the result is non-nil")
    func showFailureFallsBackToColumns() throws {
        let units = try #require(
            SystemdRepository.merge(
                listUnits: [
                    SystemdListUnitsRow(
                        unit: "cron.service", load: "loaded", active: "active", sub: "running",
                        description: "Regular background program processing")
                ],
                unitFiles: [SystemdUnitFileRow(unit: "cron.service", state: "enabled", preset: "enabled")],
                show: [:], host: host, scope: .system))

        #expect(units.count == 1)
        #expect(units[0].health == .running)
        #expect(units[0].enablement == .enabled)
        #expect(units[0].detail == nil)
    }

    @Test("Given an empty show property, the columnar fact survives rather than being erased")
    func emptyPropertyDoesNotEraseAKnownFact() throws {
        // Silence is not a contradiction. `UnitFileState=` means systemd declined to answer, and
        // downgrading a state `list-unit-files` DID report would manufacture an unknown.
        let units = try #require(
            SystemdRepository.merge(
                listUnits: [
                    SystemdListUnitsRow(
                        unit: "cron.service", load: "loaded", active: "active", sub: "running",
                        description: nil)
                ],
                unitFiles: [SystemdUnitFileRow(unit: "cron.service", state: "static", preset: "-")],
                show: ["cron.service": ["Id": "cron.service", "UnitFileState": ""]],
                host: host, scope: .system))

        #expect(units[0].enablement == .static)
    }

    @Test("Given the real NixOS captures, the merged list covers the union of both name lists")
    func realCaptureUnion() throws {
        let listUnits = SystemctlParser.parseListUnits(
            try fixture("systemctl-list-units-nixos.txt"))
        let unitFiles = SystemctlParser.parseListUnitFiles(
            try fixture("systemctl-list-unit-files-nixos.txt"))
        let show = SystemctlParser.parseShow(try fixture("systemctl-show-nixos.txt"))
        let units = try #require(
            SystemdRepository.merge(
                listUnits: listUnits, unitFiles: unitFiles, show: show, host: host, scope: .system))

        let expected = Set(listUnits.map(\.unit)).union(unitFiles.map(\.unit))
        #expect(Set(units.map(\.name)) == expected)
        // Every unit the file list knows but list-units never loaded has NO ActiveState, so it must
        // never read `.stopped`: absence from `list-units --all` means systemd has never loaded it,
        // which is a different fact from "it is stopped". The masked ones read `.blocked`, because
        // masked IS something systemd reported.
        let fileOnly = expected.subtracting(listUnits.map(\.unit)).subtracting(show.keys)
        #expect(fileOnly.isEmpty == false)
        let orphans = units.filter { fileOnly.contains($0.name) }
        #expect(orphans.allSatisfy { $0.active == .absent })
        #expect(orphans.allSatisfy { $0.health == .unknown || $0.health == .blocked })
        #expect(orphans.contains { $0.health == .unknown })
        #expect(orphans.allSatisfy { $0.health != .stopped })
    }
}

@Suite("systemctl cat parsing")
struct CatParsing {
    @Test("Given a symlinked NixOS fragment, it records both the path and the target")
    func symlinkHeader() throws {
        let definition = SystemctlParser.parseCat(try fixture("systemctl-cat-nixos-sshd.txt"))
        let fragment = try #require(definition.fragments.first)

        #expect(definition.fragments.count == 1)
        #expect(fragment.path == "/etc/systemd/system/sshd.service")
        #expect(
            fragment.symlinkTarget
                == "/nix/store/6jbjdnkccd40wbq6whabzvgf73rigsd8-unit-sshd.service/sshd.service")
        #expect(fragment.text.hasPrefix("[Unit]"))
        #expect(definition.maskedNotice == nil)
    }

    @Test("Given a masked unit, it yields the notice and no fragments")
    func maskedNotice() throws {
        let definition = SystemctlParser.parseCat(try fixture("systemctl-cat-masked-nixos.txt"))

        #expect(definition.fragments.isEmpty)
        #expect(definition.maskedNotice == "Unit console-getty.service is masked.")
    }

    @Test("Given a fragment plus a drop-in, it yields two fragments in order")
    func fragmentAndDropIn() {
        // SYNTHESISED: no host in reach has a drop-in whose body is small enough to inline.
        let definition = SystemctlParser.parseCat(
            """
            # /usr/lib/systemd/system/x.service
            [Unit]
            Description=X

            # /etc/systemd/system/x.service.d/override.conf
            [Service]
            Restart=always
            """)

        #expect(definition.fragments.count == 2)
        #expect(definition.fragments[0].path == "/usr/lib/systemd/system/x.service")
        #expect(definition.fragments[0].text == "[Unit]\nDescription=X")
        #expect(definition.fragments[1].path == "/etc/systemd/system/x.service.d/override.conf")
        #expect(definition.fragments[1].symlinkTarget == nil)
        #expect(definition.fragments[1].text == "[Service]\nRestart=always")
    }
}

@Suite("systemd operations")
struct Operations {
    private let sshd = SystemdUnit(
        host: .remote(alias: "nixos"), scope: .system, name: "sshd.service",
        load: .loaded, active: .active, sub: SystemdSubState(raw: "running"),
        enablement: .enabled, vendorPreset: .ignored)

    private let userDBus = SystemdUnit(
        host: .remote(alias: "homelab"), scope: .user(remoteLogin: "art"), name: "dbus.service",
        load: .loaded, active: .active, sub: SystemdSubState(raw: "running"),
        enablement: .static, vendorPreset: .absent)

    @Test("Given each operation, the argv is exactly systemctl's own words")
    func exactArguments() {
        #expect(
            SystemdController.arguments(for: .start, unit: sshd) == ["--system", "start", "sshd.service"])
        #expect(
            SystemdController.arguments(for: .stop, unit: sshd) == ["--system", "stop", "sshd.service"])
        #expect(
            SystemdController.arguments(for: .restart, unit: sshd)
                == ["--system", "restart", "sshd.service"])
        #expect(
            SystemdController.arguments(for: .enableUnit, unit: sshd)
                == ["--system", "enable", "sshd.service"])
        #expect(
            SystemdController.arguments(for: .disableUnit, unit: sshd)
                == ["--system", "disable", "sshd.service"])
        #expect(
            SystemdController.arguments(for: .enableNow, unit: sshd)
                == ["--system", "enable", "--now", "sshd.service"])
        #expect(
            SystemdController.arguments(for: .disableNow, unit: sshd)
                == ["--system", "disable", "--now", "sshd.service"])
        #expect(
            SystemdController.arguments(for: .start, unit: userDBus)
                == ["--user", "start", "dbus.service"])
    }

    @Test("Given any operation and any scope, the scope flag is always present")
    func scopeFlagAlwaysPresent() {
        for operation in SystemdOperation.allCases {
            for target in [sshd, userDBus] {
                let argv = SystemdController.arguments(for: operation, unit: target)

                #expect(argv.contains(target.scope.flag))
                #expect(argv.contains("--system") || argv.contains("--user"))
                #expect(argv.last == target.name)
            }
        }
    }

    @Test("Given the persistence axes, each operation declares the ones it actually moves")
    func axes() {
        #expect(SystemdOperation.start.isPersistent == false)
        #expect(SystemdOperation.start.movesRuntime)
        #expect(SystemdOperation.enableUnit.isPersistent)
        #expect(SystemdOperation.enableUnit.movesRuntime == false)
        #expect(SystemdOperation.enableNow.isPersistent)
        #expect(SystemdOperation.enableNow.movesRuntime)
    }

    @Test("Given a scope and an escalation, elevation is required only where root is")
    func elevation() {
        #expect(
            SystemdController.needsElevation(
                scope: .user(remoteLogin: "art"), escalation: .sudoNonInteractive(sudoPath: "/usr/bin/sudo"))
                == false)
        #expect(SystemdController.needsElevation(scope: .system, escalation: .alreadyRoot) == false)
        #expect(SystemdController.needsElevation(scope: .system, escalation: .notNeeded) == false)
        #expect(
            SystemdController.needsElevation(
                scope: .system, escalation: .sudoNonInteractive(sudoPath: "/usr/bin/sudo")))
        // Needed but unobtainable is still NEEDED: answering false here would issue a command
        // that fails for a reason the user cannot read.
        #expect(
            SystemdController.needsElevation(
                scope: .system, escalation: .unavailable(reason: "sudo -n exited 1")))
    }

    @Test("Given a non-switchable unit, enable and disable are refused before any argv is built")
    func refusesUnswitchableEnablement() async {
        let runner = RecordingRunner()
        let controller = SystemdController(
            runner: runner, systemctlPath: "/run/current-system/sw/bin/systemctl",
            escalation: .alreadyRoot)
        let outcome = await controller.perform(.enableNow, on: userDBus)

        #expect(outcome.succeeded == false)
        #expect(outcome.message.contains("[Install]"))
        #expect(await runner.invocations.isEmpty)
    }

    @Test("Given no route to root, a system operation is refused rather than attempted")
    func refusesWithoutElevation() async {
        let runner = RecordingRunner()
        let controller = SystemdController(
            runner: runner, systemctlPath: "/usr/bin/systemctl",
            escalation: .unavailable(reason: "sudo -n exited 1"))
        let outcome = await controller.perform(.restart, on: sshd)

        #expect(outcome.succeeded == false)
        #expect(outcome.message.contains("sudo -n exited 1"))
        #expect(await runner.invocations.isEmpty)
    }

    @Test("Given a root transport, the command is issued unprivileged and echoed verbatim")
    func rootTransportIssuesPlainCommand() async {
        let runner = RecordingRunner()
        let controller = SystemdController(
            runner: runner, systemctlPath: "/run/current-system/sw/bin/systemctl",
            escalation: .alreadyRoot)
        let outcome = await controller.perform(.restart, on: sshd)

        #expect(outcome.succeeded)
        #expect(await runner.invocations.count == 1)
        #expect(await runner.invocations.first?.privileged == false)
        #expect(
            await runner.invocations.first?.arguments == ["--system", "restart", "sshd.service"])
    }

    @Test("Given a transport failure, the outcome carries the transport's own words")
    func transportFailureSurfaces() async {
        let runner = RecordingRunner(outcome: .transportFailure("ssh: connect to host nixos: down"))
        let controller = SystemdController(
            runner: runner, systemctlPath: "/usr/bin/systemctl", escalation: .alreadyRoot)
        let outcome = await controller.perform(.start, on: sshd)

        #expect(outcome.succeeded == false)
        #expect(outcome.message == "ssh: connect to host nixos: down")
    }
}

@Suite("systemd enablement switchability")
struct Switchability {
    @Test("Given every enablement word, only the three honest ones are switchable")
    func onlyThreeAreSwitchable() {
        let switchable: [SystemdEnablement] = [.enabled, .enabledRuntime, .disabled]
        let notSwitchable: [SystemdEnablement] = [
            .masked, .maskedRuntime, .linked, .linkedRuntime, .alias, .static, .indirect,
            .generated, .transient, .bad, .absent, .unrecognised("quantum"),
        ]

        for state in switchable {
            #expect(state.isUserSwitchable)
            #expect(state.whyNotSwitchable == nil)
        }
        for state in notSwitchable {
            #expect(state.isUserSwitchable == false)
            // Every hidden control owes the user a sentence; a silently missing button is the
            // same lie as a button in the wrong position.
            #expect(state.whyNotSwitchable?.isEmpty == false)
        }
    }

    @Test("Given the NixOS unit-file capture, most rows are honestly not switchable")
    func nixosMajorityIsNotSwitchable() throws {
        let rows = SystemctlParser.parseListUnitFiles(
            try fixture("systemctl-list-unit-files-nixos.txt"))
        let notSwitchable = rows.filter { !SystemdEnablement.parse($0.state).isUserSwitchable }

        // 66 linked + 11 alias + 1 masked: a tri-state forced to answer "enabled or disabled?"
        // would be lying about more than half this host.
        #expect(notSwitchable.count == 78)
    }
}

@Suite("systemd risk gates")
struct Risk {
    @Test("Given the verified transport unit, it is a lockout risk")
    func transportUnit() {
        #expect(unit("sshd.service").risk(transportUnitNames: ["sshd.service"]) == .lockoutRisk)
        #expect(unit("sshd.service").risk(transportUnitNames: []) != .lockoutRisk)
    }

    @Test("Given a vendor fragment path, it is vendor-owned")
    func vendorOwned() {
        #expect(
            unit(detail: SystemdDetail(fragmentPath: "/usr/lib/systemd/system/cron.service"))
                .risk(transportUnitNames: []) == .vendorOwned)
        #expect(
            unit(detail: SystemdDetail(fragmentPath: "/nix/store/abc-unit-foo/foo.service"))
                .risk(transportUnitNames: []) == .vendorOwned)
    }

    @Test("Given a local fragment and an unremarkable name, it is routine")
    func routine() {
        #expect(
            unit("local.service", detail: SystemdDetail(fragmentPath: "/etc/systemd/system/local.service"))
                .risk(transportUnitNames: ["sshd.service"]) == .routine)
    }

    @Test("Given a network unit, the labelled heuristic raises lockout risk without a probe")
    func networkHeuristic() {
        #expect(unit("tailscaled.service").risk(transportUnitNames: []) == .lockoutRisk)
    }
}

@Suite("systemd journal meta lines")
struct JournalSource {
    @Test("Given journalctl's own commentary, it is recognised as meta, not content")
    func metaLines() throws {
        let text = try fixture("journalctl-fancontrol-ubuntu.txt")
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        #expect(LogSource.isJournalMetaLine("-- No entries --"))
        #expect(LogSource.isJournalMetaLine("-- Boot 1f33d0bf81414219b03860e4a9de91ef --"))
        #expect(LogSource.isJournalMetaLine("-- Journal begins at Mon 2026-08-18 19:31:31 EEST."))
        #expect(LogSource.isJournalMetaLine("-- Reboot --"))
        #expect(lines.filter(LogSource.isJournalMetaLine).count == 4)
        // The capture script's own separator is not journalctl talking.
        #expect(LogSource.isJournalMetaLine("--- nonexistent ---") == false)
        #expect(
            LogSource.isJournalMetaLine(
                "2026-08-18T16:31:32+00:00 pc fancontrol[1153]: Loading configuration") == false)
    }

    @Test("Given a journal source, its identity carries host, scope and unit")
    func identity() {
        let source = LogSource.journal(
            host: .remote(alias: "nixos"), scope: .system, unit: "sshd.service",
            journalctlPath: "/run/current-system/sw/bin/journalctl", sshArguments: ["nixos", "true"])

        #expect(source.id == "journal:ssh:nixos:system:sshd.service")
        #expect(source.title == "journal (sshd.service)")
        #expect(source.command.executable == "/usr/bin/ssh")
        #expect(source.command.arguments == ["nixos", "true"])
    }
}

/// Records what was asked of the transport without going near a network. Every operation test
/// asserts on the argv, because the argv is the whole safety surface.
private actor RecordingRunner: CommandRunning {
    struct Invocation: Sendable {
        let executable: String
        let arguments: [String]
        let privileged: Bool
    }

    nonisolated var hostID: HostID { .remote(alias: "nixos") }

    private(set) var invocations: [Invocation] = []
    private let outcome: CommandOutcome

    init(outcome: CommandOutcome = .ran(CommandResult(exitCode: 0, stdout: "", stderr: ""))) {
        self.outcome = outcome
    }

    func run(executable: String, arguments: [String], deadline: Duration) async -> CommandOutcome {
        invocations.append(
            Invocation(executable: executable, arguments: arguments, privileged: false))
        return outcome
    }

    func runPrivileged(executable: String, arguments: [String], deadline: Duration) async
        -> CommandOutcome
    {
        invocations.append(
            Invocation(executable: executable, arguments: arguments, privileged: true))
        return outcome
    }
}
