import XCTest
@testable import TaskfoldCore

/// "Schedule my day" proposal logic (Core/SchedulePlan.swift): acceptance check 1, moves, Re-fit, edges.
final class SchedulePlanTests: XCTestCase {
    func cal(_ zone: String = "Europe/Copenhagen") -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: zone)!; return c }
    let wed = "2026-11-11"
    func at(_ day: String, _ hhmm: String, _ c: Calendar) -> Date {
        let parts = hhmm.split(separator: ":").map { Int($0)! }
        return c.date(from: DateComponents(timeZone: c.timeZone, year: Int(day.prefix(4)), month: Int(day.dropFirst(5).prefix(2)), day: Int(day.suffix(2)), hour: parts[0], minute: parts[1]))!
    }
    func task(_ id: String, minutes: Int? = 45, priority: Int = 4, date: String = "2026-11-11") -> Record {
        var row = Record.task(user: "owner", createdAt: "2026-11-01T09:00:00Z")
        row["id"] = .string(id); row["title"] = .string("Task " + id); row["due_date"] = .string(date); row["priority"] = .number(Double(priority))
        if let minutes { row["duration_minutes"] = .number(Double(minutes)) }
        return row
    }
    func meeting(_ id: String, _ from: String, _ to: String, _ c: Calendar, day: String = "2026-11-11") -> PlannerEvent {
        PlannerEvent(id: id, calendarID: "work", title: id, start: at(day, from, c), end: at(day, to, c))
    }
    func clock(_ date: Date, _ c: Calendar) -> String { String(format: "%02d:%02d", c.component(.hour, from: date), c.component(.minute, from: date)) }
    func block(_ plan: SchedulePlan, _ id: String) -> SchedulePlan.Block? { plan.blocks.first { $0.taskID == id } }

    // MARK: Acceptance 1

    func testThreeMeetingsSixTasksNoOverlapInsideHoursWithBuffer() {
        let c = cal()
        let events = [meeting("Standup", "10:00", "11:00", c), meeting("Lunch", "12:30", "13:00", c), meeting("Review", "14:00", "15:30", c)]
        let plan = SchedulePlan.make(tasks: (1...6).map { task("t\($0)") }, events: events, on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c)
        XCTAssertFalse(plan.blocks.isEmpty)
        XCTAssertEqual(plan.state, .proposal)
        XCTAssertTrue(plan.overlaps.isEmpty)
        XCTAssertNil(plan.overlapNotice)
        let window = WorkingHours().interval(on: at(wed, "08:00", c), calendar: c)!
        for b in plan.blocks {
            XCTAssertGreaterThanOrEqual(b.start, window.start)
            XCTAssertLessThanOrEqual(b.end, window.end)
            XCTAssertEqual(b.minutes, 45)
            XCTAssertEqual(Int(b.start.timeIntervalSince(c.startOfDay(for: b.start))) % 300, 0, "on the five-minute grid")
            for e in events {
                let gap = b.end <= e.start ? e.start.timeIntervalSince(b.end) : b.start.timeIntervalSince(e.end)
                XCTAssertGreaterThanOrEqual(gap, 300, "\(b.taskID) is at least 5 minutes from \(e.id)")
            }
        }
        // The blocks and the didn't-fit list cover every task exactly once.
        XCTAssertEqual(Set(plan.blocks.map(\.taskID)).union(plan.didntFit.map(\.taskID)), Set((1...6).map { "t\($0)" }))
    }

    func testGapFromMeetingHoldsInEveryDirectionIncludingTaskThatEndsExactlyAtBuffer() {
        let c = cal()
        // 10:00 meeting: a 55 minute task fits 09:00-09:55 exactly, 5 minutes before.
        let plan = SchedulePlan.make(tasks: [task("a", minutes: 55)], events: [meeting("M", "10:00", "11:00", c)], on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c)
        XCTAssertEqual(clock(block(plan, "a")!.start, c), "09:00")
        let tight = SchedulePlan.make(tasks: [task("a", minutes: 60)], events: [meeting("M", "10:00", "11:00", c)], on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c)
        XCTAssertEqual(clock(block(tight, "a")!.start, c), "11:05", "one minute more and it moves after the meeting plus buffer")
    }

    // MARK: Summary

    func testSummaryAndHeadline() {
        let c = cal()
        let plan = SchedulePlan.make(tasks: [task("a", minutes: 60), task("b", minutes: 30)], events: [meeting("M", "10:00", "11:00", c)], on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c)
        XCTAssertEqual(clock(block(plan, "b")!.start, c), "09:00")
        XCTAssertEqual(clock(block(plan, "a")!.start, c), "11:05")
        let s = plan.summary
        XCTAssertEqual(s.blockCount, 2)
        XCTAssertEqual(s.totalMinutes, 90)
        XCTAssertEqual(clock(s.finish!, c), "12:05")
        XCTAssertEqual(s.freeMinutes, 480 - 60 - 90)
        XCTAssertEqual(plan.headline, "Proposed: 2 blocks · 1h 30m · done by 12:05 · 5h 30m free left")
        XCTAssertEqual(plan.removing("b").summary.blockCount, 1)
        XCTAssertEqual(plan.removing("b").summary.freeMinutes, 480 - 60 - 60)
    }

    func testFreeMinutesCountOnlyTimeFromNow() {
        let c = cal()
        let plan = SchedulePlan.make(tasks: [task("a", minutes: 60)], events: [], on: at(wed, "08:00", c), hours: WorkingHours(), notBefore: at(wed, "13:00", c), calendar: c)
        XCTAssertEqual(clock(block(plan, "a")!.start, c), "13:00")
        XCTAssertEqual(plan.summary.freeMinutes, 4 * 60 - 60)
    }

    // MARK: Moving, removing, overlap

    func testMoveSnapsToFiveMinutesAndNeverBlocks() {
        let c = cal()
        let events = [meeting("Vendor call", "13:00", "14:00", c)]
        var plan = SchedulePlan.make(tasks: [task("a", minutes: 30)], events: events, on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c)
        XCTAssertEqual(clock(block(plan, "a")!.start, c), "09:00")
        plan = plan.moving("a", to: at(wed, "09:32", c))
        XCTAssertEqual(clock(block(plan, "a")!.start, c), "09:30")
        XCTAssertEqual(clock(block(plan, "a")!.end, c), "10:00")
        plan = plan.moving("a", byMinutes: 15)
        XCTAssertEqual(clock(block(plan, "a")!.start, c), "09:45")
        XCTAssertTrue(plan.overlaps.isEmpty)
        // Dragged onto the meeting: allowed and flagged.
        plan = plan.moving("a", to: at(wed, "13:20", c))
        XCTAssertEqual(clock(block(plan, "a")!.start, c), "13:20")
        XCTAssertTrue(plan.isFlagged("a"))
        XCTAssertEqual(plan.overlaps, [.init(taskID: "a", with: .event(id: "Vendor call", title: "Vendor call"))])
        XCTAssertEqual(plan.overlapNotice, "Overlaps Vendor call · Re-fit")
        // Touching is not overlapping.
        XCTAssertFalse(plan.moving("a", to: at(wed, "13:55", c)).moving("a", to: at(wed, "14:00", c)).isFlagged("a"))
        XCTAssertEqual(plan.moving("missing", to: at(wed, "10:00", c)), plan)
    }

    func testMoveStaysInsideWorkingHours() {
        let c = cal()
        let plan = SchedulePlan.make(tasks: [task("a", minutes: 60)], events: [], on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c)
        XCTAssertEqual(clock(plan.moving("a", to: at(wed, "07:00", c)).blocks[0].start, c), "09:00")
        XCTAssertEqual(clock(plan.moving("a", to: at(wed, "16:30", c)).blocks[0].start, c), "16:00")
        XCTAssertEqual(clock(plan.moving("a", to: at(wed, "16:30", c)).blocks[0].end, c), "17:00")
        XCTAssertEqual(clock(plan.moving("a", to: at(wed, "23:00", c)).blocks[0].start, c), "16:00")
    }

    func testTwoBlocksOnTopOfEachOtherAreFlaggedToo() {
        let c = cal()
        let plan = SchedulePlan.make(tasks: [task("a", minutes: 30), task("b", minutes: 30)], events: [], on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c)
        XCTAssertTrue(plan.overlaps.isEmpty)
        let stacked = plan.moving("b", to: at(wed, "09:10", c))
        XCTAssertTrue(stacked.isFlagged("a") && stacked.isFlagged("b"))
        XCTAssertEqual(stacked.overlapNotice, "Blocks overlap · Re-fit")
    }

    func testRemovedBlockLeavesTheProposalAndStaysOutOnRefit() {
        let c = cal()
        let tasks = [task("a", minutes: 30), task("b", minutes: 30), task("c", minutes: 30)]
        let plan = SchedulePlan.make(tasks: tasks, events: [], on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c).removing("b")
        XCTAssertEqual(plan.blocks.map(\.taskID), ["a", "c"])
        XCTAssertEqual(plan.removed, ["b"])
        XCTAssertEqual(plan.removing("b"), plan)
        let again = plan.refitted(from: at(wed, "09:00", c), tasks: tasks)
        XCTAssertFalse(again.blocks.contains { $0.taskID == "b" })
    }

    // MARK: Re-fit

    func testRefitKeepsBlocksBeforeTimeAndPlacesTheRestAroundANewMeeting() {
        let c = cal()
        let tasks = (1...4).map { task("t\($0)", minutes: 60) }
        let plan = SchedulePlan.make(tasks: tasks, events: [], on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c)
        XCTAssertEqual(plan.blocks.map { clock($0.start, c) }, ["09:00", "10:05", "11:10", "12:15"])
        // A meeting lands on the 11:10 and 12:15 blocks; it is 11:00 now.
        let vendor = meeting("Vendor call", "11:15", "13:00", c)
        let withMeeting = plan.withEvents([vendor])
        XCTAssertEqual(withMeeting.overlapNotice, "Overlaps Vendor call · Re-fit")
        let refit = withMeeting.refitted(from: at(wed, "11:00", c), tasks: tasks)
        XCTAssertEqual(refit.blocks.prefix(2).map { clock($0.start, c) }, ["09:00", "10:05"], "blocks starting before 11:00 stay")
        XCTAssertEqual(refit.blocks.count, 4)
        XCTAssertTrue(refit.overlaps.isEmpty)
        for b in refit.blocks.dropFirst(2) {
            XCTAssertGreaterThanOrEqual(b.start, at(wed, "13:05", c), "after the meeting plus buffer")
        }
        XCTAssertEqual(refit.blocks.map(\.taskID).sorted(), ["t1", "t2", "t3", "t4"])
        // Re-fit is a proposal: it does not change the input tasks.
        XCTAssertEqual(tasks[0].string("due_time"), "")
    }

    func testRefitLateInTheDayReportsWhatNoLongerFits() {
        let c = cal()
        let tasks = [task("a", minutes: 60), task("b", minutes: 120)]
        let plan = SchedulePlan.make(tasks: tasks, events: [], on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c)
        let late = plan.refitted(from: at(wed, "15:30", c), tasks: tasks)
        XCTAssertEqual(late.blocks.map(\.taskID), ["a", "b"].filter { id in plan.blocks.contains { $0.taskID == id && $0.start < at(wed, "15:30", c) } })
        let none = SchedulePlan.make(tasks: tasks, events: [], on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c).refitted(from: at(wed, "16:30", c), tasks: tasks)
        XCTAssertEqual(none.blocks.map(\.taskID), ["a", "b"], "both started before 16:30")
        let fresh = SchedulePlan.make(tasks: tasks, events: [], on: at(wed, "08:00", c), hours: WorkingHours(), notBefore: at(wed, "16:30", c), calendar: c)
        XCTAssertEqual(fresh.state, .nothingFits)
        XCTAssertEqual(Set(fresh.didntFit.map(\.taskID)), ["a", "b"])
    }

    // MARK: Empty states and edges

    func testNothingFitsWhenMeetingsFillTheDay() {
        let c = cal()
        let plan = SchedulePlan.make(tasks: [task("a"), task("b")], events: [meeting("All day workshop", "09:00", "17:00", c)], on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c)
        XCTAssertTrue(plan.blocks.isEmpty)
        XCTAssertEqual(plan.state, .nothingFits)
        XCTAssertEqual(plan.headline, "No free time left today")
        XCTAssertEqual(plan.didntFit.map(\.taskID), ["a", "b"])
        XCTAssertEqual(plan.summary, .init(blockCount: 0, totalMinutes: 0, finish: nil, freeMinutes: 0))
    }

    func testNoEstimatesOpensTheEstimateStep() {
        let c = cal()
        let plan = SchedulePlan.make(tasks: [task("a", minutes: nil), task("b", minutes: nil)], events: [], on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c)
        XCTAssertEqual(plan.state, .needsEstimates(count: 2))
        XCTAssertEqual(plan.headline, "Add estimates to 2 tasks first")
        XCTAssertEqual(SchedulePlan.make(tasks: [task("a", minutes: nil)], events: [], on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c).headline, "Add an estimate to 1 task first")
        let empty = SchedulePlan.make(tasks: [], events: [], on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c)
        XCTAssertEqual(empty.state, .nothingToPlan)
        XCTAssertNil(empty.overlapNotice)
        // Estimated and unestimated together still propose the estimated ones.
        let mixed = SchedulePlan.make(tasks: [task("a", minutes: nil), task("b")], events: [], on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c)
        XCTAssertEqual(mixed.state, .proposal)
        XCTAssertEqual(mixed.didntFit.map(\.reason), [.noEstimate])
    }

    func testWorkingHoursEdges() {
        let c = cal()
        // A task that exactly fills the day.
        let full = SchedulePlan.make(tasks: [task("a", minutes: 480)], events: [], on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c)
        XCTAssertEqual(clock(block(full, "a")!.start, c), "09:00")
        XCTAssertEqual(clock(block(full, "a")!.end, c), "17:00")
        XCTAssertEqual(full.summary.freeMinutes, 0)
        XCTAssertEqual(full.headline, "Proposed: 1 block · 8h · done by 17:00 · 0m free left")
        // One minute too long.
        let over = SchedulePlan.make(tasks: [task("a", minutes: 481)], events: [], on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c)
        XCTAssertEqual(over.state, .nothingFits)
        XCTAssertEqual(over.didntFit.first?.reason, .longerThanAnyGap)
        // A day off (Saturday) has no working hours.
        let sat = "2026-11-14"
        let off = SchedulePlan.make(tasks: [task("a", date: sat)], events: [], on: at(sat, "08:00", c), hours: WorkingHours(), calendar: c)
        XCTAssertEqual(off.state, .nothingFits)
        XCTAssertEqual(off.didntFit.first?.reason, .noWorkingHours)
        XCTAssertEqual(off.summary.freeMinutes, 0)
        // No working hours set at all.
        XCTAssertEqual(SchedulePlan.make(tasks: [task("a")], events: [], on: at(wed, "08:00", c), hours: nil, calendar: c).didntFit.first?.reason, .noWorkingHours)
        // Late start: the day is half gone.
        let late = SchedulePlan.make(tasks: [task("a", minutes: 60)], events: [], on: at(wed, "08:00", c), hours: WorkingHours(), notBefore: at(wed, "16:01", c), calendar: c)
        XCTAssertEqual(late.state, .nothingFits)
        let justFits = SchedulePlan.make(tasks: [task("a", minutes: 60)], events: [], on: at(wed, "08:00", c), hours: WorkingHours(), notBefore: at(wed, "15:58", c), calendar: c)
        XCTAssertEqual(clock(block(justFits, "a")!.start, c), "16:00", "rounded up to the grid, still before 17:00")
    }

    func testAllDayEventsNeitherBlockNorOverlap() {
        let c = cal()
        var holiday = meeting("Holiday", "00:00", "23:59", c)
        holiday.allDay = true
        let plan = SchedulePlan.make(tasks: [task("a", minutes: 30)], events: [holiday], on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c)
        XCTAssertEqual(clock(block(plan, "a")!.start, c), "09:00")
        XCTAssertTrue(plan.overlaps.isEmpty)
    }

    func testTasksThatAlreadyHaveATimeStayAndAreRespected() {
        let c = cal()
        var timed = task("fixed", minutes: 60); timed["due_time"] = .string("09:00")
        let plan = SchedulePlan.make(tasks: [timed, task("a", minutes: 30)], events: [], on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c)
        XCTAssertEqual(plan.blocks.map(\.taskID), ["a"])
        XCTAssertEqual(clock(block(plan, "a")!.start, c), "10:05")
        XCTAssertEqual(plan.summary.freeMinutes, 480 - 30, "the proposal's own busy time; fixed tasks are not in the events list")
    }

    // MARK: DST

    func testSpringForwardDayUsesRealElapsedTime() {
        let c = cal()
        let day = "2026-03-29"   // 02:00 jumps to 03:00 in Copenhagen
        let hours = WorkingHours(start: 60, end: 300, weekdays: Set(1...7))   // 01:00-05:00 wall clock is 3 real hours
        let window = hours.interval(on: at(day, "12:00", c), calendar: c)!
        XCTAssertEqual(window.duration, 3 * 3600)
        let tasks = [task("a", minutes: 90, date: day), task("b", minutes: 90, date: day), task("c", minutes: 30, date: day)]
        let plan = SchedulePlan.make(tasks: tasks, events: [], on: at(day, "12:00", c), hours: hours, calendar: c)
        XCTAssertEqual(plan.blocks.map(\.taskID), ["a", "c"])
        XCTAssertEqual(block(plan, "a")!.end.timeIntervalSince(block(plan, "a")!.start), 5400)
        XCTAssertEqual(plan.clock(block(plan, "a")!.start), "01:00")
        XCTAssertEqual(plan.clock(block(plan, "a")!.end), "03:30", "90 real minutes after 01:00 CET is 03:30 CEST")
        XCTAssertEqual(plan.didntFit.map(\.taskID), ["b"])
        XCTAssertEqual(plan.summary.freeMinutes, 180 - 120)
        for b in plan.blocks { XCTAssertLessThanOrEqual(b.end, window.end) }
        // Moving clamps against the real end of the window.
        XCTAssertEqual(plan.clock(plan.moving("c", to: at(day, "04:50", c)).blocks.last!.end), "05:00")
    }

    // MARK: Apply

    func testChangesWriteEveryBlockToItsTask() {
        let c = cal()
        let tasks = [task("a", minutes: 30), task("b", minutes: 45)]
        let plan = SchedulePlan.make(tasks: tasks, events: [], on: at(wed, "08:00", c), hours: WorkingHours(), calendar: c).moving("b", byMinutes: 30)
        let changes = plan.changes(tasks: tasks)
        XCTAssertEqual(changes.count, 2)
        let applied = DayPlan.applying(plan.fit, to: tasks, calendar: c)
        for b in plan.blocks {
            let row = applied.first { $0.id == b.taskID }!
            XCTAssertEqual(TaskPlanning.start(row, calendar: c), b.start)
            XCTAssertEqual(row.durationMinutes, b.minutes)
        }
        XCTAssertEqual(plan.fit.didntFit, plan.didntFit)
    }

    func testBlockFromCalendarBlock() {
        let c = cal()
        let calendarBlock = CalendarBlocks.Block(taskID: "x", title: "X", start: at(wed, "10:00", c), end: at(wed, "10:30", c))
        let b = SchedulePlan.Block(calendarBlock)
        XCTAssertEqual(b.minutes, 30)
        XCTAssertEqual(SchedulePlan.overlaps(of: [b], events: [meeting("A", "10:15", "11:00", c), meeting("B", "10:20", "10:40", c), meeting("C", "10:25", "10:35", c)]).count, 3)
        XCTAssertEqual(SchedulePlan.notice(for: SchedulePlan.overlaps(of: [b], events: [meeting("A", "10:15", "11:00", c), meeting("B", "10:20", "10:40", c), meeting("C", "10:25", "10:35", c)])), "Overlaps A and 2 more · Re-fit")
    }
}
