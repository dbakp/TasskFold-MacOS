import XCTest
@testable import TaskfoldCore

/// Your day at a glance (Core/Briefing.swift): when each card shows, what it says, the drop rule and "Not today".
final class BriefingTests: XCTestCase {
    let account = "owner"
    let thu = "2026-12-03"
    let en = Locale(identifier: "en_GB")
    var calendar: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Copenhagen")!; return c }
    func at(_ day: String, _ hhmm: String) -> Date {
        let c = calendar, parts = hhmm.split(separator: ":").map { Int($0)! }
        return c.date(from: DateComponents(timeZone: c.timeZone, year: Int(day.prefix(4)), month: Int(day.dropFirst(5).prefix(2)), day: Int(day.suffix(2)), hour: parts[0], minute: parts[1]))!
    }
    func task(_ id: String, minutes: Int? = nil, priority: Int = 4, date: String? = nil, created: String = "2026-11-01T09:00:00Z", extra: [String: JSON] = [:]) -> Record {
        var row = Record.task(user: account, createdAt: created)
        row["id"] = .string(id); row["title"] = .string("Task " + id); row["priority"] = .number(Double(priority))
        row["due_date"] = .string(date ?? thu)
        if let minutes { row["duration_minutes"] = .number(Double(minutes)) }
        for (key, value) in extra { row[key] = value }
        return row
    }
    func meeting(_ id: String, _ from: String, _ to: String, allDay: Bool = false) -> PlannerEvent {
        PlannerEvent(id: id, calendarID: "work", title: id, start: at(thu, from), end: at(thu, to), allDay: allDay)
    }
    func marker(_ key: String, user: String = "owner") -> Record { Record(["id": .string(key), "user_id": .string(user), "ids": .array([])]) }

    /// Three meetings (150 minutes) against 9:00 to 17:00: 5h 30m free.
    var meetings: [PlannerEvent] { [meeting("a", "09:30", "10:00"), meeting("b", "11:00", "12:30"), meeting("c", "15:30", "16:00")] }
    func inputs(_ time: String, tasks: [Record]? = nil, events: [PlannerEvent]? = nil, connected: Bool = true, state: DayPlanState? = nil, dismissed: Bool = false,
                vacation: Bool = false, done: Int = 0, hours: WorkingHours? = WorkingHours(), shared: Set<String> = [], day: String? = nil) -> Briefing.Inputs {
        let today = day ?? thu
        return Briefing.Inputs(tasks: tasks ?? [task("a", minutes: 60), task("b", minutes: 45)], events: events ?? meetings, calendarConnected: connected, hours: hours,
                               state: state ?? DayPlanState(today: today), dismissed: dismissed, vacation: vacation, completedToday: done, sharedTaskIDs: shared,
                               now: at(today, time), calendar: calendar, locale: en)
    }
    func outcome(_ time: String, tasks: [Record]? = nil, events: [PlannerEvent]? = nil, connected: Bool = true, state: DayPlanState? = nil, dismissed: Bool = false,
                 vacation: Bool = false, done: Int = 0, hours: WorkingHours? = WorkingHours(), shared: Set<String> = []) -> Briefing.Outcome {
        Briefing.outcome(inputs(time, tasks: tasks, events: events, connected: connected, state: state, dismissed: dismissed, vacation: vacation, done: done, hours: hours, shared: shared))
    }

    // MARK: Acceptance 1: when the morning card shows, and "Not today"

    func testMorningCardShowsAtEightAndNotAfterTwelve() {
        // Hours 8 to 16: the midpoint is 12:00, so noon is the cut-off.
        let eight = WorkingHours(start: 8 * 60, end: 16 * 60)
        XCTAssertNotNil(outcome("08:00", hours: eight).morning)
        XCTAssertNotNil(outcome("11:59", hours: eight).morning)
        XCTAssertEqual(outcome("12:00", hours: eight), .hidden(.pastMorning))
        XCTAssertEqual(outcome("12:30", hours: eight), .hidden(.pastMorning))
        // Without working hours the cut-off is noon.
        XCTAssertNotNil(outcome("11:59", hours: nil).morning)
        XCTAssertEqual(outcome("12:30", hours: nil), .hidden(.pastMorning))
        // Hours 9 to 17: the midpoint, 13:00, is later than noon, so it is the cut-off.
        XCTAssertNotNil(outcome("12:30").morning)
        XCTAssertEqual(outcome("13:00"), .hidden(.pastMorning))
    }
    func testACardNeverShowsOnAnAlreadyPlannedDay() {
        var state = DayPlanState(today: thu); state.planned = true; state.plannedIDs = ["a"]
        XCTAssertEqual(outcome("08:00", state: state), .hidden(.planned))
    }
    func testALaterWorkingDayMidpointKeepsTheCardPastNoon() {
        let late = WorkingHours(start: 10 * 60, end: 20 * 60)   // midpoint 15:00
        XCTAssertNotNil(outcome("12:30", hours: late).morning)
        XCTAssertNotNil(outcome("14:59", hours: late).morning)
        XCTAssertEqual(outcome("15:00", hours: late), .hidden(.pastMorning))
        let early = WorkingHours(start: 6 * 60, end: 14 * 60)   // midpoint 10:00, noon is later
        XCTAssertNotNil(outcome("11:59", hours: early).morning)
        XCTAssertEqual(outcome("12:00", hours: early), .hidden(.pastMorning))
    }
    func testNotTodayStaysDismissedUntilTomorrow() {
        XCTAssertEqual(outcome("08:00", dismissed: true), .hidden(.dismissed))
        // The marker is per day: yesterday's row does not hide today's card.
        let rows = [marker(Briefing.dismissKey("2026-12-02"))]
        XCTAssertFalse(Briefing.dismissed(rows: rows, account: account, today: thu))
        XCTAssertTrue(Briefing.dismissed(rows: rows + [marker(Briefing.dismissKey(thu))], account: account, today: thu))
        XCTAssertFalse(Briefing.dismissed(rows: [marker(Briefing.dismissKey(thu), user: "other")], account: account, today: thu), "another account's row never counts")
        XCTAssertFalse(Briefing.dismissed(rows: [marker(Briefing.dismissKey(thu))], account: "", today: thu))
        XCTAssertNotNil(Briefing.outcome(inputs("08:00", day: "2026-12-04")).morning, "the next day brings the card back")
    }
    func testMarkDismissedWritesOneRowAndRemovesExpiredOnes() throws {
        let key = Briefing.dismissKey(thu)
        let first = try Briefing.markDismissed(rows: [], account: account, today: thu)
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(first[0].table, "view_orders"); XCTAssertEqual(first[0].recordID, key); XCTAssertEqual(first[0].method, "POST")
        XCTAssertEqual(first[0].fields["user_id"], .string(account)); XCTAssertEqual(first[0].fields["ids"], .array([]))
        XCTAssertEqual(try Briefing.markDismissed(rows: [marker(key)], account: account, today: thu), [], "an existing marker is not written again")
        let old = Briefing.dismissKey("2026-12-01"), future = Briefing.dismissKey("2026-12-09")
        let cleaned = try Briefing.markDismissed(rows: [marker(old), marker(future), marker(old, user: "other"), marker("planning:day:2026-12-01")], account: account, today: thu)
        XCTAssertEqual(cleaned.map(\.method), ["DELETE", "POST"])
        XCTAssertEqual(cleaned[0].recordID, old, "only this account's earlier brief rows are removed; other markers and other days stay")
        XCTAssertThrowsError(try Briefing.markDismissed(rows: [], account: "", today: thu))
        XCTAssertThrowsError(try Briefing.markDismissed(rows: [marker(key, user: "other")], account: account, today: thu))
    }
    func testTheMarkerKeyIsOneSharedKeyAndNotAPlanningListKey() {
        XCTAssertEqual(Briefing.dismissKey(thu), "planning:brief:2026-12-03")
        XCTAssertTrue(Planning.isPlanningKey(Briefing.dismissKey(thu)))
        XCTAssertLessThanOrEqual(Briefing.dismissKey(thu).utf8.count, Planning.maxKeyBytes)
        let state = DayPlan.state(rows: [marker(Briefing.dismissKey(thu))], account: account, today: thu)
        XCTAssertFalse(state.planned); XCTAssertFalse(state.shutDown); XCTAssertTrue(state.expiredKeys.isEmpty, "the day-plan state ignores brief rows")
        XCTAssertTrue(Planning.state(rows: [marker(Briefing.dismissKey(thu))], account: account, today: thu).expiredEveningKeys.isEmpty)
    }

    // MARK: Acceptance 2: the drop rule

    func testDropRulePicksTheOldestQualifyingTask() {
        let tasks = [task("new", date: "2026-11-20"), task("old", date: "2026-11-24"), task("oldest", date: "2026-11-10"), task("fresh", date: "2026-11-30"),
                     task("p2", priority: 2, date: "2026-10-01"), task("deadline", date: "2026-10-02", extra: ["deadline_date": .string("2026-12-20")]),
                     task("repeats", date: "2026-10-03", extra: ["is_recurring": .bool(true)]), task("today")]
        let drop = Briefing.dropCandidate(tasks, today: thu, calendar: calendar)
        XCTAssertEqual(drop?.taskID, "oldest")
        XCTAssertEqual(drop?.daysOverdue, 23)
        XCTAssertEqual(drop?.detail, "Overdue for 23 days")
    }
    func testDropRuleNeverPicksAPriorityOrADeadlineTask() {
        for priority in 1...3 { XCTAssertNil(Briefing.dropCandidate([task("p", priority: priority, date: "2026-11-01")], today: thu, calendar: calendar), "p\(priority)") }
        XCTAssertNil(Briefing.dropCandidate([task("d", date: "2026-11-01", extra: ["deadline_date": .string("2026-12-30")])], today: thu, calendar: calendar))
        // Even when it is the only overdue task, and even with a deadline in the past.
        XCTAssertNil(Briefing.dropCandidate([task("d", date: "2026-11-01", extra: ["deadline_date": .string("2026-11-02")])], today: thu, calendar: calendar))
        XCTAssertEqual(Briefing.dropCandidate([task("p", priority: 1, date: "2026-10-01"), task("plain", date: "2026-11-02")], today: thu, calendar: calendar)?.taskID, "plain")
    }
    func testDropRuleNeedsSevenDaysAndOrdinaryOpenWork() {
        XCTAssertNil(Briefing.dropCandidate([task("six", date: "2026-11-27")], today: thu, calendar: calendar), "6 days overdue is not enough")
        XCTAssertEqual(Briefing.dropCandidate([task("seven", date: "2026-11-26")], today: thu, calendar: calendar)?.daysOverdue, 7)
        var done = task("done", date: "2026-10-01"); done["completed"] = .bool(true)
        var heading = task("heading", date: "2026-10-01"); heading["is_heading"] = .bool(true)
        XCTAssertNil(Briefing.dropCandidate([done, heading, task("undated", date: "")], today: thu, calendar: calendar))
        XCTAssertNil(Briefing.dropCandidate([task("shared", date: "2026-10-01")], today: thu, excluding: ["shared"], calendar: calendar), "shared tasks keep their date for the team")
    }
    func testDropRuleTiesGoToTheEarlierCreatedThenTheSmallerID() {
        let tasks = [task("b", date: "2026-11-01", created: "2026-10-05T09:00:00Z"), task("a", date: "2026-11-01", created: "2026-10-06T09:00:00Z"), task("c", date: "2026-11-01", created: "2026-10-05T09:00:00Z")]
        XCTAssertEqual(Briefing.dropCandidate(tasks, today: thu, calendar: calendar)?.taskID, "b")
        XCTAssertEqual(Briefing.dropCandidate(tasks.reversed(), today: thu, calendar: calendar)?.taskID, "b", "the order of the list does not matter")
    }
    func testTheCardOffersAtMostOneDropAndHidesTheLineWhenNoneQualifies() {
        let both = [task("a", minutes: 30), task("x", date: "2026-11-20"), task("y", date: "2026-11-02")]
        XCTAssertEqual(outcome("08:00", tasks: both).morning?.drop?.taskID, "y")
        XCTAssertNil(outcome("08:00").morning?.drop)
        XCTAssertEqual(outcome("08:00", tasks: [task("y", date: "2026-11-02")], shared: ["y"]).morning?.drop, nil)
    }

    // MARK: Acceptance 3: the fit line

    func testFitLineSaysHowMuchRoomIsLeft() {
        // 5h 30m free; 4h 45m planned.
        let tasks = [task("a", minutes: 120), task("b", minutes: 90), task("c", minutes: 75)]
        let card = outcome("08:00", tasks: tasks).morning
        XCTAssertEqual(card?.plan.text, "3 planned, 4h 45m · fits with 45m to spare")
        XCTAssertEqual(card?.plan.tone, .normal)
        XCTAssertEqual(card?.plan.spoken, "3 planned, 4 hours 45 minutes, fits with 45 minutes to spare")
        XCTAssertEqual(card?.plan.segments.filter(\.strong).map(\.text), ["3 planned"])
    }
    func testFitLineTurnsAmberWhenPlannedTimeExceedsFreeTime() {
        let tasks = [task("a", minutes: 240), task("b", minutes: 90), task("c", minutes: 75)]   // 6h 45m against 5h 30m
        let plan = outcome("08:00", tasks: tasks).morning?.plan
        XCTAssertEqual(plan?.tone, .warning)
        XCTAssertEqual(plan?.text, "3 planned, 6h 45m · about 1h 15m more than your free time")
        XCTAssertEqual(plan?.spoken, "3 planned, 6 hours 45 minutes, about 1 hour 15 minutes more than your free time")
        XCTAssertEqual(plan?.segments.filter(\.alert).map(\.text), ["about 1h 15m more than your free time"], "only the overrun is drawn in amber")
        XCTAssertTrue(outcome("08:00", tasks: [task("a", minutes: 60)]).morning?.plan.segments.allSatisfy { !$0.alert } ?? false)
    }
    func testFitLineAtExactlyFullIsNotAmber() {
        let plan = outcome("08:00", tasks: [task("a", minutes: 330)]).morning?.plan
        XCTAssertEqual(plan?.tone, .normal); XCTAssertEqual(plan?.text, "1 planned, 5h 30m · fits exactly")
    }
    func testFitLineWithoutEstimatesOrWithSomeMissing() {
        XCTAssertEqual(outcome("08:00", tasks: [task("a"), task("b"), task("c")]).morning?.plan.text, "3 planned · no estimates yet")
        XCTAssertEqual(outcome("08:00", tasks: [task("a", minutes: 60), task("b")]).morning?.plan.text, "2 planned, 1h · fits with 4h 30m to spare · 1 without an estimate")
        XCTAssertEqual(outcome("08:00", tasks: [task("a", minutes: 60), task("b"), task("c")]).morning?.plan.text, "3 planned, 1h · fits with 4h 30m to spare · 2 without an estimate")
    }
    func testFitLineWithoutWorkingHoursOnlyStatesThePlannedTime() {
        XCTAssertEqual(outcome("08:00", tasks: [task("a", minutes: 60)], hours: nil).morning?.plan.text, "1 planned, 1h")
    }


    // MARK: The card and the Today ring never disagree

    /// The ring as Today draws it for the same day, events and hours.
    func ring(_ tasks: [Record], events: [PlannerEvent], connected: Bool, hours: WorkingHours? = WorkingHours()) -> TodayRing {
        DayPlan.todayRing(tasks, events: connected ? events : [], on: at(thu, "08:00"), hours: hours, calendar: calendar)
    }
    func assertAgrees(_ tasks: [Record], connected: Bool, hours: WorkingHours? = WorkingHours(), file: StaticString = #filePath, line: UInt = #line) {
        let card = outcome("08:00", tasks: tasks, connected: connected, hours: hours).morning
        let ring = ring(tasks, events: meetings, connected: connected, hours: hours)
        XCTAssertEqual(card?.plannedMinutes, ring.plannedMinutes, file: file, line: line)
        XCTAssertEqual(card?.freeMinutes, ring.hasWorkingHours ? ring.freeMinutes : nil, file: file, line: line)
        XCTAssertEqual(card?.overMinutes, ring.overMinutes, file: file, line: line)
        guard let free = card?.freeMinutes, let plan = card?.plan else { return }
        if ring.overMinutes > 0 {
            XCTAssertTrue(plan.text.contains("about \(DayPlan.duration(ring.overMinutes)) more than your free time"), plan.text, file: file, line: line)
            XCTAssertEqual(plan.tone, .warning, file: file, line: line)
        } else if free > ring.plannedMinutes, ring.plannedMinutes > 0 {
            XCTAssertTrue(plan.text.contains("fits with \(DayPlan.duration(free - ring.plannedMinutes)) to spare"), plan.text, file: file, line: line)
        }
        // The agenda's capacity is the ring's free time, with or without the calendar.
        let agenda = card?.agenda?.text ?? ""
        XCTAssertTrue(agenda.contains(connected ? "\(DayPlan.duration(free)) free" : "\(DayPlan.duration(free)) of working hours"), agenda, file: file, line: line)
    }
    func testCardFiguresEqualTheRingWithAndWithoutTheCalendarAndWhenOverbooked() {
        let fits = [task("a", minutes: 120), task("b", minutes: 90), task("c", minutes: 75)]
        let over = [task("a", minutes: 240), task("b", minutes: 90), task("c", minutes: 75)]
        assertAgrees(fits, connected: true)
        assertAgrees(fits, connected: false)
        assertAgrees(over, connected: true)
        assertAgrees(over, connected: false)
        assertAgrees([task("a"), task("b")], connected: true)
        // Hours that leave no free time, and a day with no hours at all.
        assertAgrees(fits, connected: true, hours: nil)
        XCTAssertEqual(outcome("08:00", tasks: fits, connected: false).morning?.agenda?.text, "8h of working hours")
        XCTAssertEqual(outcome("08:00", tasks: fits, connected: false).morning?.plan.text, "3 planned, 4h 45m · fits with 3h 15m to spare")
    }
    func testCardCountsTheSameTasksAsTheRingWhenSomeAreAlreadyDone() {
        var done = task("done", minutes: 60); done["completed"] = .bool(true)
        let tasks = [task("a", minutes: 60), task("b", minutes: 30), done]
        let card = outcome("08:00", tasks: tasks).morning
        let ring = ring(tasks, events: meetings, connected: true)
        XCTAssertEqual(card?.plannedMinutes, ring.plannedMinutes)
        XCTAssertEqual(card?.plan.text, "3 planned, 2h 30m · fits with 3h to spare")
    }

    // MARK: The agenda line

    func testAgendaLineCountsMeetingsAndFreeTime() {
        let line = outcome("08:00").morning?.agenda
        XCTAssertEqual(line?.text, "3 meetings, first at 9:30 · 5h 30m free")
        XCTAssertEqual(line?.spoken, "3 meetings, first at 9:30, 5 hours 30 minutes free")
        XCTAssertEqual(line?.segments.filter(\.strong).map(\.text), ["3 meetings", "5h 30m free"])
        XCTAssertEqual(outcome("08:00", events: [meeting("only", "10:00", "11:00")]).morning?.agenda?.text, "1 meeting, first at 10:00 · 7h free")
        XCTAssertEqual(outcome("08:00", events: []).morning?.agenda?.text, "No meetings · 8h free")
    }
    func testAllDayEventsAreNeitherMeetingsNorBusyTime() {
        let events = [meeting("holiday", "00:00", "23:59", allDay: true), meeting("call", "13:00", "14:00")]
        XCTAssertEqual(outcome("08:00", events: events).morning?.agenda?.text, "1 meeting, first at 13:00 · 7h free")
        XCTAssertEqual(outcome("08:00", events: [meeting("holiday", "00:00", "23:59", allDay: true)]).morning?.agenda?.text, "No meetings · 8h free")
    }
    func testOnlyTodaysEventsCount() {
        let other = PlannerEvent(id: "yesterday", calendarID: "w", title: "x", start: at("2026-12-02", "08:00"), end: at("2026-12-02", "09:00"))
        let next = PlannerEvent(id: "tomorrow", calendarID: "w", title: "x", start: at("2026-12-04", "08:00"), end: at("2026-12-04", "09:00"))
        XCTAssertEqual(outcome("08:00", events: [other, next] + meetings).morning?.agenda?.text, "3 meetings, first at 9:30 · 5h 30m free")
        XCTAssertEqual(outcome("08:00", events: [other, next]).morning?.agenda?.text, "No meetings · 8h free")
    }
    func testFirstMeetingIsTheEarliestNotTheFirstInTheList() {
        XCTAssertEqual(outcome("08:00", events: meetings.reversed()).morning?.agenda?.text, "3 meetings, first at 9:30 · 5h 30m free")
    }
    func testWithoutCalendarAccessTheAgendaFallsBackToWorkingHours() {
        let line = outcome("08:00", connected: false).morning?.agenda
        XCTAssertEqual(line?.text, "8h of working hours")
        XCTAssertEqual(line?.spoken, "8 hours of working hours")
        // Meetings are ignored without access, so the fit line uses the full day too.
        XCTAssertEqual(outcome("08:00", tasks: [task("a", minutes: 60)], connected: false).morning?.plan.text, "1 planned, 1h · fits with 7h to spare")
        XCTAssertNil(outcome("08:00", connected: false, hours: nil).morning?.agenda, "no calendar and no hours: no line")
    }
    func testTwelveHourLocalesKeepTheirClock() {
        var input = inputs("08:00"); input.locale = Locale(identifier: "en_US")
        let text = Briefing.outcome(input).morning?.agenda?.text ?? ""
        XCTAssertTrue(text.hasPrefix("3 meetings, first at 9:30"), text)
        XCTAssertTrue(text.uppercased().contains("AM"), text)
    }
    func testADayOffHasNoFreeTimeToCount() {
        let saturday = "2026-12-05"
        var input = inputs("08:00", tasks: [task("a", date: saturday)], events: [], day: saturday)
        input.events = [PlannerEvent(id: "x", calendarID: "w", title: "x", start: at(saturday, "10:00"), end: at(saturday, "11:00"))]
        XCTAssertEqual(Briefing.outcome(input).morning?.agenda?.text, "1 meeting, first at 10:00", "a day off has no working hours to count")
    }

    // MARK: The title and the action

    func testTitleNamesTheWeekday() {
        XCTAssertEqual(outcome("08:00").morning?.title, "Thursday at a glance")
        XCTAssertEqual(Briefing.title(at("2026-12-04", "08:00"), calendar: calendar, locale: Locale(identifier: "en_GB")), "Friday at a glance")
        XCTAssertEqual(outcome("08:00").morning?.day, thu)
    }
    func testThePrimaryButtonFollowsTheEstimates() {
        XCTAssertEqual(outcome("08:00").morning?.action, .scheduleMyDay)
        XCTAssertEqual(outcome("08:00").morning?.action.title, "Schedule My Day")
        let noEstimates = outcome("08:00", tasks: [task("a"), task("b")]).morning
        XCTAssertEqual(noEstimates?.action, .planMyDay); XCTAssertEqual(noEstimates?.action.title, "Plan My Day")
        var timed = task("t", minutes: 30); timed["due_time"] = .string("10:00"); timed["time_zone"] = .string("Europe/Copenhagen")
        XCTAssertEqual(outcome("08:00", tasks: [timed]).morning?.action, .planMyDay, "an estimated task that already has a time leaves nothing for Schedule my day to place")
    }

    // MARK: Hidden states

    func testNothingPlannedAndNothingOverdueShowsNoCard() {
        XCTAssertEqual(outcome("08:00", tasks: []), .hidden(.nothingToBrief))
        XCTAssertEqual(outcome("08:00", tasks: [task("later", date: "2026-12-10")]), .hidden(.nothingToBrief))
        XCTAssertNotNil(outcome("08:00", tasks: [task("late", date: "2026-12-01")]).morning, "overdue work alone still earns a card")
        XCTAssertEqual(outcome("08:00", tasks: [task("late", date: "2026-12-01")]).morning?.plan.text, "Nothing planned yet")
        XCTAssertNil(outcome("08:00", tasks: [task("late", date: "2026-12-01")]).morning?.drop, "two days overdue is not a drop")
    }
    func testVacationModeShowsNoCards() {
        XCTAssertEqual(outcome("08:00", vacation: true), .hidden(.vacation))
        XCTAssertEqual(outcome("18:00", vacation: true), .hidden(.vacation))
    }
    func testCompletedAndHeadingTasksNeverEnterTheCard() {
        var done = task("done", minutes: 60); done["completed"] = .bool(true)
        var heading = task("h"); heading["is_heading"] = .bool(true)
        XCTAssertEqual(outcome("08:00", tasks: [done, heading]), .hidden(.nothingToBrief))
    }

    // MARK: Acceptance 4: the wrap-up card

    func testWrapUpShowsAfterWorkingHoursWithOpenPlannedTasksAndGoesAfterShutdown() {
        let tasks = [task("open1", minutes: 45), task("open2", minutes: 60)]
        let card = outcome("18:00", tasks: tasks, done: 5).wrapUp
        XCTAssertEqual(card?.title, "Wrap up the day"); XCTAssertEqual(card?.detail, "5 done · 2 still open"); XCTAssertEqual(card?.action, "Shut Down")
        XCTAssertEqual(card?.spoken, "Wrap up the day. 5 done, 2 still open")
        XCTAssertEqual(card?.day, thu)
        var state = DayPlanState(today: thu); state.shutDown = true
        XCTAssertEqual(outcome("18:00", tasks: tasks, state: state, done: 5), .hidden(.shutDown))
    }
    func testWrapUpWaitsForTheEndOfWorkingHours() {
        let tasks = [task("a"), task("b")]
        XCTAssertNil(outcome("16:59", tasks: tasks).wrapUp)
        XCTAssertNotNil(outcome("17:00", tasks: tasks).wrapUp)
        XCTAssertNotNil(outcome("18:00", tasks: tasks, hours: nil).wrapUp, "without hours the day ends at 18:00")
        XCTAssertNil(outcome("17:30", tasks: tasks, hours: nil).wrapUp)
    }
    func testWrapUpNeedsOpenPlannedWork() {
        XCTAssertEqual(outcome("18:00", tasks: [], done: 4), .hidden(.nothingOpen))
        var done = task("d"); done["completed"] = .bool(true)
        XCTAssertEqual(outcome("18:00", tasks: [done], done: 1), .hidden(.nothingOpen))
        XCTAssertEqual(outcome("18:00", tasks: [task("tomorrow", date: "2026-12-04")]), .hidden(.nothingOpen))
        // A task in today's plan that is still dated earlier counts as open (the Shutdown rule), a task moved on does not.
        var state = DayPlanState(today: thu); state.planned = true; state.plannedIDs = ["carried"]
        XCTAssertEqual(outcome("18:00", tasks: [task("carried", date: "2026-12-02")], state: state).wrapUp?.open, 1)
        XCTAssertEqual(outcome("18:00", tasks: [task("carried", date: "2026-12-02")]), .hidden(.nothingOpen))
    }
    func testWrapUpCountsOnlyOpenTasksAndNeverMorningStuff() {
        let wrap = outcome("18:00", tasks: [task("a"), task("b"), task("c")], done: 0).wrapUp
        XCTAssertEqual(wrap?.detail, "0 done · 3 still open")
        XCTAssertEqual(outcome("18:00", tasks: [task("a")], done: -2).wrapUp?.done, 0)
    }
    func testWrapUpIsNotDismissibleButYesterdaysDismissalNeverAffectsIt() {
        XCTAssertNotNil(outcome("18:00", tasks: [task("a")], dismissed: true).wrapUp, "Not today belongs to the morning card")
    }
    func testOnlyOneCardAtATime() {
        // Working hours that end before noon: the wrap-up card wins, the morning card never shows beside it.
        let short = WorkingHours(start: 6 * 60, end: 11 * 60)
        let result = outcome("11:30", tasks: [task("a", minutes: 30)], hours: short)
        XCTAssertNotNil(result.wrapUp); XCTAssertNil(result.morning)
        for time in ["06:00", "08:00", "11:59", "12:30", "13:00", "16:59", "17:00", "21:00"] {
            let out = outcome(time, tasks: [task("a", minutes: 30)])
            XCTAssertFalse(out.morning != nil && out.wrapUp != nil, time)
        }
    }

    // MARK: Acceptance 5: VoiceOver

    func testTheCardReadsAsOneGroup() {
        let tasks = [task("a", minutes: 120), task("b", minutes: 90), task("c", minutes: 75), task("old", date: "2026-11-24")]
        let spoken = outcome("08:00", tasks: tasks).morning?.spoken
        XCTAssertEqual(spoken, "Thursday at a glance. 3 meetings, first at 9:30, 5 hours 30 minutes free. 3 planned, 4 hours 45 minutes, fits with 45 minutes to spare. Consider dropping Task old. Overdue for 9 days")
        XCTAssertEqual(Briefing.Drop(taskID: "x", title: "", daysOverdue: 8).spoken, "Consider dropping an untitled task. Overdue for 8 days")
    }

    // MARK: Hours and time zones

    func testTheCutoffFollowsTheCalendarsTimeZone() {
        var tokyo = Calendar(identifier: .gregorian); tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let now = tokyo.date(from: DateComponents(timeZone: tokyo.timeZone, year: 2026, month: 12, day: 3, hour: 11, minute: 30))!
        XCTAssertTrue(Briefing.isBeforeMorningCutoff(now: now, hours: nil, calendar: tokyo))
        XCTAssertFalse(Briefing.isBeforeMorningCutoff(now: now.addingTimeInterval(45 * 60), hours: nil, calendar: tokyo))
    }
    func testADayOffUsesNoonAndTheEighteenHundredFallback() {
        // Saturday is outside the default working days.
        let saturday = "2026-12-05"
        let result = Briefing.outcome(inputs("11:00", tasks: [task("a", date: saturday)], day: saturday))
        XCTAssertNotNil(result.morning)
        XCTAssertEqual(Briefing.outcome(inputs("12:00", tasks: [task("a", date: saturday)], day: saturday)), .hidden(.pastMorning))
        XCTAssertNotNil(Briefing.outcome(inputs("18:00", tasks: [task("a", date: saturday)], day: saturday)).wrapUp)
    }
}
