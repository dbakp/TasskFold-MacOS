import XCTest
@testable import TaskfoldCore
@testable import AgentTextModel

/// Phase 11.7: the snippets the Connect sheet offers and the sentences the activity log shows.
final class AgentTextTests: XCTestCase {
    private let path = "/Applications/Taskfold.app/Contents/MacOS/taskfold-mcp"

    func testClaudeCodeSnippetIsTheDocumentedCommand() {
        XCTAssertEqual(AgentSnippet.text(kind: .claudeCode, code: "7Q4-K2M", helperPath: path),
                       "claude mcp add taskfold -- \"/Applications/Taskfold.app/Contents/MacOS/taskfold-mcp\" --connection 7Q4-K2M")
    }

    func testOtherAppGetsThePlainCommand() {
        XCTAssertEqual(AgentSnippet.text(kind: .other, code: "7Q4-K2M", helperPath: path), "\"\(path)\" --connection 7Q4-K2M")
    }

    func testClaudeDesktopSnippetIsAValidJSONEntry() throws {
        let text = AgentSnippet.text(kind: .claudeDesktop, code: "7Q4-K2M", helperPath: path)
        XCTAssertEqual(text, "\"taskfold\": { \"command\": \"\(path)\", \"args\": [\"--connection\", \"7Q4-K2M\"] }")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(("{" + text + "}").utf8)) as? [String: Any])
        let entry = try XCTUnwrap(object["taskfold"] as? [String: Any])
        XCTAssertEqual(entry["command"] as? String, path)
        XCTAssertEqual(entry["args"] as? [String], ["--connection", "7Q4-K2M"])
    }

    func testAPathWithQuotesStaysOneArgument() throws {
        let odd = "/Users/a \"b\"/$HOME/Taskfold.app/Contents/MacOS/taskfold-mcp"
        XCTAssertEqual(AgentSnippet.text(kind: .other, code: "AAA-BBB", helperPath: odd), "\"/Users/a \\\"b\\\"/\\$HOME/Taskfold.app/Contents/MacOS/taskfold-mcp\" --connection AAA-BBB")
        let json = AgentSnippet.text(kind: .claudeDesktop, code: "AAA-BBB", helperPath: odd)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(("{" + json + "}").utf8)) as? [String: Any])
        XCTAssertEqual((object["taskfold"] as? [String: Any])?["command"] as? String, odd)
    }

    func testHelperPathPointsInsideTheRunningApp() {
        XCTAssertEqual(AgentSnippet.helperPath(bundleURL: URL(fileURLWithPath: "/Applications/Taskfold.app")), path)
    }

    func testLastUsedReadsLikeTheDesign() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        XCTAssertEqual(AgentUseText.lastUsed(nil, now: now, calendar: calendar), "Not used yet")
        XCTAssertEqual(AgentUseText.lastUsed(now.addingTimeInterval(-86_400), now: now, calendar: calendar), "Used yesterday")
        XCTAssertTrue(AgentUseText.lastUsed(now.addingTimeInterval(-60), now: now, calendar: calendar).hasPrefix("Used "))
        XCTAssertFalse(AgentUseText.lastUsed(now.addingTimeInterval(-60), now: now, calendar: calendar).contains("yesterday"))
    }

    private func entry(_ kind: AgentActivityKind, title: String = "Send invoices", before: [String: String] = [:], after: [String: String] = [:], summary: String? = nil) -> AgentActivityEntry {
        AgentActivityEntry(connectionID: "7Q4-K2M", connectionName: "Claude", time: Date(timeIntervalSince1970: 1_796_000_000), kind: kind, taskID: "t", taskTitle: title, before: before, after: after, summary: summary)
    }

    func testSentencesNameTheTaskInMediumWeight() {
        let projects = ["work": "Work"]
        func line(_ entry: AgentActivityEntry) -> AgentActivityLine { AgentActivityLine.make(entry, projectName: { projects[$0] ?? "?" }) }
        XCTAssertEqual(line(entry(.completed)).plain, "Completed Send invoices")
        XCTAssertEqual(line(entry(.completed)).glyph, "✓")
        XCTAssertEqual(line(entry(.completed)).pieces.filter(\.isTitle).map(\.text), ["Send invoices"])
        XCTAssertEqual(line(entry(.reopened)).plain, "Reopened Send invoices")
        XCTAssertEqual(line(entry(.added, title: "Book the venue", after: ["project": "work"])).plain, "Added Book the venue to Work")
        XCTAssertEqual(line(entry(.added, title: "Fix the test", after: ["project": "inbox"])).plain, "Added Fix the test to Inbox")
        XCTAssertEqual(line(entry(.added, title: "A", after: ["project": "work"])).glyph, "+")
        let rename = line(entry(.changed, title: "Q1 plan, first draft", before: ["title": "Q1 plan"], after: ["title": "Q1 plan, first draft"]))
        XCTAssertEqual(rename.plain, "Renamed Q1 plan to Q1 plan, first draft")
        XCTAssertEqual(rename.glyph, "✎")
        XCTAssertEqual(line(entry(.changed, before: ["priority": "4"], after: ["priority": "2"])).plain, "Set Send invoices to P2")
        XCTAssertEqual(line(entry(.changed, before: ["project": "inbox"], after: ["project": "work"])).plain, "Moved Send invoices to Work")
        XCTAssertEqual(line(entry(.changed, before: ["notes": "a"], after: ["notes": "b"])).plain, "Edited the notes of Send invoices")
        XCTAssertEqual(line(entry(.changed, before: ["priority": "4", "notes": ""], after: ["priority": "1", "notes": "x"])).plain, "Changed Send invoices (notes, priority)")
        XCTAssertEqual(line(entry(.read, summary: "Read 42 tasks in Today, Work and Writing")).plain, "Read 42 tasks in Today, Work and Writing")
    }

    func testAMoveShowsBothDays() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
        let thursday = Date(timeIntervalSince1970: 1_796_000_000)
        let friday = thursday.addingTimeInterval(86_400)
        let value = entry(.changed, title: "Review the Q4 numbers", before: ["due": AgentField.format(thursday)], after: ["due": AgentField.format(friday)])
        let text = AgentActivityLine.make(value, projectName: { $0 }, calendar: calendar, now: thursday.addingTimeInterval(-10 * 86_400)).plain
        XCTAssertTrue(text.hasPrefix("Moved Review the Q4 numbers from "), text)
        XCTAssertTrue(text.contains(" to "), text)
        XCTAssertEqual(AgentActivityLine.make(value, projectName: { $0 }, calendar: calendar, now: thursday.addingTimeInterval(-10 * 86_400)).glyph, "↦")
    }

    func testSessionHeaderCountsChanges() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone.current
        let start = calendar.date(bySettingHour: 10, minute: 41, second: 0, of: Date())!
        let entries = [AgentActivityEntry(connectionID: "a", connectionName: "Claude", time: start, kind: .added, taskID: "1", taskTitle: "One"),
                       AgentActivityEntry(connectionID: "a", connectionName: "Claude", time: start.addingTimeInterval(120 - 1), kind: .completed, taskID: "2", taskTitle: "Two"),
                       AgentActivityEntry(connectionID: "a", connectionName: "Claude", time: start.addingTimeInterval(60), kind: .read, summary: "Read 1 task in Today")]
        let session = AgentActivityLog(entries: entries).sessions()[0]
        let text = AgentSessionText.span(session, calendar: calendar, now: start.addingTimeInterval(3_600))
        XCTAssertTrue(text.hasPrefix("Today "), text)
        XCTAssertTrue(text.hasSuffix(" · 2 changes"), text)
        XCTAssertTrue(AgentSessionText.span(AgentActivityLog(entries: [entries[2]]).sessions()[0], calendar: calendar, now: start).hasSuffix("no changes"))
    }
}
