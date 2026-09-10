import Foundation
import Testing

@testable import LaunchDeckCore

// Fixture provenance, so a future recapture knows what came off a machine and what did not:
//
//   btm-dumpbtm.txt                REAL CAPTURE, verbatim, `/usr/bin/sfltool dumpbtm` on this Mac
//                                  (macOS 26.0, uid 501): 1024 lines, 3 sections, 75 records.
//   btm-dumpbtm-empty.txt          DERIVED — lines 1-8 of the capture, every record removed.
//   btm-dumpbtm-disagreement.txt   SYNTHESISED — the capture with line 327 alone changed from
//                                  `[enabled, allowed, notified] (0xb)` to
//                                  `[disabled, allowed, notified] (0xa)`. Every launchd-backed
//                                  record in the real capture is enabled, so the disagreement the
//                                  feature exists to name cannot be captured, only derived. The
//                                  substituted token is not invented: it occurs 13x in the capture.
//   btm-dumpbtm-unknown-fields.txt DERIVED — the UID 501 header plus record #2, with an
//                                  unmodelled `Type`, an unmodelled `Disposition` and an added
//                                  `Provenance Chain` field.
//   btm-dumpbtm-future.txt         SYNTHESISED — a plausible future format (JSON) carrying the
//                                  same information under different keys.
//
// A few cases need a one-field edit of the real capture that no fixture file carries; those are
// derived in the test itself with `replacingOccurrences`, never retyped.

private func fixture(_ name: String) throws -> String {
    let url = try #require(
        Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil),
        "missing fixture \(name)")
    return try String(contentsOf: url, encoding: .utf8)
}

private let uid: uid_t = 501

private func job(
    label: String = "com.art.job",
    domain: ServiceDomain = .gui(uid: uid),
    plistURL: URL? = URL(filePath: "/Users/art/Library/LaunchAgents/com.art.job.plist"),
    tier: PrivilegeTier = .userWritable,
    loadState: LoadState = .notLoaded,
    overrideState: OverrideState = .unset
) -> Job {
    Job(
        label: label, domain: domain, plistURL: plistURL, tier: tier,
        loadState: loadState, overrideState: overrideState)
}

private func snapshot(_ name: String) throws -> BTMSnapshot {
    try #require(BTMParser.parse(try fixture(name)))
}

private func indexed(_ name: String) throws -> BackgroundItemState {
    .indexed(BackgroundItemIndex(try snapshot(name)))
}

private func item(_ snapshot: BTMSnapshot, identifier: String) throws -> BackgroundItem {
    try #require(snapshot.items.first { $0.identifier == identifier })
}

@Suite("sfltool dumpbtm parsing")
struct BTMParsing {
    @Test("Given the real dumpbtm capture, it finds every section and every record")
    func parsesCapture() throws {
        let subject = try snapshot("btm-dumpbtm.txt")

        #expect(subject.sections.count == 3)
        #expect(subject.items.count == 75)
        #expect(subject.sections.map(\.items.count) == [16, 5, 54])
    }

    @Test("Given the capture, it reads each section's UID and container UUID")
    func sectionIdentity() throws {
        let sections = try snapshot("btm-dumpbtm.txt").sections

        #expect(sections.map(\.uidRaw) == ["-2", "0", "501"])
        // -2 does not fit uid_t; the section keeps its raw token and all of its records rather
        // than being dropped for a header we could not fully read.
        #expect(sections.map(\.uid) == [nil, 0, 501])
        #expect(sections[0].items.isEmpty == false)
        #expect(sections[2].containerUUID == "B2D78C87-D85A-446A-8586-03C638E0182E")
    }

    @Test("Given a section header, it reads the migration flags")
    func migrationFlags() throws {
        let sections = try snapshot("btm-dumpbtm.txt").sections

        #expect(sections.map(\.serviceManagementMigrated) == [true, false, true])
        #expect(sections.map(\.launchServicesRegistered) == [false, false, true])
    }

    @Test("Given a legacy daemon record, it reads every modelled field")
    func legacyDaemonRecord() throws {
        let subject = try item(try snapshot("btm-dumpbtm.txt"), identifier: "16.homebrew.mxcl.et")

        #expect(subject.uuid == "224D1BC5-CAE5-4F83-9B11-76A7FC798265")
        #expect(subject.name == "etserver")
        #expect(subject.developerName == nil)
        #expect(subject.kind == .legacyDaemon)
        #expect(subject.typeRaw == "legacy daemon (0x10010)")
        #expect(subject.flagsRaw == "[ legacy ] (0x1)")
        #expect(subject.disposition == .enabled)
        #expect(subject.urlRaw == "file:///Library/LaunchDaemons/homebrew.mxcl.et.plist")
        #expect(subject.executablePath == "/opt/homebrew/opt/et/bin/etserver")
        #expect(subject.generation == 1)
        #expect(subject.parentIdentifier == "Unknown Developer")
    }

    @Test("Given a (null) field, it yields nil not the literal string")
    func nullIsNil() throws {
        let subject = try snapshot("btm-dumpbtm.txt")
        let grouping = try item(subject, identifier: "Unknown Developer")

        #expect(grouping.name == nil)
        #expect(grouping.urlRaw == nil)
        #expect(subject.items.contains { $0.name == "(null)" } == false)
        #expect(subject.items.contains { $0.urlRaw == "(null)" } == false)
    }

    @Test("Given Embedded Item Identifiers, it collects the children as children not as records")
    func embeddedIdentifiers() throws {
        let subject = try snapshot("btm-dumpbtm.txt")
        let grouping = try item(subject, identifier: "Unknown Developer")

        #expect(grouping.embeddedIdentifiers == ["16.homebrew.mxcl.tailscale"])
        // The 8 embedded blocks all look like `#1: …`; none of them became a record.
        #expect(subject.items.count == 75)
    }

    @Test("Given a field key containing a period, it is kept rather than dropped")
    func periodInKey() throws {
        let subject = try item(
            try snapshot("btm-dumpbtm.txt"), identifier: "16.dev.orbstack.OrbStack.privhelper")

        #expect(subject.otherFields["Assoc. Bundle IDs"] == "[ dev.kdrag0n.MacVirt ]")
    }

    @Test("Given fields at differing indentation, all are read")
    func indentationIsNotLoadBearing() throws {
        let subject = try item(
            try snapshot("btm-dumpbtm.txt"),
            identifier: "16.org.pqrs.service.daemon.Karabiner-Core-Service")

        #expect(subject.uuid == "4F9BD137-49F9-41F1-83B9-911BB826A2DF")
        #expect(subject.teamIdentifier == "G43BCU2T37")
        #expect(subject.developerName == "Fumihiko Takayama")
    }

    @Test("Given every Type value in the capture, each maps to a kind and none is dropped")
    func everyTypeIsModelled() throws {
        let items = try snapshot("btm-dumpbtm.txt").items

        #expect(items.contains { if case .other = $0.kind { true } else { false } } == false)
        #expect(Set(items.map(\.kind)).count == 10)
        #expect(items.filter { $0.kind == .app }.count == 23)
        #expect(items.filter { $0.kind == .developer }.count == 13)
        #expect(items.filter { $0.kind.isLaunchdBacked }.count == 24)
    }

    @Test("Given every Disposition value in the capture, the leading word decides")
    func everyDispositionIsRead() throws {
        let items = try snapshot("btm-dumpbtm.txt").items

        #expect(items.filter { $0.disposition == .enabled }.count == 44)
        #expect(items.filter { $0.disposition == .disabled }.count == 31)
        #expect(items.allSatisfy { $0.dispositionRaw.hasPrefix("[") })
        #expect(Set(items.map(\.dispositionRaw)).count == 4)
    }

    @Test("Given a Disposition whose first word is unrecognised, the record survives")
    func unknownDispositionSurvives() throws {
        let subject = try snapshot("btm-dumpbtm-unknown-fields.txt")

        #expect(subject.items.count == 1)
        #expect(subject.items[0].disposition == .unrecognized("quarantined"))
        #expect(subject.items[0].dispositionRaw == "[quarantined, allowed, notified] (0x99)")
    }

    @Test("Given an unrecognised Type, the record is listed but never treated as launchd-backed")
    func unknownTypeIsNeverLaunchdBacked() throws {
        let subject = try snapshot("btm-dumpbtm-unknown-fields.txt").items[0]

        #expect(subject.kind == .other("quantum agent"))
        #expect(subject.kind.isLaunchdBacked == false)
        #expect(subject.typeRaw == "quantum agent (0x99999)")
    }

    @Test("Given an unmodelled field, it is preserved in otherFields")
    func unmodelledFieldSurvives() throws {
        let subject = try snapshot("btm-dumpbtm-unknown-fields.txt").items[0]

        #expect(subject.otherFields["Provenance Chain"] == "signed by X")
    }

    @Test("Given a structurally valid dump with zero records, it returns nil not an empty snapshot")
    func zeroRecordsIsUnknown() throws {
        #expect(BTMParser.parse(try fixture("btm-dumpbtm-empty.txt")) == nil)
    }

    @Test("Given a completely different output format, it returns nil")
    func futureFormatIsUnknown() throws {
        #expect(BTMParser.parse(try fixture("btm-dumpbtm-future.txt")) == nil)
    }

    @Test("Given empty output, it returns nil")
    func emptyOutputIsUnknown() {
        #expect(BTMParser.parse("") == nil)
    }

    @Test("Given output truncated mid-record, the complete records survive")
    func truncatedOutput() throws {
        let head = try fixture("btm-dumpbtm.txt").split(
            separator: "\n", omittingEmptySubsequences: false
        ).prefix(30).joined(separator: "\n")

        let subject = try #require(BTMParser.parse(head))
        #expect(subject.items.count == 2)
    }

    @Test("Given record ordinals, they are preserved for display order")
    func ordinalsArePreserved() throws {
        let sections = try snapshot("btm-dumpbtm.txt").sections

        #expect(sections[2].items.map(\.index) == Array(1...54))
    }
}

@Suite("BTM identifier prefix")
struct BTMIdentifierPrefix {
    @Test("Given every launchd-backed legacy record, the stripped identifier is the plist stem")
    func prefixInvariantHoldsOnTheCapture() throws {
        let legacy = try snapshot("btm-dumpbtm.txt").items.filter {
            $0.kind == .legacyAgent || $0.kind == .legacyDaemon
        }

        #expect(legacy.count == 19)
        for record in legacy {
            let url = try #require(record.absolutePlistURL, "\(record.identifier)")
            #expect(record.strippedLabel == url.deletingPathExtension().lastPathComponent)
        }
    }

    @Test("Given an identifier with no numeric prefix, it yields nil rather than a mangled label")
    func noPrefixYieldsNil() {
        #expect(BTMParser.stripTypePrefix("Unknown Developer") == nil)
        #expect(BTMParser.stripTypePrefix("Benjamin Fleischer") == nil)
        #expect(BTMParser.stripTypePrefix("8") == nil)
        #expect(BTMParser.stripTypePrefix("8.") == nil)
    }

    @Test("Given a label containing dots and an at-sign, only the type prefix is stripped")
    func onlyThePrefixIsStripped() {
        #expect(BTMParser.stripTypePrefix("8.sh.brew.postgresql@17") == "sh.brew.postgresql@17")
        #expect(BTMParser.stripTypePrefix("16.homebrew.mxcl.et") == "homebrew.mxcl.et")
    }

    @Test("Given the observed type-prefix pairs, each prefix matches its type")
    func typePrefixCorrespondence() throws {
        // Documents the correspondence the capture shows; the parser deliberately does not depend
        // on it, so a machine that breaks the rule loses a join rather than gaining a wrong one.
        let expected: [BackgroundItemKind: String] = [
            .legacyDaemon: "16", .legacyAgent: "8", .app: "2", .loginItem: "4",
            .daemon: "16", .agent: "8", .spotlight: "64", .quicklook: "2048", .dockTile: "128",
        ]

        for record in try snapshot("btm-dumpbtm.txt").items {
            guard let prefix = expected[record.kind] else {
                #expect(record.kind == .developer)
                #expect(record.strippedLabel == nil)
                continue
            }
            #expect(record.identifier.hasPrefix(prefix + "."), "\(record.identifier)")
        }
    }
}

@Suite("BTM to launchd join")
struct BTMJoin {
    @Test("Given a job whose plist path matches a record, it joins by URL")
    func joinsByURL() throws {
        let index = BackgroundItemIndex(try snapshot("btm-dumpbtm.txt"))

        let match = try #require(
            index.match(
                plistURL: URL(
                    filePath: "/Users/art/Library/LaunchAgents/homebrew.mxcl.beszel-agent.plist"),
                label: "homebrew.mxcl.beszel-agent"))

        #expect(match.matchedBy == .plistURL)
        #expect(match.item.identifier == "8.homebrew.mxcl.beszel-agent")
    }

    @Test("Given a percent-encoded record URL, it still joins")
    func joinsThroughPercentEncoding() throws {
        // Derived from the real capture: the beszel record's URL replaced with an encoded one.
        // 8 URLs in the capture are percent-encoded, so the decoded comparison is required.
        let text = try fixture("btm-dumpbtm.txt").replacingOccurrences(
            of: "file:///Users/art/Library/LaunchAgents/homebrew.mxcl.beszel-agent.plist",
            with: "file:///Users/art/Library/LaunchAgents/my%20agent.plist")
        let index = BackgroundItemIndex(try #require(BTMParser.parse(text)))

        let match = try #require(
            index.match(
                plistURL: URL(filePath: "/Users/art/Library/LaunchAgents/my agent.plist"),
                label: "no.such.label"))

        #expect(match.matchedBy == .plistURL)
    }

    @Test("Given a job whose Label differs from its filename, the URL join still wins")
    func urlBeatsLabel() throws {
        let index = BackgroundItemIndex(try snapshot("btm-dumpbtm.txt"))

        let match = try #require(
            index.match(
                plistURL: URL(
                    filePath: "/Users/art/Library/LaunchAgents/homebrew.mxcl.beszel-agent.plist"),
                label: "com.example.renamed"))

        #expect(match.matchedBy == .plistURL)
        #expect(match.item.identifier == "8.homebrew.mxcl.beszel-agent")
    }

    @Test("Given an SMAppService record with a relative URL, it joins by stripped identifier")
    func joinsByIdentifierWhenTheURLIsInABundle() throws {
        let index = BackgroundItemIndex(try snapshot("btm-dumpbtm.txt"))

        let match = try #require(
            index.match(
                plistURL: nil, label: "org.pqrs.service.agent.Karabiner-Core-Service-rev2"))

        #expect(match.matchedBy == .identifier)
        #expect(match.item.absolutePlistURL == nil)
        #expect(match.item.hasBundleRelativeURL)
    }

    @Test("Given a record whose kind is not launchd-backed, it never joins")
    func loginItemsAreNotJobs() throws {
        let index = BackgroundItemIndex(try snapshot("btm-dumpbtm.txt"))

        #expect(index.match(plistURL: nil, label: "com.spotify.client.startuphelper") == nil)
    }

    @Test("Given a developer grouping record, it never joins")
    func groupingRecordsNeverJoin() throws {
        let index = BackgroundItemIndex(try snapshot("btm-dumpbtm.txt"))

        #expect(index.match(plistURL: nil, label: "Unknown Developer") == nil)
    }

    @Test("Given two records claiming the same plist, the first wins deterministically")
    func duplicateClaimsAreStable() throws {
        let url = "file:///Users/art/Library/LaunchAgents/com.art.duplicate.plist"
        func record(_ uuid: String) -> BackgroundItem {
            BackgroundItem(
                uuid: uuid, index: 1, sectionUID: 501, name: uuid, developerName: nil,
                teamIdentifier: nil, bundleIdentifier: nil, kind: .legacyAgent,
                typeRaw: "legacy agent (0x10008)", flagsRaw: "[ legacy ] (0x1)",
                dispositionRaw: "[enabled, allowed, notified] (0xb)", disposition: .enabled,
                identifier: "8.com.art.duplicate", urlRaw: url, executablePath: nil,
                generation: 1, parentIdentifier: nil, embeddedIdentifiers: [], otherFields: [:])
        }
        let index = BackgroundItemIndex(
            BTMSnapshot(sections: [
                BackgroundItemSection(
                    uid: 501, uidRaw: "501", containerUUID: nil, serviceManagementMigrated: true,
                    launchServicesRegistered: true, items: [record("first"), record("second")])
            ]))

        let match = try #require(
            index.match(
                plistURL: URL(filePath: "/Users/art/Library/LaunchAgents/com.art.duplicate.plist"),
                label: "com.art.duplicate"))

        #expect(match.item.uuid == "first")
    }
}

@Suite("BTM verdict")
struct BTMVerdicts {
    @Test("Given a job with no BTM record, the verdict is noRecord not disabled and not enabled")
    func absentIsNotDisabled() throws {
        let state = try indexed("btm-dumpbtm.txt")

        let verdict = state.verdict(
            for: job(
                label: "com.apple.Spotlight",
                plistURL: URL(filePath: "/System/Library/LaunchAgents/com.apple.Spotlight.plist")))

        #expect(verdict == .noRecord)
        #expect(verdict.isDisagreement == false)
        #expect(verdict.axisValue == "Not listed")
    }

    @Test("Given the source is unavailable, every job's verdict is sourceUnavailable")
    func unavailableSourceNeverAsserts() {
        let state = BackgroundItemState.unavailable(.timedOut(seconds: 20))

        let verdict = state.verdict(for: job())

        #expect(verdict == .sourceUnavailable(.timedOut(seconds: 20)))
        #expect(verdict.isDisagreement == false)
        #expect(verdict.axisValue == "Unknown")
    }

    @Test("Given a loaded, override-enabled job that BTM reports disabled, the verdict disagrees")
    func loadedButSwitchedOffAtLogin() throws {
        let state = try indexed("btm-dumpbtm-disagreement.txt")

        let verdict = state.verdict(
            for: job(
                label: "homebrew.mxcl.beszel-agent",
                plistURL: URL(
                    filePath: "/Users/art/Library/LaunchAgents/homebrew.mxcl.beszel-agent.plist"),
                loadState: .loaded(pid: 48149, lastExitStatus: 0),
                overrideState: .enabled))

        guard case .disagrees(let match, let kind) = verdict else {
            Issue.record("expected a disagreement, got \(verdict)")
            return
        }
        #expect(kind == .disabledInBTMButLoaded)
        #expect(match.item.identifier == "8.homebrew.mxcl.beszel-agent")
        #expect(verdict.axisValue == "Disabled")
    }

    @Test("Given a not-loaded job that BTM reports disabled, BTM is named as the explanation")
    func notLoadedAndSwitchedOff() throws {
        let state = try indexed("btm-dumpbtm-disagreement.txt")

        let verdict = state.verdict(
            for: job(
                label: "homebrew.mxcl.beszel-agent",
                plistURL: URL(
                    filePath: "/Users/art/Library/LaunchAgents/homebrew.mxcl.beszel-agent.plist"),
                loadState: .notLoaded, overrideState: .unset))

        guard case .disagrees(let match, let kind) = verdict else {
            Issue.record("expected a disagreement, got \(verdict)")
            return
        }
        #expect(kind == .disabledInBTMAndNotLoaded)
        #expect(match.item.disposition == .disabled)
    }

    @Test("Given a BTM-enabled job, the verdict agrees and raises no warning")
    func enabledAgrees() throws {
        let state = try indexed("btm-dumpbtm.txt")

        let verdict = state.verdict(
            for: job(
                label: "homebrew.mxcl.beszel-agent",
                plistURL: URL(
                    filePath: "/Users/art/Library/LaunchAgents/homebrew.mxcl.beszel-agent.plist"),
                loadState: .loaded(pid: 48149, lastExitStatus: 0), overrideState: .enabled))

        #expect(verdict.isDisagreement == false)
        #expect(verdict.axisValue == "Enabled")
    }

    @Test("Given a BTM-enabled job that is not loaded, it is still not a disagreement")
    func enabledButNotLoadedIsNotADisagreement() throws {
        // BTM `enabled` means "allowed to be registered", not "running". Asserting otherwise
        // would be the confident wrong answer.
        let state = try indexed("btm-dumpbtm.txt")

        let verdict = state.verdict(
            for: job(
                label: "homebrew.mxcl.beszel-agent",
                plistURL: URL(
                    filePath: "/Users/art/Library/LaunchAgents/homebrew.mxcl.beszel-agent.plist"),
                loadState: .notLoaded, overrideState: .unset))

        #expect(verdict.isDisagreement == false)
        #expect(verdict.axisValue == "Enabled")
    }

    @Test("Given an unrecognised disposition, the verdict is dispositionUnknown and warns nobody")
    func unrecognisedDispositionDoesNotWarn() throws {
        // Derived from the real capture: the beszel record's Disposition alone replaced, so the
        // record stays a `legacy agent` and therefore stays joinable.
        let text = try fixture("btm-dumpbtm.txt").replacingOccurrences(
            of: "Disposition: [enabled, allowed, notified] (0xb)\n"
                + "           Identifier: 8.homebrew.mxcl.beszel-agent",
            with: "Disposition: [quarantined, allowed, notified] (0x99)\n"
                + "           Identifier: 8.homebrew.mxcl.beszel-agent")
        let state = BackgroundItemState.indexed(
            BackgroundItemIndex(try #require(BTMParser.parse(text))))

        let verdict = state.verdict(
            for: job(
                label: "homebrew.mxcl.beszel-agent",
                plistURL: URL(
                    filePath: "/Users/art/Library/LaunchAgents/homebrew.mxcl.beszel-agent.plist")))

        guard case .dispositionUnknown(let match) = verdict else {
            Issue.record("expected dispositionUnknown, got \(verdict)")
            return
        }
        #expect(match.item.disposition == .unrecognized("quarantined"))
        #expect(verdict.isDisagreement == false)
        #expect(verdict.axisValue == "Unknown")
    }

    @Test("Given a domain launchd could not enumerate, a disabled record still reports the clash")
    func unknownLoadStateStillDisagrees() throws {
        let state = try indexed("btm-dumpbtm-disagreement.txt")

        let verdict = state.verdict(
            for: job(
                label: "homebrew.mxcl.beszel-agent",
                plistURL: URL(
                    filePath: "/Users/art/Library/LaunchAgents/homebrew.mxcl.beszel-agent.plist"),
                loadState: .unknown))

        guard case .disagrees(_, let kind) = verdict else {
            Issue.record("expected a disagreement, got \(verdict)")
            return
        }
        #expect(kind == .disabledInBTMAndNotLoaded)
    }
}

private struct StubSFLTool: SFLToolRunning {
    let outcome: SFLToolOutcome

    func dumpBTM() async -> SFLToolOutcome { outcome }
}

@Suite("sfltool store")
struct BTMStore {
    @Test("Given a successful dump, the store indexes it")
    func indexesASuccessfulDump() async throws {
        let store = BackgroundItemStore(
            tool: StubSFLTool(outcome: .output(try fixture("btm-dumpbtm.txt"))))

        guard case .indexed(let index) = await store.load() else {
            Issue.record("expected an index")
            return
        }
        #expect(index.snapshot.items.count == 75)
    }

    @Test("Given a dump that parses to nothing, the store reports parsedNothing not an empty index")
    func parsedNothingIsNotAnEmptyList() async throws {
        let store = BackgroundItemStore(
            tool: StubSFLTool(outcome: .output(try fixture("btm-dumpbtm-empty.txt"))))

        let state = await store.load()

        guard case .unavailable(let reason) = state else {
            Issue.record("expected unavailable")
            return
        }
        #expect(reason == .parsedNothing)
    }

    @Test("Given a failed command, the store carries sfltool's own message")
    func failureCarriesTheToolsWords() async {
        let store = BackgroundItemStore(
            tool: StubSFLTool(outcome: .failed("sfltool: Operation not permitted")))

        guard case .unavailable(let reason) = await store.load() else {
            Issue.record("expected unavailable")
            return
        }
        #expect(reason == .commandFailed("sfltool: Operation not permitted"))
        #expect(reason.detail == "sfltool: Operation not permitted")
    }

    @Test("Given a timeout, the store reports timedOut with the budget")
    func timeoutIsItsOwnReason() async {
        // The measured hang writes zero bytes to both streams, so the clock is the only
        // discriminator and the deadline is the mechanism, not a fallback.
        let store = BackgroundItemStore(tool: StubSFLTool(outcome: .timedOut(seconds: 20)))

        guard case .unavailable(let reason) = await store.load() else {
            Issue.record("expected unavailable")
            return
        }
        #expect(reason == .timedOut(seconds: 20))
        #expect(reason.headline == "sfltool dumpbtm did not finish within 20s")
    }

    @Test("Given every unavailable reason, the headline never says there are no autostart items")
    func unknownIsNeverRenderedAsEmpty() {
        let reasons: [BTMUnavailableReason] = [
            .notLoaded, .commandFailed("boom"), .timedOut(seconds: 20), .parsedNothing,
        ]

        for reason in reasons {
            let headline = reason.headline.lowercased()
            #expect(headline.contains("no autostart") == false)
            #expect(headline.contains("none") == false)
            #expect(headline.isEmpty == false)
        }
    }
}

@Suite("sfltool invocation")
struct SFLToolInvocation {
    // Exercised through stand-in executables rather than the real `sfltool`: on this machine it
    // alternates between answering in ~2s and hanging with zero bytes on both streams, so a live
    // call in the suite would be a coin toss. The timeout arm is verified against the real binary
    // out of tree.
    @Test("Given a tool that prints and exits 0, the outcome carries its output")
    func successCarriesStdout() async {
        let outcome = await SystemSFLTool(executable: "/bin/echo").dumpBTM()

        guard case .output(let text) = outcome else {
            Issue.record("expected output, got \(outcome)")
            return
        }
        #expect(text.contains("dumpbtm"))
    }

    @Test("Given a tool that exits nonzero, the outcome is a failure not empty output")
    func failureIsNotEmptyOutput() async {
        let outcome = await SystemSFLTool(executable: "/usr/bin/false").dumpBTM()

        guard case .failed = outcome else {
            Issue.record("expected failure, got \(outcome)")
            return
        }
    }
}
