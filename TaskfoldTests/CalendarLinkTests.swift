import XCTest
@testable import TaskfoldCore

/// The two-way Calendar link (Core/CalendarLink.swift): event moves and deletions read back into tasks, echo-loop
/// suppression, idempotence across devices, and the done prefix.
final class CalendarLinkTests: XCTestCase {
    func cal(_ zone: String = "Europe/Copenhagen") -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: zone)!; return c }
    var c: Calendar { cal() }
    func at(_ day: String, _ hhmm: String) -> Date {
        let c = self.c
        let parts = hhmm.split(separator: ":").map { Int($0)! }
        return c.date(from: DateComponents(timeZone: c.timeZone, year: Int(day.prefix(4)), month: Int(day.dropFirst(5).prefix(2)), day: Int(day.suffix(2)), hour: parts[0], minute: parts[1]))!
    }
    let day = "2026-11-15"
    var now: Date { at("2026-11-14", "10:00") }
    var window: DateInterval { CalendarBlocks.window(now: now, calendar: c) }
    func task(_ id: String = "t1", title: String = "Sketch the next chapter", day: String = "2026-11-15", time: String = "09:00", minutes: Int? = 30, completed: Bool = false) -> Record {
        var row = Record.task(user: "owner", createdAt: "2026-11-01T09:00:00Z")
        row["id"] = .string(id); row["title"] = .string(title); row["due_date"] = .string(day); row["due_time"] = .string(time); row["completed"] = .bool(completed)
        if let minutes { row["duration_minutes"] = .number(Double(minutes)) }
        return row
    }
    func desired(_ tasks: [Record], includeCompleted: Bool = false) -> [CalendarBlocks.Block] {
        CalendarBlocks.blocks(from: tasks, window: window, includeCompleted: includeCompleted, calendar: c)
    }
    func event(_ id: String, taskID: String = "t1", title: String = "Sketch the next chapter", from: Date, to: Date, created: Date? = nil) -> CalendarBlocks.Event {
        CalendarBlocks.Event(identifier: id, taskID: taskID, title: title, start: from, end: to, created: created)
    }
    /// Taskfold writes `tasks` into an empty calendar; returns the events as the calendar now holds them and the ledger.
    func written(_ tasks: [Record]) -> (events: [CalendarBlocks.Event], ledger: CalendarLink.Ledger) {
        let blocks = desired(tasks)
        let plan = CalendarBlocks.plan(desired: blocks, existing: [])
        var created: [String: String] = [:]
        var events: [CalendarBlocks.Event] = []
        for (i, b) in plan.creates.enumerated() {
            created[b.taskID] = "ev\(i)"
            events.append(CalendarBlocks.Event(identifier: "ev\(i)", taskID: b.taskID, title: b.title, start: b.start, end: b.end, created: now))
        }
        return (events, CalendarLink.Ledger().recording(plan: plan, desired: blocks, created: created))
    }
    func reconcile(_ tasks: [Record], _ events: [CalendarBlocks.Event], _ ledger: CalendarLink.Ledger) -> CalendarLink.Reconciliation {
        CalendarLink.reconcile(tasks: tasks, events: events, ledger: ledger, window: window, calendar: c)
    }
    func shifted(_ e: CalendarBlocks.Event, start: Double = 0, end: Double = 0) -> CalendarBlocks.Event {
        var copy = e; copy.start = e.start.addingTimeInterval(start * 60); copy.end = e.end.addingTimeInterval(end * 60); return copy
    }

    // MARK: Acceptance 3: a moved event moves the task, once, with no second calendar write

    func testMovingAnEventPlusSixtyMinutesMovesTheTaskByTheSameAmount() {
        let tasks = [task()]
        let (events, ledger) = written(tasks)
        let moved = [shifted(events[0], start: 60, end: 60)]
        let result = reconcile(tasks, moved, ledger)
        XCTAssertEqual(result.actions.count, 1, "one action, so the platform registers one undo entry")
        XCTAssertEqual(result.actions[0].kind, .moved)
        XCTAssertEqual(result.actions[0].message, "Moved to 10:00 from Calendar")
        XCTAssertEqual(result.actions[0].eventIdentifier, "ev0")
        XCTAssertEqual(result.message, "Moved to 10:00 from Calendar")
        let updated = CalendarLink.applying(result.actions, to: tasks)
        XCTAssertEqual(TaskPlanning.start(updated[0], calendar: c), TaskPlanning.start(tasks[0], calendar: c)!.addingTimeInterval(3600))
        XCTAssertEqual(updated[0].durationMinutes, 30, "duration unchanged")
        XCTAssertEqual(updated[0].title, tasks[0].title)
        // The task-to-event sync then finds nothing to write: no second EventKit write.
        XCTAssertTrue(CalendarBlocks.plan(desired: desired(updated), existing: moved).isEmpty)
        // The ledger now matches the calendar, so the next change notification is silent.
        XCTAssertTrue(reconcile(updated, moved, result.ledger).isEmpty)
        // One undo restores the task, and the sync then moves the event back.
        let undone = CalendarLink.undoing(result.actions, on: updated)
        XCTAssertEqual(TaskPlanning.start(undone[0], calendar: c), TaskPlanning.start(tasks[0], calendar: c))
        XCTAssertEqual(CalendarBlocks.plan(desired: desired(undone), existing: moved).updates.count, 1)
    }

    func testResizingAnEventChangesTheEstimate() {
        let tasks = [task()]
        let (events, ledger) = written(tasks)
        let result = reconcile(tasks, [shifted(events[0], end: 30)], ledger)
        XCTAssertEqual(result.actions.map(\.kind), [.resized])
        XCTAssertEqual(result.actions[0].message, "Resized to 1h from Calendar")
        let updated = CalendarLink.applying(result.actions, to: tasks)
        XCTAssertEqual(updated[0].durationMinutes, 60)
        XCTAssertEqual(updated[0].string("due_time"), "09:00")
    }

    func testMovedAndResizedReadsAsMoved() {
        let tasks = [task()]
        let (events, ledger) = written(tasks)
        let result = reconcile(tasks, [shifted(events[0], start: 120, end: 150)], ledger)
        XCTAssertEqual(result.actions.map(\.kind), [.moved])
        XCTAssertEqual(CalendarLink.applying(result.actions, to: tasks)[0].durationMinutes, 60)
        XCTAssertEqual(result.actions[0].message, "Moved to 11:00 from Calendar")
    }

    func testMovingToAnotherDayChangesTheDate() {
        let tasks = [task()]
        let (events, ledger) = written(tasks)
        let result = reconcile(tasks, [shifted(events[0], start: 24 * 60, end: 24 * 60)], ledger)
        XCTAssertEqual(CalendarLink.applying(result.actions, to: tasks)[0].string("due_date"), "2026-11-16")
    }

    // MARK: Echo loops

    func testTaskfoldsOwnWriteComingBackProducesNoTaskChange() {
        let tasks = [task()]
        let (events, ledger) = written(tasks)
        XCTAssertTrue(reconcile(tasks, events, ledger).isEmpty, "the event Taskfold just created")
        // Taskfold moves the task; the sync rewrites the event; the change notification returns it.
        let moved = [task(time: "13:30")]
        let plan = CalendarBlocks.plan(desired: desired(moved), existing: events)
        XCTAssertEqual(plan.updates.count, 1)
        let next = ledger.recording(plan: plan, desired: desired(moved), created: [:])
        let after = [CalendarBlocks.Event(identifier: "ev0", taskID: "t1", title: plan.updates[0].block.title, start: plan.updates[0].block.start, end: plan.updates[0].block.end, created: now)]
        let result = reconcile(moved, after, next)
        XCTAssertTrue(result.isEmpty)
        XCTAssertEqual(result.ledger, next)
        XCTAssertTrue(CalendarBlocks.plan(desired: desired(moved), existing: after).isEmpty)
    }

    func testRenamingTheEventOrSecondsOfDriftIsNotAMove() {
        let tasks = [task()]
        let (events, ledger) = written(tasks)
        var renamed = events[0]; renamed.title = "Something else"
        XCTAssertTrue(reconcile(tasks, [renamed], ledger).isEmpty)
        var drift = events[0]; drift.start = drift.start.addingTimeInterval(20)
        XCTAssertTrue(reconcile(tasks, [drift], ledger).isEmpty)
    }

    func testTaskWinsWhenItChangedHereAfterTheLastWrite() {
        let tasks = [task()]
        let (events, ledger) = written(tasks)
        let edited = [task(time: "15:00")]   // moved in Taskfold, sync not run yet
        let movedEvent = shifted(events[0], start: 60, end: 60)
        XCTAssertTrue(reconcile(edited, [movedEvent], ledger).isEmpty)
        XCTAssertEqual(CalendarBlocks.plan(desired: desired(edited), existing: [movedEvent]).updates.count, 1, "the sync rewrites the event")
    }

    func testNoBaselineMeansTheTaskIsTheTruthUntilTheyAgree() {
        let tasks = [task()]
        let (events, _) = written(tasks)
        let fresh = reconcile(tasks, [shifted(events[0], start: 60, end: 60)], CalendarLink.Ledger())
        XCTAssertTrue(fresh.isEmpty)
        XCTAssertTrue(fresh.ledger.entries.isEmpty)
        let agreeing = reconcile(tasks, events, CalendarLink.Ledger())
        XCTAssertTrue(agreeing.isEmpty)
        XCTAssertEqual(agreeing.ledger.entries["ev0"]?.taskID, "t1", "baseline recorded")
    }

    // MARK: Acceptance 4: deleting the event

    func testDeletingAnEventKeepsTheDateAndLosesTheTime() {
        let tasks = [task()]
        let (_, ledger) = written(tasks)
        let result = reconcile(tasks, [], ledger)
        XCTAssertEqual(result.actions.count, 1)
        XCTAssertEqual(result.actions[0].kind, .unscheduled)
        XCTAssertEqual(result.actions[0].message, "Unscheduled \u{2018}Sketch the next chapter\u{2019} (event removed)")
        XCTAssertNil(result.ledger.entries["ev0"])
        let updated = CalendarLink.applying(result.actions, to: tasks)
        XCTAssertEqual(updated.count, 1, "the task is never deleted")
        XCTAssertEqual(updated[0].string("due_date"), "2026-11-15")
        XCTAssertNil(TaskPlanning.start(updated[0], calendar: c))
        XCTAssertEqual(updated[0].string("due_time"), "")
        XCTAssertEqual(updated[0].durationMinutes, 30, "the estimate stays")
        XCTAssertFalse(updated[0].completed)
        // Afterwards nothing is desired and the sync writes nothing.
        XCTAssertTrue(CalendarBlocks.plan(desired: desired(updated), existing: []).isEmpty)
        // Undo puts the time back (and the sync recreates the event).
        XCTAssertEqual(TaskPlanning.start(CalendarLink.undoing(result.actions, on: updated)[0], calendar: c), TaskPlanning.start(tasks[0], calendar: c))
    }

    func testAMissingEventIsNotADeletionWhenItCannotBeKnown() {
        let tasks = [task()]
        let (events, ledger) = written(tasks)
        // The task's day is outside what was read.
        let narrow = DateInterval(start: at("2026-11-20", "00:00"), end: at("2026-11-25", "00:00"))
        let outside = CalendarLink.reconcile(tasks: tasks, events: [], ledger: ledger, window: narrow, calendar: c)
        XCTAssertTrue(outside.isEmpty)
        XCTAssertEqual(outside.ledger, ledger, "kept, in case it comes back into the window")
        // Taskfold moved the task away on this device: the event is simply old.
        XCTAssertTrue(reconcile([task(time: "14:00")], [], ledger).isEmpty)
        // Completed tasks are left alone.
        XCTAssertTrue(reconcile([task(completed: true)], [], ledger).isEmpty)
        // A task that is gone has nothing to unschedule.
        XCTAssertTrue(reconcile([], [], ledger).isEmpty)
        // Another event for the same task is still there (a duplicate was removed elsewhere).
        let other = event("ev9", from: events[0].start, to: events[0].end, created: now.addingTimeInterval(5))
        let dup = reconcile(tasks, [other], ledger)
        XCTAssertTrue(dup.isEmpty)
        XCTAssertNil(dup.ledger.entries["ev0"])
    }

    // MARK: Acceptance 5: complete and reopen

    func testCompletingKeepsTheEventAndPrefixesTheTitleLeavingTheTimeAlone() {
        let open = [task()]
        let (events, ledger) = written(open)
        let done = [task(completed: true)]
        XCTAssertTrue(CalendarBlocks.blocks(from: done, window: window, calendar: c).isEmpty, "off by default: completed work leaves the calendar as before")
        let blocks = desired(done, includeCompleted: true)
        XCTAssertEqual(blocks.map(\.title), ["✓ Sketch the next chapter"])
        XCTAssertTrue(blocks[0].completed)
        let plan = CalendarBlocks.plan(desired: blocks, existing: events)
        XCTAssertEqual(plan.updates.count, 1)
        XCTAssertTrue(plan.deletes.isEmpty && plan.creates.isEmpty)
        XCTAssertTrue(plan.updates[0].block.title.hasPrefix("✓ "))
        XCTAssertEqual(plan.updates[0].block.start, events[0].start)
        XCTAssertEqual(plan.updates[0].block.end, events[0].end)
        // The echo of that title change is silent, and the event keeps its time.
        let ledger2 = ledger.recording(plan: plan, desired: blocks, created: [:])
        var written2 = events[0]; written2.title = plan.updates[0].block.title
        XCTAssertTrue(reconcile(done, [written2], ledger2).isEmpty)
        XCTAssertTrue(CalendarBlocks.plan(desired: blocks, existing: [written2]).isEmpty)
        // Reopen: the prefix goes again.
        let reopened = CalendarBlocks.plan(desired: desired(open, includeCompleted: true), existing: [written2])
        XCTAssertEqual(reopened.updates.map(\.block.title), ["Sketch the next chapter"])
        XCTAssertEqual(CalendarLink.eventTitle(for: done[0]), "✓ Sketch the next chapter")
        XCTAssertEqual(CalendarLink.eventTitle(for: open[0]), "Sketch the next chapter")
        XCTAssertEqual(CalendarLink.removingDonePrefix("✓ Sketch"), "Sketch")
        XCTAssertEqual(CalendarLink.removingDonePrefix("Sketch"), "Sketch")
        XCTAssertTrue(CalendarLink.hasDonePrefix("✓ Sketch"))
    }

    func testCompletedTaskWithoutTimeOrEstimateStillHasNoEvent() {
        XCTAssertTrue(desired([task(time: "", completed: true), task("t2", minutes: nil, completed: true)], includeCompleted: true).isEmpty)
        var heading = task("h"); heading["is_heading"] = .bool(true)
        XCTAssertTrue(desired([heading], includeCompleted: true).isEmpty)
    }

    func testDeletingTheEventOfACompletedTaskLeavesTheTaskAsItWas() {
        let done = [task(completed: true)]
        let blocks = desired(done, includeCompleted: true)
        let plan = CalendarBlocks.plan(desired: blocks, existing: [])
        let ledger = CalendarLink.Ledger().recording(plan: plan, desired: blocks, created: ["t1": "ev0"])
        XCTAssertTrue(reconcile(done, [], ledger).isEmpty)
    }

    // MARK: Idempotence and two devices

    func testApplyingTheSameChangeTwiceIsNoChange() {
        let tasks = [task()]
        let (events, ledger) = written(tasks)
        let moved = [shifted(events[0], start: 60, end: 60)]
        let result = reconcile(tasks, moved, ledger)
        let once = CalendarLink.applying(result.actions, to: tasks)
        let twice = CalendarLink.applying(result.actions, to: once)
        XCTAssertEqual(once, twice)
        // Reconciling again against the already-updated task yields nothing, even with the old ledger.
        XCTAssertTrue(reconcile(once, moved, ledger).isEmpty)
        // Same for a deletion.
        let gone = reconcile(tasks, [], ledger)
        let unscheduled = CalendarLink.applying(gone.actions, to: tasks)
        XCTAssertEqual(unscheduled, CalendarLink.applying(gone.actions, to: unscheduled))
        XCTAssertTrue(reconcile(unscheduled, [], ledger).isEmpty)
    }

    func testTwoDevicesSeeingTheSameMoveConverge() {
        let tasks = [task()]
        let (events, ledger) = written(tasks)
        let moved = [shifted(events[0], start: 60, end: 60)]
        // Mac and iPhone hold the same ledger (both saw the event as Taskfold wrote it).
        let mac = reconcile(tasks, moved, ledger)
        let phoneBeforeSync = reconcile(tasks, moved, ledger)
        XCTAssertEqual(mac.actions, phoneBeforeSync.actions, "both compute the same write")
        let macTasks = CalendarLink.applying(mac.actions, to: tasks)
        XCTAssertEqual(macTasks, CalendarLink.applying(phoneBeforeSync.actions, to: tasks))
        // The phone gets the synced task first: its own reconcile finds nothing to do and adopts the event.
        let phoneAfterSync = reconcile(macTasks, moved, ledger)
        XCTAssertTrue(phoneAfterSync.isEmpty)
        XCTAssertEqual(phoneAfterSync.ledger.entries["ev0"]?.start, moved[0].start)
        XCTAssertTrue(CalendarBlocks.plan(desired: desired(macTasks), existing: moved).isEmpty)
    }

    func testTwoDevicesSeeingTheSameDeletionConverge() {
        let tasks = [task()]
        let (_, ledger) = written(tasks)
        let mac = reconcile(tasks, [], ledger)
        let phone = reconcile(CalendarLink.applying(mac.actions, to: tasks), [], ledger)
        XCTAssertTrue(phone.isEmpty)
        XCTAssertNil(phone.ledger.entries["ev0"])
    }

    // MARK: Duplicates, unknowns

    func testOnlyTheSurvivingDuplicateIsRead() {
        let tasks = [task()]
        let (events, ledger) = written(tasks)
        let keeper = events[0]
        let stray = event("zz", from: keeper.start.addingTimeInterval(7200), to: keeper.end.addingTimeInterval(7200), created: now.addingTimeInterval(60))
        XCTAssertTrue(reconcile(tasks, [keeper, stray], ledger).isEmpty, "the newer duplicate is about to be deleted by the sync, not read")
    }

    func testEventsForUnknownOrNonTaskRowsAreIgnored() {
        let tasks = [task()]
        let (events, ledger) = written(tasks)
        let orphan = event("o1", taskID: "ghost", from: at(day, "10:00"), to: at(day, "10:30"))
        XCTAssertTrue(reconcile(tasks, events + [orphan], ledger).isEmpty)
        var heading = task("t1"); heading["is_heading"] = .bool(true)
        XCTAssertTrue(reconcile([heading], [shifted(events[0], start: 60, end: 60)], ledger).isEmpty)
    }

    func testSeveralChangesGetOneToast() {
        let tasks = [task("t1"), task("t2", title: "Second", time: "11:00")]
        let (events, ledger) = written(tasks)
        let result = reconcile(tasks, events.map { shifted($0, start: 30, end: 30) }, ledger)
        XCTAssertEqual(result.actions.count, 2)
        XCTAssertEqual(result.message, "Updated 2 tasks from Calendar")
        XCTAssertNil(CalendarLink.Reconciliation(actions: [], ledger: CalendarLink.Ledger()).message)
    }

    func testLedgerSurvivesEncoding() throws {
        let (_, ledger) = written([task()])
        let data = try JSONEncoder().encode(ledger)
        XCTAssertEqual(try JSONDecoder().decode(CalendarLink.Ledger.self, from: data), ledger)
    }

    func testLedgerForgetsDeletedAndRecordsKeptEvents() {
        let blocks = desired([task()])
        var plan = CalendarBlocks.Plan()
        plan.deletes = ["old"]
        plan.keep = ["t1": "ev0"]
        let ledger = CalendarLink.Ledger(entries: ["old": CalendarLink.Written(blocks[0])]).recording(plan: plan, desired: blocks, created: [:])
        XCTAssertNil(ledger.entries["old"])
        XCTAssertEqual(ledger.entries["ev0"]?.start, blocks[0].start, "an unchanged event gets a baseline")
    }

    // MARK: DST and zones

    func testMovesAcrossTheSpringForwardGapUseRealTime() {
        let dstWindow = DateInterval(start: at("2026-03-28", "00:00"), end: at("2026-04-05", "00:00"))
        let t = [task(day: "2026-03-29", time: "01:30")]
        let blocks = CalendarBlocks.blocks(from: t, window: dstWindow, calendar: c)
        XCTAssertEqual(blocks.count, 1)
        let ev = CalendarBlocks.Event(identifier: "d1", taskID: "t1", title: blocks[0].title, start: blocks[0].start, end: blocks[0].end, created: nil)
        let ledger = CalendarLink.Ledger(entries: ["d1": CalendarLink.Written(blocks[0])])
        let moved = shifted(ev, start: 60, end: 60)   // +60 real minutes from 01:30 CET is 03:30 CEST
        let result = CalendarLink.reconcile(tasks: t, events: [moved], ledger: ledger, window: dstWindow, calendar: c)
        XCTAssertEqual(result.actions.first?.message, "Moved to 03:30 from Calendar")
        let updated = CalendarLink.applying(result.actions, to: t)
        XCTAssertEqual(updated[0].string("due_time"), "03:30")
        XCTAssertEqual(TaskPlanning.start(updated[0], calendar: c), blocks[0].start.addingTimeInterval(3600))
        XCTAssertTrue(CalendarBlocks.plan(desired: CalendarBlocks.blocks(from: updated, window: dstWindow, calendar: c), existing: [moved]).isEmpty)
        XCTAssertTrue(CalendarLink.reconcile(tasks: updated, events: [moved], ledger: result.ledger, window: dstWindow, calendar: c).isEmpty, "the echo is silent")
    }

    func testFixedTimeZoneTaskKeepsItsZone() {
        var t = task(time: "09:00")
        t["time_zone"] = .string("America/New_York")
        t["scheduled_at"] = .string(ISO8601DateFormatter().string(from: TaskPlanning.start(t, calendar: c)!))
        let blocks = desired([t])
        XCTAssertEqual(blocks.count, 1)
        let ev = CalendarBlocks.Event(identifier: "z1", taskID: "t1", title: blocks[0].title, start: blocks[0].start, end: blocks[0].end, created: nil)
        let ledger = CalendarLink.Ledger(entries: ["z1": CalendarLink.Written(blocks[0])])
        let result = reconcile([t], [shifted(ev, start: 30, end: 30)], ledger)
        let updated = CalendarLink.applying(result.actions, to: [t])
        XCTAssertEqual(updated[0].string("time_zone"), "America/New_York")
        XCTAssertEqual(TaskPlanning.start(updated[0], calendar: c), blocks[0].start.addingTimeInterval(1800))
    }
}
