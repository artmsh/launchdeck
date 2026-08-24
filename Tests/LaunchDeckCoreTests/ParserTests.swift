import Foundation
import Testing

@testable import LaunchDeckCore

private func fixture(_ name: String) throws -> String {
    let url = try #require(
        Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil),
        "missing fixture \(name)")
    return try String(contentsOf: url, encoding: .utf8)
}

@Suite("launchctl list parsing")
struct ListParsing {
    @Test("Given real `launchctl list` output, it skips the header and keeps every job")
    func parsesFixture() throws {
        let entries = LaunchctlParser.parseList(try fixture("list-gui.txt"))

        #expect(entries.count > 400)
        #expect(entries.contains { $0.label == "Label" } == false)
    }

    @Test("Given a running job, it reports the pid")
    func runningJob() {
        let entries = LaunchctlParser.parseList("PID\tStatus\tLabel\n51335\t0\tcom.art.triage")

        #expect(entries.count == 1)
        #expect(entries[0].pid == 51335)
        #expect(entries[0].lastExitStatus == 0)
    }

    @Test("Given a loaded but idle job, it reports a nil pid rather than dropping the row")
    func idleJob() {
        let entries = LaunchctlParser.parseList("PID\tStatus\tLabel\n-\t0\tcom.art.idle")

        #expect(entries.count == 1)
        #expect(entries[0].pid == nil)
        #expect(entries[0].lastExitStatus == 0)
    }

    @Test("Given a job that has never run, it reports a nil exit status")
    func neverRun() {
        let entries = LaunchctlParser.parseList("PID\tStatus\tLabel\n-\t-\tcom.art.fresh")

        #expect(entries[0].pid == nil)
        #expect(entries[0].lastExitStatus == nil)
    }

    @Test("Given a negative exit status, it preserves the sign")
    func signalExit() {
        let entries = LaunchctlParser.parseList("PID\tStatus\tLabel\n22686\t-9\tcom.apple.progressd")

        #expect(entries[0].lastExitStatus == -9)
    }
}

@Suite("launchctl print services parsing")
struct PrintServicesParsing {
    @Test("Given the real system services block, it parses every row")
    func parsesFixture() throws {
        let entries = LaunchctlParser.parsePrintServices(try fixture("print-system-services.txt"))

        #expect(entries.count > 400)
        #expect(entries.contains { $0.label == "com.apple.fseventsd" })
    }

    @Test("Given a pid of 0, it reports nil — 0 means not executing in this block, not pid 0")
    func zeroPidIsNotRunning() {
        let block = "\tservices = {\n\t\t       0      - \tcom.apple.lskdd\n\t}"
        let entries = LaunchctlParser.parsePrintServices(block)

        #expect(entries.count == 1)
        #expect(entries[0].pid == nil)
    }

    @Test("Given a parenthesised status such as (pe), it keeps the row with a nil status")
    func parenthesisedStatus() {
        let block = "\tservices = {\n\t\t   24705   (pe) \tcom.apple.ReportSystemMemory\n\t}"
        let entries = LaunchctlParser.parsePrintServices(block)

        #expect(entries.count == 1)
        #expect(entries[0].pid == 24705)
        #expect(entries[0].lastExitStatus == nil)
    }

    @Test("Given content outside the services block, it is ignored")
    func ignoresSurroundingOutput() {
        let output = """
        system = {
        \ttype = system
        \tactive count = 1052
        \tservices = {
        \t\t     411      - \tcom.apple.runningboardd
        \t}
        \tendpoints = {
        \t\t     999      - \tcom.apple.not-a-service
        \t}
        """
        let entries = LaunchctlParser.parsePrintServices(output)

        #expect(entries.count == 1)
        #expect(entries[0].label == "com.apple.runningboardd")
    }
}

@Suite("override database parsing")
struct DisabledParsing {
    @Test("Given real print-disabled output, it reads both verdicts")
    func parsesFixture() throws {
        let overrides = LaunchctlParser.parseDisabled(try fixture("print-disabled-gui.txt"))

        #expect(overrides["com.art.slack-triage"] == .enabled)
        #expect(overrides["com.apple.FolderActionsDispatcher"] == .disabled)
    }

    @Test("Given a label absent from the output, it is unset rather than enabled")
    func absentIsUnset() throws {
        let overrides = LaunchctlParser.parseDisabled(try fixture("print-disabled-gui.txt"))

        #expect(overrides["com.example.never.seen"] == nil)
    }

    @Test("Given the quoted-label format, it strips the quotes")
    func stripsQuotes() {
        let overrides = LaunchctlParser.parseDisabled("\t\t\"com.art.job\" => disabled")

        #expect(overrides["com.art.job"] == .disabled)
    }

    @Test("Given the wrapper lines, it emits no spurious entries")
    func ignoresWrapper() {
        let output = "\n\tdisabled services = {\n\t\t\"a.b\" => enabled\n\t}\n"
        let overrides = LaunchctlParser.parseDisabled(output)

        #expect(overrides.count == 1)
    }
}
