import XCTest
@testable import TaskfoldCore

/// Craft moments (Core/CraftMoments.swift): when the ring closes, what "Day done" says, the fold's motion under Reduce Motion,
/// and the empty Today's words. Acceptance checks 1, 2, 4 and 5 of design review phase 11, section 7.
final class CraftMomentsTests: XCTestCase {
    func cal() -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Copenhagen")!; return c }
    let hours = WorkingHours(start: 540, end: 990, weekdays: Set(1...7))
    var thursday: Date { Dates.parse("2026-12-03", calendar: cal())! }
    func task(_ id: String, minutes: Int? = nil, date: String = "2026-12-03", time: String? = nil, done: Bool = false) -> Record {
        var row = Record.task(user: "owner", createdAt: "2026-12-01T09:00:00Z")
        row["id"] = .string(id); row["title"] = .string("Task " + id); row["project_id"] = .string("work")
        row["due_date"] = .string(date)
        if let time { row["due_time"] = .string(time) }
        if let minutes { row["duration_minutes"] = .number(Double(minutes)) }
        if done { row["completed"] = .bool(true); row["completed_at"] = .string("2026-12-03T10:00:00Z") }
        return row
    }
    func ring(_ tasks: [Record]) -> TodayRing { DayPlan.todayRing(tasks, events: [], on: thursday, hours: hours, calendar: cal()) }

    // MARK: Day done

    func testDayIsNotDoneWhileATaskIsOpen() {
        XCTAssertNil(CraftMoments.dayDone(ring([task("a", minutes: 60, done: true), task("b", minutes: 30)])))
        XCTAssertNil(CraftMoments.dayDone(ring([])), "an empty day is not a finished day")
    }
    func testDayDoneFigureLine() throws {
        let done = try XCTUnwrap(CraftMoments.dayDone(ring([task("a", minutes: 60, done: true), task("b", minutes: 90, done: true), task("c", minutes: 120, done: true)])))
        XCTAssertEqual(done.lead, "Day done")
        XCTAssertEqual(done.rest, " · 4h 30m planned, 4h 30m done")
        XCTAssertEqual(done.spoken, "Day done. 4 hours 30 minutes planned, 4 hours 30 minutes done")
    }
    func testDayDoneWithoutEstimatesCountsTasks() throws {
        XCTAssertEqual(try XCTUnwrap(CraftMoments.dayDone(ring([task("a", done: true)]))).rest, " · 1 task done")
        XCTAssertEqual(try XCTUnwrap(CraftMoments.dayDone(ring([task("a", done: true), task("b", done: true)]))).rest, " · 2 tasks done")
    }

    // MARK: Tomorrow

    func testTomorrowLineNamesTheFirstTimedTask() {
        let tasks = [task("a", date: "2026-12-04", time: "11:30"), task("b", date: "2026-12-04", time: "09:00"), task("c", date: "2026-12-04"), task("d", date: "2026-12-04"),
                     task("later", date: "2026-12-05", time: "08:00"), task("gone", date: "2026-12-04", done: true)]
        let line = CraftMoments.tomorrowLine(tasks, now: thursday.addingTimeInterval(16 * 3600), calendar: cal(), locale: Locale(identifier: "en_GB"))
        XCTAssertEqual(line, "Tomorrow: 4 tasks, first at 9:00.")
    }
    func testTomorrowLineWithoutATimeOrWithNothing() {
        let now = thursday.addingTimeInterval(16 * 3600)
        XCTAssertEqual(CraftMoments.tomorrowLine([task("a", date: "2026-12-04")], now: now, calendar: cal()), "Tomorrow: 1 task.")
        XCTAssertEqual(CraftMoments.tomorrowLine([], now: now, calendar: cal()), "Nothing is planned for tomorrow yet.")
    }

    // MARK: Once a day, sound, precedence (acceptance 1 and 4)

    func testTheRingClosesOnceADay() {
        let first = CraftMoments.ringClose(isDone: true, today: "2026-12-03", lastClosedDay: nil, soundEnabled: true)
        XCTAssertEqual(first, CraftMoments.RingClose(animate: true, sound: true, goalToastDelay: 2))
        XCTAssertNil(CraftMoments.ringClose(isDone: true, today: "2026-12-03", lastClosedDay: "2026-12-03", soundEnabled: true), "another completion the same day does not replay it")
        XCTAssertNotNil(CraftMoments.ringClose(isDone: true, today: "2026-12-04", lastClosedDay: "2026-12-03", soundEnabled: true), "the next day it can close again")
    }
    // MARK: Derived from state: no completion path involved

    func testStateTransitionClosesTheRingWhateverCompletedTheTask() {
        let before = ring([task("a", minutes: 60, done: true), task("b", minutes: 30)])
        let after = ring([task("a", minutes: 60, done: true), task("b", minutes: 30, done: true)])
        let close = CraftMoments.ringClose(previous: before, previousDay: "2026-12-03", current: after, today: "2026-12-03", lastClosedDay: nil, soundEnabled: true, appActive: true)
        XCTAssertEqual(close, CraftMoments.RingClose(animate: true, sound: true, goalToastDelay: 2))
        XCTAssertEqual(CraftMoments.ringClose(previous: before, previousDay: "2026-12-03", current: after, today: "2026-12-03", lastClosedDay: nil, soundEnabled: false, appActive: true)?.sound, false, "sound off: no cue")
    }
    func testOpeningTheAppOnADoneDayDoesNotPlayIt() {
        let done = ring([task("a", minutes: 60, done: true)])
        XCTAssertNil(CraftMoments.ringClose(previous: nil, previousDay: nil, current: done, today: "2026-12-03", lastClosedDay: nil, soundEnabled: true, appActive: true), "no baseline yet")
        XCTAssertNil(CraftMoments.ringClose(previous: ring([]), previousDay: "2026-12-03", current: done, today: "2026-12-03", lastClosedDay: nil, soundEnabled: true, appActive: true), "an empty day that fills on load is not a close")
        XCTAssertNil(CraftMoments.ringClose(previous: ring([task("a", minutes: 60)]), previousDay: "2026-12-02", current: done, today: "2026-12-03", lastClosedDay: nil, soundEnabled: true, appActive: true), "a baseline from yesterday does not count")
    }
    func testStateTransitionPlaysOnlyWhileActiveAndOncePerDay() {
        let before = ring([task("a", minutes: 60)]), after = ring([task("a", minutes: 60, done: true)])
        XCTAssertNil(CraftMoments.ringClose(previous: before, previousDay: "2026-12-03", current: after, today: "2026-12-03", lastClosedDay: nil, soundEnabled: true, appActive: false))
        XCTAssertNil(CraftMoments.ringClose(previous: before, previousDay: "2026-12-03", current: after, today: "2026-12-03", lastClosedDay: "2026-12-03", soundEnabled: true, appActive: true))
        XCTAssertNil(CraftMoments.ringClose(previous: after, previousDay: "2026-12-03", current: after, today: "2026-12-03", lastClosedDay: nil, soundEnabled: true, appActive: true), "staying done is not a transition")
        XCTAssertNil(CraftMoments.ringClose(previous: before, previousDay: "2026-12-03", current: before, today: "2026-12-03", lastClosedDay: nil, soundEnabled: true, appActive: true))
    }

    func testNothingClosesWhileTasksAreOpen() {
        XCTAssertNil(CraftMoments.ringClose(isDone: false, today: "2026-12-03", lastClosedDay: nil, soundEnabled: true))
        XCTAssertNil(CraftMoments.ringClose(isDone: true, today: "", lastClosedDay: nil, soundEnabled: true))
    }
    func testNoSoundWhenTheSettingIsOff() throws {
        let close = try XCTUnwrap(CraftMoments.ringClose(isDone: true, today: "2026-12-03", lastClosedDay: nil, soundEnabled: false))
        XCTAssertFalse(close.sound)
        XCTAssertTrue(close.animate, "the ring still closes; only the cue stays quiet")
    }
    func testTheGoalToastWaitsTwoSecondsWhenTheRingCloses() throws {
        XCTAssertEqual(try XCTUnwrap(CraftMoments.ringClose(isDone: true, today: "2026-12-03", lastClosedDay: nil, soundEnabled: true)).goalToastDelay, 2)
        XCTAssertEqual(CraftMoments.ringCloseKey(account: "u1"), "lastRingClose.u1")
    }

    // MARK: Motion (acceptance 2)

    func testFoldRotatesAboutTheTopEdgeInMotion() {
        let plan = CraftMoments.foldPlan(reduceMotion: false)
        XCTAssertEqual(plan.kind, .rotate)
        XCTAssertEqual(plan.duration, 0.26, accuracy: 0.0001)
        XCTAssertEqual(plan.perspective, 400)
        XCTAssertEqual(plan.angle(at: 0), 0)
        XCTAssertEqual(plan.angle(at: 1), -90)
        XCTAssertLessThan(plan.angle(at: 0.5), 0)
        XCTAssertGreaterThan(plan.angle(at: 0.5), -45, "eased in: slower at first")
    }
    func testReduceMotionFoldIsAFadeWithNoRotationAtHalf() {
        let plan = CraftMoments.foldPlan(reduceMotion: true)
        XCTAssertEqual(plan.kind, .fade)
        XCTAssertEqual(plan.duration, 0.15, accuracy: 0.0001)
        XCTAssertEqual(plan.angle(at: 0.5), 0, "a snapshot at 50% shows no rotation transform")
        XCTAssertEqual(plan.angle(at: 1), 0)
    }
    func testRingCloseUsesNoMovementWithReduceMotion() {
        let moving = CraftMoments.ringClosePlan(reduceMotion: false)
        XCTAssertTrue(moving.usesMovement)
        XCTAssertEqual(moving.closeDuration, 0.6, accuracy: 0.0001)
        XCTAssertEqual(moving.checkDuration, 0.3, accuracy: 0.0001)
        XCTAssertEqual(moving.checkDelay, moving.closeDuration, "the check is drawn after the ring closes")
        let still = CraftMoments.ringClosePlan(reduceMotion: true)
        XCTAssertFalse(still.usesMovement)
        XCTAssertLessThan(still.closeDuration, moving.closeDuration)
    }

    // MARK: An empty Today (acceptance 5)

    func testEmptyTodayShowsTheInboxLineOnlyWithInboxTasks() {
        let none = CraftMoments.emptyToday(inboxCount: 0, somedayCount: 0)
        XCTAssertEqual(none.title, "A clear day.")
        XCTAssertEqual(none.line, "Nothing is due.")
        XCTAssertFalse(none.offersInbox)
        XCTAssertFalse(none.offersSomeday)
        XCTAssertEqual(CraftMoments.emptyToday(inboxCount: 1, somedayCount: 0).line, "Nothing is due. 1 task in Inbox is waiting for a day.")
        let two = CraftMoments.emptyToday(inboxCount: 2, somedayCount: 3)
        XCTAssertEqual(two.line, "Nothing is due. 2 tasks in Inbox are waiting for a day.")
        XCTAssertTrue(two.offersInbox)
        XCTAssertTrue(two.offersSomeday)
    }
}
