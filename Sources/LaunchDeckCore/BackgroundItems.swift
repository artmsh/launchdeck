import Foundation

// MARK: - Model

/// The kind field `sfltool` prints as e.g. `legacy agent (0x10008)`.
///
/// The words are parsed; the hex mask is kept verbatim and never interpreted — its bit meanings
/// are undocumented, and a mask we guessed at would be a confident wrong answer.
public enum BackgroundItemKind: Hashable, Sendable {
    case legacyAgent
    case legacyDaemon
    case agent
    case daemon
    case app
    case loginItem
    /// A grouping row, not a startup item: it names the developer its children belong to.
    case developer
    case quicklook
    case spotlight
    case dockTile
    /// Anything a future macOS prints. Listed, never dropped.
    case other(String)

    /// The kinds that can correspond to a launchd job LaunchDeck lists.
    public var isLaunchdBacked: Bool {
        switch self {
        case .legacyAgent, .legacyDaemon, .agent, .daemon: return true
        default: return false
        }
    }

    /// Round-trips `sfltool`'s own words, so `.other` displays what the tool said rather than a
    /// placeholder.
    public var displayName: String {
        switch self {
        case .legacyAgent: return "legacy agent"
        case .legacyDaemon: return "legacy daemon"
        case .agent: return "agent"
        case .daemon: return "daemon"
        case .app: return "app"
        case .loginItem: return "login item"
        case .developer: return "developer"
        case .quicklook: return "quicklook"
        case .spotlight: return "spotlight"
        case .dockTile: return "dock tile"
        case .other(let words): return words
        }
    }
}

/// The leading word of `Disposition: [enabled, allowed, notified] (0xb)`.
///
/// Anything else is `.unrecognized` — a record we still list, whose enablement we refuse to guess.
public enum BackgroundItemDisposition: Hashable, Sendable {
    case enabled
    case disabled
    case unrecognized(String)

    public var isKnown: Bool {
        if case .unrecognized = self { return false }
        return true
    }
}

public struct BackgroundItem: Identifiable, Hashable, Sendable {
    public let uuid: String
    /// The `#7:` ordinal, for stable display order within its section.
    public let index: Int
    /// nil when the section header's UID token did not fit `uid_t` (`-2` never does).
    public let sectionUID: uid_t?
    public let name: String?
    public let developerName: String?
    public let teamIdentifier: String?
    public let bundleIdentifier: String?
    public let kind: BackgroundItemKind
    public let typeRaw: String
    public let flagsRaw: String
    public let dispositionRaw: String
    public let disposition: BackgroundItemDisposition
    public let identifier: String
    public let urlRaw: String?
    public let executablePath: String?
    public let generation: Int?
    public let parentIdentifier: String?
    public let embeddedIdentifiers: [String]
    /// Every field we did not model, key -> value, verbatim. A future macOS field survives into
    /// the detail view without a parser change, and no allowlist can silently drop one.
    public let otherFields: [String: String]

    public var id: String { uuid }

    public init(
        uuid: String,
        index: Int,
        sectionUID: uid_t?,
        name: String?,
        developerName: String?,
        teamIdentifier: String?,
        bundleIdentifier: String?,
        kind: BackgroundItemKind,
        typeRaw: String,
        flagsRaw: String,
        dispositionRaw: String,
        disposition: BackgroundItemDisposition,
        identifier: String,
        urlRaw: String?,
        executablePath: String?,
        generation: Int?,
        parentIdentifier: String?,
        embeddedIdentifiers: [String],
        otherFields: [String: String]
    ) {
        self.uuid = uuid
        self.index = index
        self.sectionUID = sectionUID
        self.name = name
        self.developerName = developerName
        self.teamIdentifier = teamIdentifier
        self.bundleIdentifier = bundleIdentifier
        self.kind = kind
        self.typeRaw = typeRaw
        self.flagsRaw = flagsRaw
        self.dispositionRaw = dispositionRaw
        self.disposition = disposition
        self.identifier = identifier
        self.urlRaw = urlRaw
        self.executablePath = executablePath
        self.generation = generation
        self.parentIdentifier = parentIdentifier
        self.embeddedIdentifiers = embeddedIdentifiers
        self.otherFields = otherFields
    }

    /// The launchd label this record claims, or nil when the `<bits>.` prefix is absent.
    /// Never a guess: no prefix -> no label -> no join by label.
    public var strippedLabel: String? { BTMParser.stripTypePrefix(identifier) }

    /// The absolute plist this record points at, or nil. `SMAppService` items carry a *relative*
    /// in-bundle path (`Contents/Library/LaunchAgents/…`) and grouping rows carry `(null)`; both
    /// correctly yield nil rather than a path we would have had to invent a bundle root for.
    public var absolutePlistURL: URL? {
        guard let urlRaw, urlRaw.hasPrefix("file://"),
            let url = URL(string: urlRaw), url.pathExtension == "plist"
        else { return nil }
        return url
    }

    /// True for the `SMAppService` records whose definition lives inside an app bundle. Those are
    /// the ones LaunchDeck can list but can never show or edit.
    public var hasBundleRelativeURL: Bool {
        guard let urlRaw else { return false }
        return !urlRaw.hasPrefix("/") && !urlRaw.contains("://")
    }
}

public struct BackgroundItemSection: Hashable, Sendable {
    public let uid: uid_t?
    /// `-2`, `0`, `501` verbatim. Kept because `-2` does not fit `uid_t` and the section must
    /// still be nameable.
    public let uidRaw: String
    public let containerUUID: String?
    public let serviceManagementMigrated: Bool?
    public let launchServicesRegistered: Bool?
    public let items: [BackgroundItem]

    public init(
        uid: uid_t?,
        uidRaw: String,
        containerUUID: String?,
        serviceManagementMigrated: Bool?,
        launchServicesRegistered: Bool?,
        items: [BackgroundItem]
    ) {
        self.uid = uid
        self.uidRaw = uidRaw
        self.containerUUID = containerUUID
        self.serviceManagementMigrated = serviceManagementMigrated
        self.launchServicesRegistered = launchServicesRegistered
        self.items = items
    }
}

public struct BTMSnapshot: Hashable, Sendable {
    public let sections: [BackgroundItemSection]

    public init(sections: [BackgroundItemSection]) {
        self.sections = sections
    }

    public var items: [BackgroundItem] { sections.flatMap(\.items) }
}

// MARK: - The unknown carrier

public enum BTMUnavailableReason: Hashable, Sendable {
    /// Never attempted this session.
    case notLoaded
    /// Nonzero exit; `sfltool`'s own message, verbatim.
    case commandFailed(String)
    case timedOut(seconds: Int)
    /// Exit 0 but zero records — the format moved.
    case parsedNothing

    public var headline: String {
        switch self {
        case .notLoaded: return "Not loaded yet"
        case .commandFailed: return "sfltool dumpbtm failed"
        case .timedOut(let seconds): return "sfltool dumpbtm did not finish within \(seconds)s"
        case .parsedNothing: return "sfltool dumpbtm produced no recognisable records"
        }
    }

    /// `sfltool`'s own words when it had any. A timeout has none by construction: the measured
    /// hang writes zero bytes to both streams and is distinguishable from a slow success only by
    /// the clock.
    public var detail: String? {
        switch self {
        case .commandFailed(let message): return message.isEmpty ? nil : message
        case .notLoaded, .timedOut, .parsedNothing: return nil
        }
    }
}

/// There is no third case. A snapshot only exists when at least one record parsed, so "read it and
/// there is nothing" is not representable and cannot be rendered as a confident empty list.
public enum BackgroundItemState: Sendable {
    case unavailable(BTMUnavailableReason)
    case indexed(BackgroundItemIndex)
}

// MARK: - The join

public struct BackgroundItemIndex: Sendable {
    public let snapshot: BTMSnapshot
    private let byPlistPath: [String: BackgroundItem]
    private let byLabel: [String: BackgroundItem]

    public init(_ snapshot: BTMSnapshot) {
        self.snapshot = snapshot
        var paths: [String: BackgroundItem] = [:]
        var labels: [String: BackgroundItem] = [:]
        for item in snapshot.items where item.kind.isLaunchdBacked {
            // First wins, so a duplicate claim on the same plist resolves the same way on every
            // run instead of depending on dictionary ordering.
            if let url = item.absolutePlistURL {
                let key = SearchPath.comparablePath(url)
                if paths[key] == nil { paths[key] = item }
            }
            if let label = item.strippedLabel, labels[label] == nil {
                labels[label] = item
            }
        }
        self.byPlistPath = paths
        self.byLabel = labels
    }

    public enum MatchKey: Hashable, Sendable {
        case plistURL
        case identifier
    }

    public struct Match: Hashable, Sendable {
        public let item: BackgroundItem
        public let matchedBy: MatchKey

        public init(item: BackgroundItem, matchedBy: MatchKey) {
            self.item = item
            self.matchedBy = matchedBy
        }
    }

    /// URL first, stripped identifier second. A launchd `Label` and its plist's filename stem
    /// disagree often enough that the fully qualified path has to win when both are available.
    public func match(plistURL: URL?, label: String) -> Match? {
        if let plistURL, let item = byPlistPath[SearchPath.comparablePath(plistURL)] {
            return Match(item: item, matchedBy: .plistURL)
        }
        if let item = byLabel[label] {
            return Match(item: item, matchedBy: .identifier)
        }
        return nil
    }
}

public enum BTMDisagreement: Hashable, Sendable {
    /// launchd holds the definition, BTM says the user turned it off. The job may still show a
    /// pid — BTM gates *starting at login*, not a running process.
    case disabledInBTMButLoaded
    /// Not loaded, and BTM is the missing explanation for why it never came up at login.
    case disabledInBTMAndNotLoaded
}

public enum BTMVerdict: Hashable, Sendable {
    case sourceUnavailable(BTMUnavailableReason)
    /// BTM enumerated fine and simply has no record for this job. ABSENT IS NOT DISABLED AND NOT
    /// ENABLED: almost every Apple daemon is in this state, so rendering it as a warning would
    /// drown the real signal.
    case noRecord
    case agrees(BackgroundItemIndex.Match)
    case disagrees(BackgroundItemIndex.Match, BTMDisagreement)
    /// Matched, but the disposition word was neither `enabled` nor `disabled`.
    case dispositionUnknown(BackgroundItemIndex.Match)

    public var isDisagreement: Bool {
        if case .disagrees = self { return true }
        return false
    }

    /// The word the fourth axis shows. `.noRecord` is deliberately not "Enabled".
    public var axisValue: String {
        switch self {
        case .agrees: return "Enabled"
        case .disagrees: return "Disabled"
        case .dispositionUnknown, .sourceUnavailable: return "Unknown"
        case .noRecord: return "Not listed"
        }
    }
}

extension BackgroundItemState {
    /// Pure. The single place the join's verdict is decided; mirrors the role of `Job.health`.
    public func verdict(for job: Job) -> BTMVerdict {
        switch self {
        case .unavailable(let reason):
            return .sourceUnavailable(reason)
        case .indexed(let index):
            guard let match = index.match(plistURL: job.plistURL, label: job.label) else {
                return .noRecord
            }
            switch match.item.disposition {
            case .unrecognized:
                return .dispositionUnknown(match)
            case .enabled:
                // Never `.agrees` on the negative side: BTM `enabled` means "allowed to be
                // registered", not "running", so a not-loaded job is not a contradiction.
                return .agrees(match)
            case .disabled:
                return .disagrees(
                    match,
                    job.loadState.isLoaded
                        ? .disabledInBTMButLoaded : .disabledInBTMAndNotLoaded)
            }
        }
    }
}

// MARK: - The parser

public enum BTMParser {
    /// `nil` when the output yields zero records — either the command failed upstream or the
    /// format moved. Never an empty snapshot, mirroring `JobRepository.index(_:)`.
    public static func parse(_ output: String) -> BTMSnapshot? {
        var sections: [BackgroundItemSection] = []
        var builder: SectionBuilder?
        var record: RecordBuilder?
        var collectingEmbedded = false

        func closeRecord() {
            if let record, let item = record.build(sectionUID: builder?.uid) {
                builder?.items.append(item)
            }
            record = nil
            collectingEmbedded = false
        }

        func closeSection() {
            closeRecord()
            if let builder {
                sections.append(builder.build())
            }
            builder = nil
        }

        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.allSatisfy({ $0 == "=" }) { continue }

            if let header = sectionHeader(line) {
                closeSection()
                builder = SectionBuilder(
                    uidRaw: header.uidRaw, containerUUID: header.containerUUID)
                continue
            }

            // Checked before the field split, because a record opener and an embedded child both
            // look like fields whose key is `#3`.
            if let ordinal = recordOrdinal(line) {
                closeRecord()
                record = RecordBuilder(index: ordinal)
                continue
            }
            if collectingEmbedded, let child = embeddedChild(line) {
                record?.embeddedIdentifiers.append(child)
                continue
            }

            guard let separator = line.firstIndex(of: ":") else { continue }
            let key = String(line[line.startIndex..<separator]).trimmingCharacters(
                in: .whitespaces)
            let value = String(line[line.index(after: separator)...]).trimmingCharacters(
                in: .whitespaces)
            collectingEmbedded = false

            if record != nil {
                if key == "Embedded Item Identifiers" && value.isEmpty {
                    collectingEmbedded = true
                    continue
                }
                record?.assign(key: key, value: value)
            } else {
                builder?.assign(key: key, value: value)
            }
        }
        closeSection()

        // Zero records means we did not understand the output, whatever its exit code said.
        guard sections.contains(where: { !$0.items.isEmpty }) else { return nil }
        return BTMSnapshot(sections: sections)
    }

    /// `8.homebrew.mxcl.beszel-agent` -> `homebrew.mxcl.beszel-agent`. No leading `<digits>.`
    /// yields nil rather than a mangled label, and only the one prefix run is removed so a label
    /// that legitimately contains digits survives intact.
    public static func stripTypePrefix(_ identifier: String) -> String? {
        let digits = identifier.prefix(while: \.isNumber)
        guard !digits.isEmpty else { return nil }
        let rest = identifier.dropFirst(digits.count)
        guard rest.hasPrefix(".") else { return nil }
        let label = String(rest.dropFirst())
        return label.isEmpty ? nil : label
    }

    static func kind(fromTypeField field: String) -> BackgroundItemKind {
        switch typeWords(field) {
        case "legacy agent": return .legacyAgent
        case "legacy daemon": return .legacyDaemon
        case "agent": return .agent
        case "daemon": return .daemon
        case "app": return .app
        case "login item": return .loginItem
        case "developer": return .developer
        case "quicklook": return .quicklook
        case "spotlight": return .spotlight
        case "dock tile": return .dockTile
        case let words: return .other(words)
        }
    }

    /// `legacy agent (0x10008)` -> `legacy agent`. Split at the *last* parenthesis group so a
    /// future type word containing one is not truncated.
    static func typeWords(_ field: String) -> String {
        guard field.hasSuffix(")"), let open = field.lastIndex(of: "(") else {
            return field
        }
        return String(field[field.startIndex..<open]).trimmingCharacters(in: .whitespaces)
    }

    static func disposition(fromField field: String) -> BackgroundItemDisposition {
        switch dispositionWord(field) {
        case "enabled": return .enabled
        case "disabled": return .disabled
        case let word: return .unrecognized(word)
        }
    }

    /// The first word inside `[ … ]`. Nothing is ever derived from the hex mask beside it.
    static func dispositionWord(_ field: String) -> String {
        guard let open = field.firstIndex(of: "["), let close = field.firstIndex(of: "]"),
            open < close
        else { return field }
        let inside = field[field.index(after: open)..<close]
        let first = inside.split(separator: ",", maxSplits: 1).first ?? ""
        return first.trimmingCharacters(in: .whitespaces)
    }

    // MARK: Line shapes

    private static func sectionHeader(_ line: String) -> (uidRaw: String, containerUUID: String?)?
    {
        let prefix = "Records for UID "
        guard line.hasPrefix(prefix) else { return nil }
        let rest = line.dropFirst(prefix.count)
        guard let separator = rest.firstIndex(of: ":") else {
            let token = rest.trimmingCharacters(in: .whitespaces)
            return token.isEmpty ? nil : (token, nil)
        }
        let uidRaw = rest[rest.startIndex..<separator].trimmingCharacters(in: .whitespaces)
        let container = rest[rest.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        guard !uidRaw.isEmpty else { return nil }
        return (uidRaw, container.isEmpty ? nil : container)
    }

    /// End-of-line after the colon is mandatory: that is exactly what keeps
    /// `#1: 16.homebrew.mxcl.tailscale` an embedded child rather than a new record.
    private static func recordOrdinal(_ line: String) -> Int? {
        guard line.hasPrefix("#"), line.hasSuffix(":") else { return nil }
        let digits = line.dropFirst().dropLast()
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber) else { return nil }
        return Int(digits)
    }

    private static func embeddedChild(_ line: String) -> String? {
        guard line.hasPrefix("#"), let separator = line.firstIndex(of: ":") else { return nil }
        let digits = line[line.index(after: line.startIndex)..<separator]
        guard !digits.isEmpty, digits.allSatisfy(\.isNumber) else { return nil }
        let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    /// `(null)` is `sfltool`'s own absent marker; keeping it as a string would put the literal
    /// word on screen as if it were a name.
    private static func optional(_ value: String) -> String? {
        value.isEmpty || value == "(null)" ? nil : value
    }

    // MARK: Builders

    private struct SectionBuilder {
        let uidRaw: String
        let containerUUID: String?
        var serviceManagementMigrated: Bool?
        var launchServicesRegistered: Bool?
        var items: [BackgroundItem] = []

        /// nil for `-2`, which does not fit `uid_t`. The section keeps its raw token and all of
        /// its records: failing to recognise a header must never delete data.
        var uid: uid_t? { uid_t(uidRaw) }

        init(uidRaw: String, containerUUID: String?) {
            self.uidRaw = uidRaw
            self.containerUUID = containerUUID
        }

        mutating func assign(key: String, value: String) {
            switch key {
            case "ServiceManagement migrated": serviceManagementMigrated = flag(value)
            case "LaunchServices registered": launchServicesRegistered = flag(value)
            default: break
            }
        }

        private func flag(_ value: String) -> Bool? {
            switch value {
            case "true": return true
            case "false": return false
            default: return nil
            }
        }

        func build() -> BackgroundItemSection {
            BackgroundItemSection(
                uid: uid, uidRaw: uidRaw, containerUUID: containerUUID,
                serviceManagementMigrated: serviceManagementMigrated,
                launchServicesRegistered: launchServicesRegistered,
                items: items)
        }
    }

    private struct RecordBuilder {
        let index: Int
        var uuid: String?
        var name: String?
        var developerName: String?
        var teamIdentifier: String?
        var bundleIdentifier: String?
        var typeRaw = ""
        var flagsRaw = ""
        var dispositionRaw = ""
        var identifier: String?
        var urlRaw: String?
        var executablePath: String?
        var generation: Int?
        var parentIdentifier: String?
        var embeddedIdentifiers: [String] = []
        var otherFields: [String: String] = [:]

        init(index: Int) {
            self.index = index
        }

        mutating func assign(key: String, value: String) {
            switch key {
            case "UUID": uuid = optional(value)
            case "Name": name = optional(value)
            case "Developer Name": developerName = optional(value)
            case "Team Identifier": teamIdentifier = optional(value)
            case "Bundle Identifier": bundleIdentifier = optional(value)
            case "Type": typeRaw = value
            case "Flags": flagsRaw = value
            case "Disposition": dispositionRaw = value
            case "Identifier": identifier = optional(value)
            case "URL": urlRaw = optional(value)
            case "Executable Path": executablePath = optional(value)
            case "Generation": generation = Int(value)
            case "Parent Identifier": parentIdentifier = optional(value)
            default: otherFields[key] = value
            }
        }

        /// A record missing `UUID` or `Identifier` is skipped rather than fatal, so a dump
        /// truncated mid-record still yields the complete records before it.
        func build(sectionUID: uid_t?) -> BackgroundItem? {
            guard let uuid, let identifier else { return nil }
            return BackgroundItem(
                uuid: uuid, index: index, sectionUID: sectionUID, name: name,
                developerName: developerName, teamIdentifier: teamIdentifier,
                bundleIdentifier: bundleIdentifier,
                kind: BTMParser.kind(fromTypeField: typeRaw), typeRaw: typeRaw,
                flagsRaw: flagsRaw, dispositionRaw: dispositionRaw,
                disposition: BTMParser.disposition(fromField: dispositionRaw),
                identifier: identifier, urlRaw: urlRaw, executablePath: executablePath,
                generation: generation, parentIdentifier: parentIdentifier,
                embeddedIdentifiers: embeddedIdentifiers, otherFields: otherFields)
        }
    }
}

// MARK: - The seam

public enum SFLToolOutcome: Sendable {
    case output(String)
    case failed(String)
    case timedOut(seconds: Int)
}

/// Mirrors `CrontabRunning`: one protocol, one system implementation, fixture text in tests.
public protocol SFLToolRunning: Sendable {
    func dumpBTM() async -> SFLToolOutcome
}

public struct SystemSFLTool: SFLToolRunning {
    private let executable: String
    private let timeout: Duration

    /// The deadline is the mechanism, not a fallback. `sfltool dumpbtm` has been measured on this
    /// machine alternating — with no configuration change between — between returning 1024 lines
    /// in ~2s and hanging indefinitely with zero bytes on *both* streams. A hang that prints
    /// nothing is indistinguishable from a slow success except by the clock.
    public init(executable: String = "/usr/bin/sfltool", timeout: Duration = .seconds(20)) {
        self.executable = executable
        self.timeout = timeout
    }

    public func dumpBTM() async -> SFLToolOutcome {
        let result = await Subprocess.run(
            executable: executable, arguments: ["dumpbtm"], deadline: timeout)
        // The timeout arm is checked first: it is a nonzero exit too, and folding it into
        // `.failed` would report our own deadline as sfltool's verdict.
        if result.exitCode == Subprocess.timeoutExitCode {
            return .timedOut(seconds: Int(timeout.components.seconds))
        }
        guard result.succeeded else { return .failed(result.message) }
        return .output(result.stdout)
    }
}

public struct BackgroundItemStore: Sendable {
    private let tool: any SFLToolRunning

    public init(tool: any SFLToolRunning = SystemSFLTool()) {
        self.tool = tool
    }

    public func load() async -> BackgroundItemState {
        switch await tool.dumpBTM() {
        case .failed(let message):
            return .unavailable(.commandFailed(message))
        case .timedOut(let seconds):
            return .unavailable(.timedOut(seconds: seconds))
        case .output(let text):
            guard let snapshot = BTMParser.parse(text) else {
                return .unavailable(.parsedNothing)
            }
            return .indexed(BackgroundItemIndex(snapshot))
        }
    }
}
