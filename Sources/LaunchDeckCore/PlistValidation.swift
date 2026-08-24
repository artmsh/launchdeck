import Foundation

public struct ValidationIssue: Hashable, Sendable, Identifiable, Error {
    public enum Severity: Int, Comparable, Sendable {
        case warning = 0
        case error = 1
        public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
    }

    public let severity: Severity
    public let key: String?
    public let message: String

    public var id: String { "\(severity.rawValue)|\(key ?? "")|\(message)" }

    public init(severity: Severity, key: String? = nil, message: String) {
        self.severity = severity
        self.key = key
        self.message = message
    }
}

/// What the filesystem checks need. Injected so validation stays testable without touching disk.
public protocol FileProbing: Sendable {
    func exists(_ path: String) -> Bool
    func isExecutableFile(_ path: String) -> Bool
    func isDirectory(_ path: String) -> Bool
    func isWritable(_ path: String) -> Bool
}

public struct RealFileProbe: FileProbing {
    public init() {}
    public func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    public func isExecutableFile(_ path: String) -> Bool {
        FileManager.default.isExecutableFile(atPath: path)
    }
    public func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        let found = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        return found && isDir.boolValue
    }
    public func isWritable(_ path: String) -> Bool {
        FileManager.default.isWritableFile(atPath: path)
    }
}

public enum PlistValidator {
    /// Syntax check. Returns the parsed dictionary, or the parse error as a single issue.
    public static func parse(_ text: String) -> Result<[String: Any], ValidationIssue> {
        guard let data = text.data(using: .utf8) else {
            return .failure(
                ValidationIssue(severity: .error, message: "File is not valid UTF-8."))
        }
        do {
            let object = try PropertyListSerialization.propertyList(
                from: data, options: [], format: nil)
            guard let dict = object as? [String: Any] else {
                return .failure(
                    ValidationIssue(
                        severity: .error,
                        message: "Root element must be a dictionary, not \(type(of: object))."))
            }
            return .success(dict)
        } catch {
            return .failure(
                ValidationIssue(
                    severity: .error,
                    message: "Malformed property list: \(error.localizedDescription)"))
        }
    }

    /// Semantic checks, on top of a successful parse. `expectedLabel` is the plist's filename
    /// stem when the file is on disk.
    public static func validate(
        _ plist: [String: Any],
        expectedLabel: String? = nil,
        probe: FileProbing = RealFileProbe()
    ) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []

        // Label
        guard let label = plist["Label"] as? String, !label.isEmpty else {
            issues.append(
                ValidationIssue(
                    severity: .error, key: "Label",
                    message: "Label is required and must be a non-empty string."))
            return issues + programIssues(plist, probe: probe) + pathIssues(plist, probe: probe)
                + scheduleIssues(plist) + environmentIssues(plist)
        }
        if let expected = expectedLabel, expected != label {
            issues.append(
                ValidationIssue(
                    severity: .warning, key: "Label",
                    message:
                        "Label \"\(label)\" does not match the filename stem \"\(expected)\". "
                        + "launchctl targets the Label; the mismatch makes the file hard to find."
                ))
        }

        if plist["Disabled"] != nil {
            issues.append(
                ValidationIssue(
                    severity: .warning, key: "Disabled",
                    message:
                        "The Disabled key is legacy and is not the source of truth. Use "
                        + "launchctl enable/disable, which writes the override database."))
        }

        return issues + programIssues(plist, probe: probe) + pathIssues(plist, probe: probe)
            + scheduleIssues(plist) + environmentIssues(plist)
    }

    private static func programIssues(_ plist: [String: Any], probe: FileProbing)
        -> [ValidationIssue]
    {
        var issues: [ValidationIssue] = []
        let program = plist["Program"] as? String
        let argv = plist["ProgramArguments"] as? [String]

        if program == nil && (argv == nil || argv!.isEmpty) {
            issues.append(
                ValidationIssue(
                    severity: .error, key: "ProgramArguments",
                    message: "Exactly one of Program or ProgramArguments is required."))
            return issues
        }
        if program != nil && argv != nil {
            issues.append(
                ValidationIssue(
                    severity: .warning, key: "Program",
                    message:
                        "Both Program and ProgramArguments are set. launchd executes Program "
                        + "and treats ProgramArguments purely as argv."))
        }

        guard let executable = program ?? argv?.first else { return issues }
        if !executable.hasPrefix("/") {
            issues.append(
                ValidationIssue(
                    severity: .error, key: program != nil ? "Program" : "ProgramArguments",
                    message:
                        "\"\(executable)\" is a relative path. launchd runs jobs with a working "
                        + "directory of / and no shell PATH, so it will never resolve."))
        } else if !probe.exists(executable) {
            issues.append(
                ValidationIssue(
                    severity: .error, key: program != nil ? "Program" : "ProgramArguments",
                    message: "\(executable) does not exist."))
        } else if !probe.isExecutableFile(executable) {
            issues.append(
                ValidationIssue(
                    severity: .error, key: program != nil ? "Program" : "ProgramArguments",
                    message: "\(executable) is not executable (chmod +x)."))
        }
        return issues
    }

    /// The silent-failure check: launchd does not create parent directories for its log
    /// paths, and does not report the failure anywhere the user will look.
    private static func pathIssues(_ plist: [String: Any], probe: FileProbing)
        -> [ValidationIssue]
    {
        var issues: [ValidationIssue] = []
        for key in ["StandardOutPath", "StandardErrorPath"] {
            guard let path = plist[key] as? String, !path.isEmpty else { continue }
            if !path.hasPrefix("/") {
                issues.append(
                    ValidationIssue(
                        severity: .error, key: key,
                        message: "\(path) is relative; launchd resolves it against /."))
                continue
            }
            let parent = (path as NSString).deletingLastPathComponent
            if !probe.isDirectory(parent) {
                issues.append(
                    ValidationIssue(
                        severity: .error, key: key,
                        message:
                            "Directory \(parent) does not exist. launchd will not create it and "
                            + "discards the output silently."))
            } else if !probe.isWritable(parent) && !probe.isWritable(path) {
                issues.append(
                    ValidationIssue(
                        severity: .error, key: key,
                        message: "\(parent) is not writable; output is discarded silently."))
            }
        }
        if let wd = plist["WorkingDirectory"] as? String, !wd.isEmpty, !probe.isDirectory(wd) {
            issues.append(
                ValidationIssue(
                    severity: .error, key: "WorkingDirectory",
                    message: "\(wd) is not an existing directory; the job will fail to spawn."))
        }
        return issues
    }

    private static func scheduleIssues(_ plist: [String: Any]) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        let hasInterval = plist["StartInterval"] != nil
        let calendar = plist["StartCalendarInterval"]

        if hasInterval && calendar != nil {
            issues.append(
                ValidationIssue(
                    severity: .warning, key: "StartInterval",
                    message:
                        "StartInterval and StartCalendarInterval are both set. Both fire, which "
                        + "is almost never intended."))
        }
        if let interval = plist["StartInterval"] {
            if !(interval is Int) {
                issues.append(
                    ValidationIssue(
                        severity: .error, key: "StartInterval",
                        message: "StartInterval must be an integer number of seconds."))
            } else if let seconds = interval as? Int, seconds < 10 {
                issues.append(
                    ValidationIssue(
                        severity: .warning, key: "StartInterval",
                        message: "\(seconds)s is aggressive; launchd throttles respawns at 10s."))
            }
        }
        if let calendar {
            let dicts: [[String: Any]]
            if let one = calendar as? [String: Any] {
                dicts = [one]
            } else if let many = calendar as? [[String: Any]] {
                dicts = many
            } else {
                issues.append(
                    ValidationIssue(
                        severity: .error, key: "StartCalendarInterval",
                        message:
                            "StartCalendarInterval must be a dictionary or an array of "
                            + "dictionaries."))
                dicts = []
            }
            let ranges: [String: ClosedRange<Int>] = [
                "Minute": 0...59, "Hour": 0...23, "Day": 1...31,
                "Weekday": 0...7, "Month": 1...12,
            ]
            for dict in dicts {
                for (key, value) in dict {
                    guard let range = ranges[key] else {
                        issues.append(
                            ValidationIssue(
                                severity: .warning, key: "StartCalendarInterval",
                                message: "Unknown calendar key \"\(key)\"; launchd ignores it."))
                        continue
                    }
                    guard let number = value as? Int else {
                        issues.append(
                            ValidationIssue(
                                severity: .error, key: "StartCalendarInterval",
                                message: "\(key) must be an integer."))
                        continue
                    }
                    if !range.contains(number) {
                        issues.append(
                            ValidationIssue(
                                severity: .error, key: "StartCalendarInterval",
                                message:
                                    "\(key) = \(number) is outside \(range.lowerBound)–"
                                    + "\(range.upperBound)."))
                    }
                }
            }
        }

        if plist["KeepAlive"] == nil && !hasInterval && calendar == nil
            && plist["WatchPaths"] == nil && plist["QueueDirectories"] == nil
            && plist["StartOnMount"] == nil && plist["Sockets"] == nil
            && (plist["RunAtLoad"] as? Bool) != true
        {
            issues.append(
                ValidationIssue(
                    severity: .warning, key: nil,
                    message:
                        "No start condition: without RunAtLoad, KeepAlive, StartInterval, "
                        + "StartCalendarInterval, WatchPaths or Sockets the job never runs."))
        }
        return issues
    }

    private static func environmentIssues(_ plist: [String: Any]) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        if let env = plist["EnvironmentVariables"] {
            guard let dict = env as? [String: String] else {
                issues.append(
                    ValidationIssue(
                        severity: .error, key: "EnvironmentVariables",
                        message: "EnvironmentVariables must be a dictionary of strings."))
                return issues
            }
            if dict["PATH"] == nil {
                issues.append(
                    ValidationIssue(
                        severity: .warning, key: "EnvironmentVariables",
                        message:
                            "No PATH set. launchd supplies only /usr/bin:/bin:/usr/sbin:/sbin, "
                            + "so Homebrew and ~/.local/bin tools will not be found."))
            }
        } else {
            issues.append(
                ValidationIssue(
                    severity: .warning, key: "EnvironmentVariables",
                    message:
                        "No EnvironmentVariables. launchd supplies only "
                        + "/usr/bin:/bin:/usr/sbin:/sbin as PATH — not your shell's."))
        }
        return issues
    }
}
