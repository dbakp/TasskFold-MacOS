import XCTest
@testable import TaskfoldCore

/// Live capture (Core/LiveCapture.swift): timed transcript updates become Quick Add proposals.
/// Pure logic; no speech framework, no clock, no UI.
final class LiveCaptureTests: XCTestCase {
    private let account = "owner"
    private var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Copenhagen")!; c.locale = Locale(identifier: "en_US"); return c }
    private var now: Date { calendar.date(from: DateComponents(timeZone: calendar.timeZone, year: 2026, month: 12, day: 3, hour: 9))! }
    private func make(gap: TimeInterval = 1.2, cues: [String] = LiveCapture.defaultCues, project: String = "") -> LiveCapture {
        let now = self.now
        return LiveCapture(account: account, project: project, context: QuickEntryContext(currentUser: account), gapThreshold: gap, cues: cues, now: { now }, calendar: calendar)
    }
    private func titles(_ capture: LiveCapture) -> [String] { capture.committable.map { $0.parsed.task.title } }

    // MARK: Acceptance 1

    func testPauseSplitsAndFirstPhraseIsDueTomorrowAtNine() {
        var capture = make()
        capture.receive(.final("call the plumber tomorrow at nine", start: 0, end: 2.0))
        XCTAssertEqual(capture.count, 0, "The phrase is still open")
        XCTAssertEqual(capture.pending, "call the plumber tomorrow at nine")
        capture.receive(.final("and the dentist next week", start: 3.4, end: 5.0))
        XCTAssertEqual(capture.count, 1, "A 1.4 s pause closed the first phrase")
        capture.finish()
        XCTAssertEqual(capture.count, 2)
        let first = capture.proposals[0].parsed.task, second = capture.proposals[1]
        XCTAssertEqual(first.title, "call the plumber")
        XCTAssertEqual(first.string("due_date"), "2026-12-04")
        XCTAssertEqual(first.string("due_time"), "09:00")
        XCTAssertEqual(second.rawText, "the dentist next week", "The leading and must not leak")
        XCTAssertEqual(second.parsed.task.title, "the dentist")
        XCTAssertFalse(second.parsed.task.string("due_date").isEmpty, "next week is read by Quick Add")
        XCTAssertFalse(capture.proposals[0].parsed.tokens.isEmpty)
    }

    func testSpokenTimeWordsBecomeDigits() {
        XCTAssertEqual(LiveCapture.spokenTimes("call at nine"), "call at 9")
        XCTAssertEqual(LiveCapture.spokenTimes("lunch AT Twelve pm"), "lunch AT 12 pm")
        XCTAssertEqual(LiveCapture.spokenTimes("meet at nine thirty"), "meet at nine thirty")
        XCTAssertEqual(LiveCapture.spokenTimes("look at oneness"), "look at oneness")
    }

    func testShortPauseDoesNotSplit() {
        var capture = make()
        capture.receive(.final("call the plumber", start: 0, end: 1.0))
        capture.receive(.final("about the sink", start: 2.1, end: 3.0))
        capture.finish()
        XCTAssertEqual(titles(capture), ["call the plumber about the sink"])
    }

    func testGapThresholdIsAParameter() {
        var capture = make(gap: 0.5)
        capture.receive(.final("buy milk", start: 0, end: 1.0))
        capture.receive(.final("call Sam", start: 1.6, end: 2.5))
        capture.finish()
        XCTAssertEqual(titles(capture), ["buy milk", "call Sam"])
    }

    // MARK: Acceptance 2

    func testCueWordsSplitWithoutAPause() {
        var capture = make()
        capture.receive(.final("buy milk oh and call Sam", start: 0, end: 3))
        capture.finish()
        XCTAssertEqual(titles(capture), ["buy milk", "call Sam"])
    }

    func testEachCueSplitsAndIsDropped() {
        for (text, expected) in [
            ("pay rent and also book flights", ["pay rent", "book flights"]),
            ("pay rent AND ALSO book flights", ["pay rent", "book flights"]),
            ("pay rent then book flights", ["pay rent", "book flights"]),
            ("pay rent next book flights", ["pay rent", "book flights"]),
            ("pay rent, then book flights.", ["pay rent", "book flights"]),
            ("pay rent and then book flights", ["pay rent", "book flights"]),
        ] {
            var capture = make()
            capture.receive(.final(text, start: 0, end: 2))
            capture.finish()
            XCTAssertEqual(titles(capture), expected, text)
        }
    }

    func testCueNeedsWordBoundaries() {
        var capture = make()
        capture.receive(.final("send the nextcloud invite and thenceforth review", start: 0, end: 2))
        capture.finish()
        XCTAssertEqual(capture.proposals.count, 1)
    }

    func testNextBeforeADateWordIsNotACue() {
        var capture = make()
        capture.receive(.final("review budget next monday", start: 0, end: 2))
        capture.finish()
        XCTAssertEqual(titles(capture), ["review budget"])
        XCTAssertFalse(capture.proposals[0].parsed.task.string("due_date").isEmpty)
    }

    func testThenInsideIfThenIsNotACue() {
        var capture = make()
        capture.receive(.final("if it rains then move the party", start: 0, end: 2))
        capture.finish()
        XCTAssertEqual(capture.proposals.count, 1)
    }

    func testCueCanStartASegment() {
        var capture = make()
        capture.receive(.final("buy milk", start: 0, end: 1))
        capture.receive(.final("and also call Sam", start: 1.1, end: 2))
        capture.finish()
        XCTAssertEqual(titles(capture), ["buy milk", "call Sam"])
    }

    func testCuesAreInjectable() {
        var capture = make(cues: ["og også", "derefter"])
        capture.receive(.final("køb mælk og også ring til Sam derefter betal husleje then keep", start: 0, end: 4))
        capture.finish()
        XCTAssertEqual(capture.proposals.map(\.rawText), ["køb mælk", "ring til Sam", "betal husleje then keep"])
    }

    // MARK: Acceptance 4

    func testVolatileTextNeverCreatesAProposal() {
        var capture = make()
        capture.receive(.volatile("call the"))
        capture.receive(.volatile("call the plumber and also buy milk"))
        capture.receive(.volatile("call the plumber and also buy milk next then"))
        XCTAssertEqual(capture.proposals.count, 0)
        XCTAssertEqual(capture.count, 0)
        XCTAssertEqual(capture.forming, "call the plumber and also buy milk next then")
        XCTAssertEqual(capture.pending, "")
        capture.finish()
        XCTAssertEqual(capture.proposals.count, 0, "finish does not promote volatile text")
        XCTAssertEqual(capture.forming, "")
    }

    func testVolatileDoesNotCloseAPhrase() {
        var capture = make()
        capture.receive(.final("buy milk", start: 0, end: 1))
        capture.receive(.volatile("and also"))
        capture.receive(.volatile("and also call Sam"))
        XCTAssertEqual(capture.proposals.count, 0)
        XCTAssertEqual(capture.pending, "buy milk")
        capture.receive(.final("call Sam", start: 2.5, end: 3.5))
        XCTAssertEqual(capture.forming, "", "A final result replaces the volatile tail")
        XCTAssertEqual(capture.proposals.count, 1, "The pause is measured between finals only")
    }

    // MARK: Editing, dropping, finishing

    func testEditReparsesWithQuickAdd() {
        var capture = make()
        capture.receive(.final("buy milk", start: 0, end: 1))
        capture.finish()
        let id = capture.proposals[0].id
        XCTAssertEqual(capture.proposals[0].parsed.task.string("due_date"), "")
        XCTAssertTrue(capture.edit(id, text: "buy milk tomorrow at 9 p1"))
        XCTAssertEqual(capture.proposals[0].parsed.task.title, "buy milk")
        XCTAssertEqual(capture.proposals[0].parsed.task.string("due_date"), "2026-12-04")
        XCTAssertEqual(capture.proposals[0].parsed.task.string("due_time"), "09:00")
        XCTAssertFalse(capture.edit(999, text: "x"))
    }

    func testEditingToEmptyExcludesTheProposal() {
        var capture = make()
        capture.receive(.final("buy milk", start: 0, end: 1))
        capture.finish()
        capture.edit(capture.proposals[0].id, text: "   ")
        XCTAssertEqual(capture.count, 0)
        XCTAssertEqual(capture.proposals.count, 1)
    }

    func testDroppedProposalIsExcludedAndCanBeRestored() {
        var capture = make()
        capture.receive(.final("buy milk and also call Sam and also pay rent", start: 0, end: 3))
        capture.finish()
        XCTAssertEqual(capture.summary, "3 tasks so far")
        let id = capture.proposals[1].id
        XCTAssertTrue(capture.drop(id))
        XCTAssertEqual(titles(capture), ["buy milk", "pay rent"])
        XCTAssertEqual(capture.summary, "2 tasks so far")
        XCTAssertEqual(capture.proposals.count, 3)
        XCTAssertTrue(capture.restore(id))
        XCTAssertEqual(titles(capture), ["buy milk", "call Sam", "pay rent"])
        XCTAssertFalse(capture.drop(999))
    }

    func testSingularSummary() {
        var capture = make()
        XCTAssertEqual(capture.summary, "0 tasks so far")
        capture.receive(.final("buy milk", start: 0, end: 1)); capture.finish()
        XCTAssertEqual(capture.summary, "1 task so far")
    }

    func testEmptyPhrasesAreIgnored() {
        var capture = make()
        capture.receive(.final("and also", start: 0, end: 1))
        capture.receive(.final("   ", start: 3, end: 4))
        capture.receive(.final("oh and then next", start: 6, end: 7))
        capture.receive(.final("buy milk and also and also then call Sam", start: 9, end: 10))
        capture.finish()
        XCTAssertEqual(titles(capture), ["buy milk", "call Sam"])
    }

    func testFinishClosesTheTrailingPhraseOnceAndStopsFurtherInput() {
        var capture = make()
        capture.receive(.final("buy milk", start: 0, end: 1))
        XCTAssertEqual(capture.count, 0)
        capture.finish()
        XCTAssertEqual(capture.count, 1)
        XCTAssertEqual(capture.pending, "")
        capture.finish()
        capture.receive(.final("call Sam", start: 5, end: 6))
        XCTAssertEqual(capture.count, 1)
        XCTAssertTrue(capture.isFinished)
    }

    func testIdsAreStableAndSequential() {
        var capture = make()
        capture.receive(.final("a one then b two then c three", start: 0, end: 2))
        capture.finish()
        XCTAssertEqual(capture.proposals.map(\.id), [1, 2, 3])
    }

    // MARK: Quick Add resolution and spans

    func testProjectsAndPrioritiesResolveLikeQuickAdd() {
        let now = self.now
        let work = Record(["id": .string("work"), "name": .string("Work"), "user_id": .string(account)])
        var capture = LiveCapture(account: account, context: QuickEntryContext(projects: [work], currentUser: account), now: { now }, calendar: calendar)
        capture.receive(.final("send the report #Work p1 tomorrow", start: 0, end: 2))
        capture.finish()
        let task = capture.proposals[0].parsed.task
        XCTAssertEqual(task.title, "send the report")
        XCTAssertEqual(task.string("project_id"), "work")
        XCTAssertEqual(task.string("due_date"), "2026-12-04")
        XCTAssertEqual(task.priority, 1)
    }

    func testSpansLocateTokensInTheRawText() {
        var capture = make()
        capture.receive(.final("call the plumber tomorrow at nine", start: 0, end: 2))
        capture.finish()
        let proposal = capture.proposals[0]
        XCTAssertFalse(proposal.spans.isEmpty)
        let located = proposal.spans.map { String(proposal.rawText[$0.range]).lowercased() }
        XCTAssertTrue(located.contains { $0.contains("tomorrow") }, "\(located)")
        XCTAssertEqual(proposal.spans, proposal.spans.sorted { $0.range.lowerBound < $1.range.lowerBound })
    }

    func testTaskLimitIsKept() {
        var capture = make()
        let text = (1...30).map { "task \($0)" }.joined(separator: " then ")
        capture.receive(.final(text, start: 0, end: 20))
        capture.finish()
        XCTAssertEqual(capture.proposals.count, BrainDump.maximumTasks)
        XCTAssertEqual(capture.omitted, 5)
    }
}
