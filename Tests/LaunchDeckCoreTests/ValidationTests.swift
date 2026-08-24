import Foundation
import Testing

@testable import LaunchDeckCore

/// Everything exists and is executable/writable unless explicitly listed otherwise.
struct StubProbe: FileProbing {
    var missing: Set<String> = []
    var nonExecutable: Set<String> = []
    var notDirectories: Set<String> = []
    var readOnly: Set<String> = []

    func exists(_ path: String) -> Bool { !missing.contains(path) }
    func isExecutableFile(_ path: String) -> Bool {
        !missing.contains(path) && !nonExecutable.contains(path)
    }
    func isDirectory(_ path: String) -> Bool {
        !missing.contains(path) && !notDirectories.contains(path)
    }
    func isWritable(_ path: String) -> Bool { !readOnly.contains(path) }
}

private func minimalPlist(_ overrides: [String: Any] = [:]) -> [String: Any] {
    var plist: [String: Any] = [
        "Label": "com.art.job",
        "ProgramArguments": ["/usr/local/bin/job.sh"],
        "StartInterval": 1800,
        "EnvironmentVariables": ["PATH": "/usr/bin:/bin"],
    ]
    for (key, value) in overrides { plist[key] = value }
    return plist
}

private func errors(_ issues: [ValidationIssue]) -> [ValidationIssue] {
    issues.filter { $0.severity == .error }
}

@Suite("plist syntax")
struct PlistSyntax {
    @Test("Given the real slack-triage agent, it parses to a dictionary")
    func parsesRealFixture() throws {
        let url = try #require(
            Bundle.module.url(forResource: "Fixtures/valid-agent", withExtension: "plist"))
        let text = try String(contentsOf: url, encoding: .utf8)

        guard case .success(let plist) = PlistValidator.parse(text) else {
            Issue.record("expected the fixture to parse")
            return
        }

        #expect(plist["Label"] as? String == "com.art.slack-triage")
    }

    @Test("Given malformed XML, it reports a parse error rather than crashing")
    func malformedXML() {
        let result = PlistValidator.parse("<plist><dict><key>Label</key></plist")

        guard case .failure(let issue) = result else {
            Issue.record("expected a parse failure")
            return
        }
        #expect(issue.severity == .error)
    }

    @Test("Given a valid plist whose root is an array, it is rejected")
    func nonDictionaryRoot() {
        let text = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><array><string>a</string></array></plist>
        """

        guard case .failure(let issue) = PlistValidator.parse(text) else {
            Issue.record("expected a root-type failure")
            return
        }
        #expect(issue.message.contains("dictionary"))
    }
}

@Suite("program validation")
struct ProgramValidation {
    @Test("Given neither Program nor ProgramArguments, it is an error")
    func noProgram() {
        var plist = minimalPlist()
        plist["ProgramArguments"] = nil

        let issues = errors(PlistValidator.validate(plist, probe: StubProbe()))

        #expect(issues.contains { $0.key == "ProgramArguments" })
    }

    @Test("Given a relative argv[0], it is an error — launchd has no PATH and cwd is /")
    func relativeExecutable() {
        let plist = minimalPlist(["ProgramArguments": ["job.sh"]])

        let issues = errors(PlistValidator.validate(plist, probe: StubProbe()))

        #expect(issues.contains { $0.message.contains("relative path") })
    }

    @Test("Given an argv[0] that does not exist, it is an error")
    func missingExecutable() {
        let probe = StubProbe(missing: ["/usr/local/bin/job.sh"])

        let issues = errors(PlistValidator.validate(minimalPlist(), probe: probe))

        #expect(issues.contains { $0.message.contains("does not exist") })
    }

    @Test("Given an argv[0] that is not chmod +x, it is an error")
    func nonExecutable() {
        let probe = StubProbe(nonExecutable: ["/usr/local/bin/job.sh"])

        let issues = errors(PlistValidator.validate(minimalPlist(), probe: probe))

        #expect(issues.contains { $0.message.contains("not executable") })
    }

    @Test("Given both Program and ProgramArguments, it warns about the argv-only semantics")
    func bothProgramForms() {
        let plist = minimalPlist(["Program": "/usr/local/bin/job.sh"])

        let issues = PlistValidator.validate(plist, probe: StubProbe())

        #expect(issues.contains { $0.key == "Program" && $0.severity == .warning })
    }
}

@Suite("log path validation")
struct LogPathValidation {
    @Test("Given a StandardOutPath whose parent is missing, it is an error — launchd is silent")
    func missingLogDirectory() {
        let plist = minimalPlist(["StandardOutPath": "/Users/art/NoSuchDir/job.log"])
        let probe = StubProbe(missing: ["/Users/art/NoSuchDir"])

        let issues = errors(PlistValidator.validate(plist, probe: probe))

        #expect(issues.contains { $0.key == "StandardOutPath" })
        #expect(issues.contains { $0.message.contains("silently") })
    }

    @Test("Given a read-only log directory, it is an error")
    func unwritableLogDirectory() {
        let plist = minimalPlist(["StandardErrorPath": "/var/locked/job.log"])
        let probe = StubProbe(readOnly: ["/var/locked", "/var/locked/job.log"])

        let issues = errors(PlistValidator.validate(plist, probe: probe))

        #expect(issues.contains { $0.key == "StandardErrorPath" })
    }

    @Test("Given a writable existing log directory, it raises nothing")
    func goodLogPath() {
        let plist = minimalPlist(["StandardOutPath": "/Users/art/Library/Logs/job.log"])

        let issues = errors(PlistValidator.validate(plist, probe: StubProbe()))

        #expect(issues.isEmpty)
    }

    @Test("Given a WorkingDirectory that is not a directory, it is an error")
    func badWorkingDirectory() {
        let plist = minimalPlist(["WorkingDirectory": "/Users/art/gone"])
        let probe = StubProbe(notDirectories: ["/Users/art/gone"])

        let issues = errors(PlistValidator.validate(plist, probe: probe))

        #expect(issues.contains { $0.key == "WorkingDirectory" })
    }
}

@Suite("schedule validation")
struct ScheduleValidation {
    @Test("Given both StartInterval and StartCalendarInterval, it warns that both fire")
    func bothSchedules() {
        let plist = minimalPlist(["StartCalendarInterval": ["Minute": 23]])

        let issues = PlistValidator.validate(plist, probe: StubProbe())

        #expect(issues.contains { $0.key == "StartInterval" && $0.severity == .warning })
    }

    @Test("Given a calendar field out of range, it is an error")
    func outOfRangeCalendarField() {
        var plist = minimalPlist(["StartCalendarInterval": ["Hour": 25]])
        plist["StartInterval"] = nil

        let issues = errors(PlistValidator.validate(plist, probe: StubProbe()))

        #expect(issues.contains { $0.message.contains("Hour = 25") })
    }

    @Test("Given an array of calendar dictionaries, it accepts the shape")
    func calendarArrayShape() {
        var plist = minimalPlist([
            "StartCalendarInterval": [["Hour": 9, "Minute": 0], ["Hour": 17, "Minute": 0]]
        ])
        plist["StartInterval"] = nil

        let issues = errors(PlistValidator.validate(plist, probe: StubProbe()))

        #expect(issues.isEmpty)
    }

    @Test("Given a calendar value that is a string, it is an error")
    func calendarWrongValueType() {
        var plist = minimalPlist(["StartCalendarInterval": ["Minute": "23"]])
        plist["StartInterval"] = nil

        let issues = errors(PlistValidator.validate(plist, probe: StubProbe()))

        #expect(issues.contains { $0.message.contains("Minute must be an integer") })
    }

    @Test("Given no start condition at all, it warns that the job never runs")
    func noStartCondition() {
        var plist = minimalPlist()
        plist["StartInterval"] = nil

        let issues = PlistValidator.validate(plist, probe: StubProbe())

        #expect(issues.contains { $0.message.contains("never runs") })
    }

    @Test("Given RunAtLoad alone, it is a sufficient start condition")
    func runAtLoadIsEnough() {
        var plist = minimalPlist(["RunAtLoad": true])
        plist["StartInterval"] = nil

        let issues = PlistValidator.validate(plist, probe: StubProbe())

        #expect(issues.contains { $0.message.contains("never runs") } == false)
    }
}

@Suite("label and environment validation")
struct LabelAndEnvironment {
    @Test("Given a Label that disagrees with the filename stem, it warns")
    func labelMismatch() {
        let issues = PlistValidator.validate(
            minimalPlist(), expectedLabel: "com.art.different", probe: StubProbe())

        #expect(issues.contains { $0.key == "Label" && $0.severity == .warning })
    }

    @Test("Given a matching Label, it raises no Label issue")
    func labelMatch() {
        let issues = PlistValidator.validate(
            minimalPlist(), expectedLabel: "com.art.job", probe: StubProbe())

        #expect(issues.contains { $0.key == "Label" } == false)
    }

    @Test("Given the legacy Disabled key, it warns that the override database wins")
    func legacyDisabledKey() {
        let issues = PlistValidator.validate(
            minimalPlist(["Disabled": true]), probe: StubProbe())

        #expect(issues.contains { $0.key == "Disabled" })
    }

    @Test("Given no EnvironmentVariables, it warns about launchd's minimal PATH")
    func noEnvironment() {
        var plist = minimalPlist()
        plist["EnvironmentVariables"] = nil

        let issues = PlistValidator.validate(plist, probe: StubProbe())

        #expect(issues.contains { $0.message.contains("/usr/bin:/bin:/usr/sbin:/sbin") })
    }

    @Test("Given a fully correct agent, it produces no errors")
    func cleanPlist() {
        let issues = errors(
            PlistValidator.validate(
                minimalPlist(["StandardOutPath": "/Users/art/Library/Logs/job.log"]),
                expectedLabel: "com.art.job", probe: StubProbe()))

        #expect(issues.isEmpty)
    }
}

@Suite("log sources")
struct LogSourceDerivation {
    @Test("Given stdout and stderr pointing at the same file, it yields one source not two")
    func deduplicatesSharedLogFile() {
        let plist: [String: Any] = [
            "StandardOutPath": "/Users/art/Library/Logs/job.log",
            "StandardErrorPath": "/Users/art/Library/Logs/job.log",
        ]

        #expect(LogSource.fileSources(from: plist).count == 1)
    }

    @Test("Given distinct stdout and stderr paths, it yields both")
    func distinctPaths() {
        let plist: [String: Any] = [
            "StandardOutPath": "/tmp/out.log",
            "StandardErrorPath": "/tmp/err.log",
        ]

        #expect(LogSource.fileSources(from: plist).count == 2)
    }

    @Test("Given a file source, it tails with -F so rotation and late creation are handled")
    func tailUsesCapitalF() {
        let (executable, arguments) = LogSource.file(URL(filePath: "/tmp/a.log")).command

        #expect(executable == "/usr/bin/tail")
        #expect(arguments.contains("-F"))
        #expect(arguments.contains("-f") == false)
    }

    @Test("Given the unified log source, it filters launchd's own commentary for the label")
    func unifiedLogPredicate() {
        let (executable, arguments) = LogSource.unifiedLog(label: "com.art.job").command

        #expect(executable == "/usr/bin/log")
        #expect(arguments.contains { $0.contains("com.art.job") })
    }
}
