import XCTest
@testable import TaskfoldCore

/// The platform glue of the two-way Calendar link (Phase 11.3): `CalendarBlocksController` reads the marked events, lets
/// `CalendarLink.reconcile` decide, applies the actions through a closure, and only then stores the ledger. The pure rules are in
/// `CalendarLinkTests`; these tests use the fake calendar from `CalendarBlocksTests`. Identical in the iOS and Mac repositories.
final class CalendarLinkGlueTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Copenhagen")!; return c
    }()
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: 14, hour: 10))! }
    private func task(_ id: String, title: String = "Write report", time: String = "09:00", minutes: Int = 30, completed: Bool = false) -> Record {
        Record(["id": .string(id), "title": .string(title), "due_date": .string("2026-11-15"), "due_time": .string(time), "completed": .bool(completed), "duration_minutes": .number(Double(minutes))])
    }

    /// What the app would hold: the tasks, and every batch of actions the glue applied.
    @MainActor final class App {
        var tasks: [Record]
        var applied: [[CalendarLink.Action]] = []
        var accept = true
        init(_ tasks: [Record]) { self.tasks = tasks }
        func apply(_ actions: [CalendarLink.Action]) -> Bool {
            applied.append(actions)
            guard accept else { return false }
            tasks = CalendarLink.applying(actions, to: tasks)
            return true
        }
    }

    @MainActor private func make(_ tasks: [Record], fake: CalendarBlocksTests.Fake = .init()) async -> (CalendarBlocksController, CalendarBlocksTests.Fake, App, () -> Void) {
        let name = "calendar-link-" + UUID().uuidString, defaults = UserDefaults(suiteName: name)!
        let controller = CalendarBlocksController(store: fake, defaults: defaults)
        let app = App(tasks)
        controller.bind(account: "owner")
        controller.configureLink(tasks: { app.tasks }, apply: { app.apply($0) })
        await controller.enable()
        return (controller, fake, app, { defaults.removePersistentDomain(forName: name) })
    }

    @MainActor func testEventMovedInCalendarUpdatesTheTaskOnceAndEchoesNothing() async throws {
        let (controller, fake, app, cleanup) = await make([task("a")]); defer { cleanup() }
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)           // writes the event, records the ledger
        var writes = await fake.writes
        XCTAssertEqual(writes, 1); XCTAssertTrue(app.applied.isEmpty)
        await fake.shift(taskID: "a", minutes: 60)                                       // moved in another app
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)
        XCTAssertEqual(app.applied.count, 1, "One undo group")
        XCTAssertEqual(app.applied[0].map(\.kind), [.moved])
        XCTAssertEqual(app.applied[0][0].message, "Moved to 10:00 from Calendar")
        XCTAssertEqual(app.tasks[0].string("due_time"), "10:00")
        writes = await fake.writes
        XCTAssertEqual(writes, 1, "No second calendar write: the task now matches the event")
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)           // the notification Taskfold's own work causes
        XCTAssertEqual(app.applied.count, 1)
        writes = await fake.writes
        XCTAssertEqual(writes, 1)
        XCTAssertEqual(controller.ledger.entries.count, 1)
        XCTAssertEqual(controller.ledger.entries.values.first?.slot, CalendarLink.slot(of: app.tasks[0], calendar: calendar))
    }

    @MainActor func testEventDeletedInCalendarUnschedulesButKeepsTheTask() async throws {
        let (controller, fake, app, cleanup) = await make([task("a")]); defer { cleanup() }
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)
        await fake.delete(taskID: "a")
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)
        XCTAssertEqual(app.applied.count, 1)
        XCTAssertEqual(app.applied[0][0].kind, .unscheduled)
        XCTAssertEqual(app.applied[0][0].message, "Unscheduled \u{2018}Write report\u{2019} (event removed)")
        XCTAssertEqual(app.tasks.count, 1, "The task is never deleted")
        XCTAssertEqual(app.tasks[0].string("due_date"), "2026-11-15")
        XCTAssertTrue(app.tasks[0].string("due_time").isEmpty)
        let count = await fake.count("taskfold")
        XCTAssertEqual(count, 0, "An unscheduled task has no block to rewrite")
    }

    @MainActor func testLedgerIsStoredOnlyAfterTheActionsWereApplied() async throws {
        let (controller, fake, app, cleanup) = await make([task("a")]); defer { cleanup() }
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)
        let before = controller.ledger
        await fake.shift(taskID: "a", minutes: 60)
        app.accept = false                                                               // the store refused the change
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)
        XCTAssertEqual(app.applied.count, 1)
        XCTAssertEqual(controller.ledger, before, "Nothing was applied, so the ledger stays")
        XCTAssertEqual(app.tasks[0].string("due_time"), "09:00")
        app.accept = true
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)           // the next read decides again
        XCTAssertEqual(app.applied.count, 2)
        XCTAssertEqual(app.tasks[0].string("due_time"), "10:00")
        XCTAssertNotEqual(controller.ledger, before)
    }

    @MainActor func testFailedReadSkipsReconcileAndNeverReadsAsDeletion() async throws {
        let (controller, fake, app, cleanup) = await make([task("a")]); defer { cleanup() }
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)
        let ledger = controller.ledger
        await fake.setFailReads(true)
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)
        XCTAssertTrue(app.applied.isEmpty, "A read that failed says nothing about the calendar")
        XCTAssertEqual(controller.ledger, ledger)
        await fake.setFailReads(false)
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)
        XCTAssertTrue(app.applied.isEmpty, "The event is still there, so nothing was deleted")
        XCTAssertEqual(app.tasks[0].string("due_time"), "09:00")
    }

    @MainActor func testTaskChangedHereWinsOverAMovedEvent() async throws {
        let (controller, fake, app, cleanup) = await make([task("a")]); defer { cleanup() }
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)
        await fake.shift(taskID: "a", minutes: 60)                                       // moved in Calendar...
        app.tasks[0] = task("a", time: "13:00")                                          // ...and, before the read, in Taskfold
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)
        XCTAssertTrue(app.applied.isEmpty)
        XCTAssertEqual(app.tasks[0].string("due_time"), "13:00")
        let start = await fake.items.first?.start
        XCTAssertEqual(start, calendar.date(from: DateComponents(year: 2026, month: 11, day: 15, hour: 13)), "The event follows the task")
    }

    @MainActor func testChangeBurstsCollapseIntoOneReadAfterTheDebounce() async throws {
        let (controller, fake, app, cleanup) = await make([task("a")]); defer { cleanup() }
        controller.debounce = .milliseconds(60)
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)
        let baseline = await fake.reads
        for _ in 0..<6 { controller.calendarDidChange() }
        var reads = await fake.reads
        XCTAssertEqual(reads, baseline, "Nothing is read until the changes settle")
        try await Task.sleep(for: .milliseconds(400))
        reads = await fake.reads
        XCTAssertEqual(reads - baseline, 2, "One pass: one read-back and one read for the write")
    }

    @MainActor func testCompletedTaskKeepsItsEventWithPrefixAndReopeningRemovesIt() async throws {
        let (controller, fake, app, cleanup) = await make([task("a")]); defer { cleanup() }
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)
        app.tasks[0] = task("a", completed: true)
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)
        var title = await fake.titleOf(taskID: "a"), items = await fake.items
        XCTAssertEqual(title, "✓ Write report")
        XCTAssertEqual(items[0].start, calendar.date(from: DateComponents(year: 2026, month: 11, day: 15, hour: 9)), "The time is unchanged")
        XCTAssertTrue(app.applied.isEmpty)
        app.tasks[0] = task("a")
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)
        title = await fake.titleOf(taskID: "a"); items = await fake.items
        XCTAssertEqual(title, "Write report")
        XCTAssertEqual(items.count, 1)
    }

    @MainActor func testChosenCalendarGoneFallsBackToTaskfoldWithOneNotice() async throws {
        let (controller, fake, app, cleanup) = await make([task("a")]); defer { cleanup() }
        await controller.chooseCalendar("work")
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)
        var work = await fake.count("work")
        XCTAssertEqual(work, 1); XCTAssertNil(controller.fallbackNotice)
        await fake.setGone("work")
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)
        XCTAssertEqual(controller.fallbackNotice, "Your chosen calendar isn\u{2019}t available, so blocks went to Taskfold")
        let taskfold = await fake.count("taskfold")
        XCTAssertEqual(taskfold, 1)
        XCTAssertTrue(app.applied.isEmpty, "Starting over in another calendar is not a deletion")
        controller.clearFallbackNotice()
        await controller.sync(tasks: app.tasks, now: now, calendar: calendar)
        XCTAssertNil(controller.fallbackNotice, "Said once")
        work = await fake.count("work")
        XCTAssertEqual(work, 1, "Events in the old calendar are left alone")
    }
}
