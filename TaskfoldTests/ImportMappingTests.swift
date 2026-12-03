import XCTest
@testable import TaskfoldCore

/// Phase 11.8: Reminders, TickTick and Things mapping, the shared preview and re-import dedupe (Core/Imports).
final class ImportMappingTests: XCTestCase {
    // MARK: Fixtures

    /// A realistic TickTick backup: preamble with a multi-line status legend, quoted fields, commas and line breaks in
    /// content, a checklist task, a subtask, a kanban column, a completed task, an unknown column and a weekday-repeat.
    static let tickTickCSV = """
    "Date: 2026-11-30+0000"
    "Version: 7.1"
    "Status:
    0 Normal
    1 Completed
    2 Archived"
    "Folder Name","List Name","Title","Kind","Tags","Content","Is Check list","Start Date","Due Date","Reminder","Repeat","Priority","Status","Created Time","Completed Time","Order","Timezone","Is All Day","Is Floating","Column Name","Column Order","View Mode","taskId","parentId","Mystery Column"
    "Work","Launch","Write the ""launch"" post","TEXT","blog, #writing","First line, with a comma
    second line","N","2026-12-04T08:00:00+0000","2026-12-04T08:00:00+0000","TRIGGER:-PT30M","","5","0","2026-11-01T10:00:00+0000","","1024","Europe/Copenhagen","false","false","Doing","1","list","t1","","x"
    "Work","Launch","Review copy","TEXT","","","N","","2026-12-05T23:00:00+0000","","","3","0","2026-11-02T10:00:00+0000","","2048","Europe/Copenhagen","true","false","Doing","1","list","t2","t1","x"
    "Work","Launch","Old task","TEXT","","","N","","","","","0","2","2026-10-01T10:00:00+0000","2026-10-02T10:00:00+0000","3072","Europe/Copenhagen","true","false","","","list","t3","","x"
    "","Personal","Pack for trip","CHECKLIST","","▫Passport
    ▪Charger
    ▫Socks","Y","","2026-12-10T00:00:00+0000","","RRULE:FREQ=WEEKLY;INTERVAL=1;BYDAY=MO,WE","1","0","2026-11-03T10:00:00+0000","","4096","Europe/Copenhagen","true","false","","","list","t4","","x"
    "","Inbox","Call the dentist","TEXT","","","N","","","","","0","0","2026-11-04T10:00:00+0000","","5120","Europe/Copenhagen","true","false","","","list","t5","","x"
    "","Personal","Water the plants","TEXT","","","N","","2026-12-02T23:00:00+0000","","RRULE:FREQ=DAILY;INTERVAL=3;BYDAY=MO,TU,WE,TH,FR","0","0","2026-11-05T10:00:00+0000","","6144","Europe/Copenhagen","true","false","","","list","t6","","x"
    """

    func thingsFixture() -> (areas: [ThingsAreaValue], projects: [ThingsProjectValue], todos: [ThingsTodoValue]) {
        var home = ThingsAreaValue(id: "A1", name: "Home"); home.tags = ["house"]
        let work = ThingsAreaValue(id: "A2", name: "Work")
        var reno = ThingsProjectValue(id: "P1", name: "Renovation"); reno.areaID = "A1"; reno.deadline = "2027-03-01"
        reno.headings = [ThingsHeadingValue(id: "H1", name: "Kitchen"), ThingsHeadingValue(id: "H2", name: "Bath")]
        var side = ThingsProjectValue(id: "P2", name: "Side project")
        side.when = .someday
        var done = ThingsProjectValue(id: "P3", name: "Finished"); done.status = .completed
        var a = ThingsTodoValue(id: "T1", name: "Pick tiles"); a.projectID = "P1"; a.headingID = "H1"; a.tags = ["errand", "Errand"]; a.when = .date("2026-12-12"); a.reminderTime = "09:30"; a.deadline = "2026-12-20"
        a.checklist = [ThingsChecklistItemValue(name: "Measure"), ThingsChecklistItemValue(name: "Order samples", completed: true)]
        var b = ThingsTodoValue(id: "T2", name: "Call plumber"); b.projectID = "P1"; b.when = .today
        var c = ThingsTodoValue(id: "T3", name: "Read a book"); c.areaID = "A1"; c.when = .evening
        var d = ThingsTodoValue(id: "T4", name: "Learn piano"); d.when = .someday
        var e = ThingsTodoValue(id: "T5", name: "Water plants"); e.areaID = "A1"; e.repeating = ThingsRepeatValue(text: "Every 2 weeks, after completion")
        var f = ThingsTodoValue(id: "T6", name: "Pay rent"); f.areaID = "A2"; f.repeating = ThingsRepeatValue(text: "Every month", rule: { var r = ImportRecurrenceRule(frequency: .monthly); r.monthDays = [1]; return r }())
        var logged = ThingsTodoValue(id: "T7", name: "Sent invoice"); logged.status = .completed; logged.completionDay = "2026-11-20"
        var old = ThingsTodoValue(id: "T8", name: "Ancient"); old.status = .completed; old.completionDay = "2026-01-02"
        var cancelled = ThingsTodoValue(id: "T9", name: "Dropped"); cancelled.status = .canceled; cancelled.completionDay = "2026-11-25"
        return ([home, work], [reno, side, done], [a, b, c, d, e, f, logged, old, cancelled])
    }
    func things(logbook: Bool = false) -> ImportPlan {
        let f = thingsFixture()
        var options = ThingsImport.Options(today: "2026-12-03"); options.includeLogbook = logbook
        return ThingsImport.plan(areas: f.areas, projects: f.projects, todos: f.todos, options: options)
    }

    func remindersFixture() -> (lists: [RemindersListValue], items: [RemindersReminderValue]) {
        let lists = [RemindersListValue(id: "L1", title: "Groceries", colorHex: "#34C759"), RemindersListValue(id: "L2", title: "Chores")]
        var a = RemindersReminderValue(id: "R1", listID: "L1", title: "Milk"); a.due = ImportDateTime(day: "2026-12-04", time: "17:00"); a.priority = 1; a.isFlagged = true
        a.notes = "Oat"; a.url = "https://example.com/list"; a.tags = ["shop"]; a.alarms = [.relative(seconds: -900), .location(ImportLocation(title: "Store", latitude: 55.6, longitude: 12.5, radius: 150, arriving: true))]
        var sub = RemindersReminderValue(id: "R2", listID: "L1", title: "Skimmed"); sub.parentID = "R1"; sub.priority = 5
        var rep = RemindersReminderValue(id: "R3", listID: "L2", title: "Vacuum"); rep.due = ImportDateTime(day: "2026-12-06")
        var rule = RemindersRecurrenceValue(frequency: .weekly); rule.daysOfWeek = [RemindersWeekdayValue(7)]; rep.recurrence = rule
        var odd = RemindersReminderValue(id: "R4", listID: "L2", title: "Bins"); odd.due = ImportDateTime(day: "2026-12-07")
        var oddRule = RemindersRecurrenceValue(frequency: .monthly); oddRule.daysOfWeek = [RemindersWeekdayValue(2), RemindersWeekdayValue(3)]; odd.recurrence = oddRule
        var done = RemindersReminderValue(id: "R5", listID: "L2", title: "Old"); done.isCompleted = true
        var low = RemindersReminderValue(id: "R6", listID: "L2", title: "Someday sort"); low.priority = 9
        var orphan = RemindersReminderValue(id: "R7", listID: "GONE", title: "Lost"); orphan.parentID = "NOPE"
        return (lists, [sub, a, rep, odd, done, low, orphan])
    }

    // MARK: TickTick

    func testCSVParserHandlesPreambleQuotesAndNewlines() throws {
        let records = try TickTickImport.parseCSV(Self.tickTickCSV)
        XCTAssertEqual(records[0].cells, ["Date: 2026-11-30+0000"])
        XCTAssertEqual(records[2].cells, ["Status:\n0 Normal\n1 Completed\n2 Archived"])
        XCTAssertEqual(records[3].line, 7)
        XCTAssertEqual(records[3].cells.count, 25)
        XCTAssertEqual(records[4].cells[2], "Write the \"launch\" post")
        XCTAssertEqual(records[4].cells[5], "First line, with a comma\nsecond line")
        XCTAssertEqual(records[5].line, 10)
        XCTAssertEqual(try TickTickImport.parseCSV("a,b\r\nc,\"d\"\"e\"\r\n").last?.cells, ["c", "d\"e"])
    }

    func testTickTickPlanMapsTheBackup() throws {
        let plan = try TickTickImport.plan(csv: Self.tickTickCSV)
        func task(_ id: String) -> ImportTask { plan.tasks.first { $0.key.id == id }! }
        // Folder -> parent project, list -> sub-project, Inbox -> no project, kanban column -> section.
        XCTAssertEqual(plan.projects.map(\.name), ["Work", "Launch", "Personal"])
        XCTAssertTrue(plan.projects[0].isGrouping)
        XCTAssertEqual(plan.projects[1].parentKey, plan.projects[0].key)
        XCTAssertNil(plan.projects[2].parentKey)
        XCTAssertNil(task("t5").projectKey)
        XCTAssertEqual(plan.sections.map(\.name), ["Doing"])
        XCTAssertEqual(task("t1").sectionKey, plan.sections[0].key)
        // Content, tags, priority (5 -> P1, 3 -> P2), time zone conversion.
        let t1 = task("t1")
        XCTAssertEqual(t1.title, "Write the \"launch\" post")
        XCTAssertEqual(t1.notes, "First line, with a comma\nsecond line")
        XCTAssertEqual(t1.priority, 1)
        XCTAssertEqual(t1.labels, ["blog", "writing", "from-ticktick"])
        XCTAssertEqual(t1.dueDate, "2026-12-04"); XCTAssertEqual(t1.dueTime, "09:00")
        XCTAssertEqual(t1.reminders, [.before(minutes: 30)])
        XCTAssertEqual(task("t2").priority, 2)
        XCTAssertEqual(task("t2").dueDate, "2026-12-06"); XCTAssertNil(task("t2").dueTime) // all-day in Copenhagen
        XCTAssertEqual(task("t2").parentKey, t1.key)
        XCTAssertNil(task("t2").projectKey)
        // Checklist items become subtasks; the done one is kept done.
        let items = plan.tasks.filter { $0.parentKey == task("t4").key }
        XCTAssertEqual(items.map(\.title), ["Passport", "Charger", "Socks"])
        XCTAssertEqual(items.map(\.completed), [false, true, false])
        XCTAssertEqual(task("t4").notes, "")
        // Weekly Mon+Wed is exact; completed is skipped; habits note is present.
        XCTAssertEqual(task("t4").recurrence?.object["daysOfWeek"], .array([.number(1), .number(3)]))
        XCTAssertNil(plan.tasks.first { $0.key.id == "t3" })
        XCTAssertEqual(plan.completedSkipped, 1)
        XCTAssertTrue(plan.notes.contains { $0.contains("Habits") })
        XCTAssertEqual(plan.tasks.count, 8)
    }

    func testTickTickEveryThirdWeekdayIsNeedsALookAndInNotes() throws {
        let plan = try TickTickImport.plan(csv: Self.tickTickCSV)
        let plants = plan.tasks.first { $0.key.id == "t6" }!
        XCTAssertNil(plants.recurrence)
        XCTAssertTrue(plants.notes.contains("Repeats: RRULE:FREQ=DAILY;INTERVAL=3;BYDAY=MO,TU,WE,TH,FR"))
        XCTAssertEqual(plan.warnings.filter { $0.key == plants.key }.count, 1)
        XCTAssertTrue(plan.preview().warnings.contains { $0.text.contains("Water the plants") })
    }

    func testTickTickIsTolerantOfColumnsAndRejectsNonBackups() throws {
        let minimal = "\"Folder Name\",\"List Name\",\"Title\"\n\"\",\"Inbox\",\"Only title\"\n\"\",\"Inbox\",\"\"\n"
        let plan = try TickTickImport.plan(csv: minimal)
        XCTAssertEqual(plan.tasks.map(\.title), ["Only title"])
        XCTAssertEqual(plan.tasks[0].priority, 4)
        XCTAssertFalse(plan.tasks[0].key.id.isEmpty)
        XCTAssertEqual(try TickTickImport.plan(csv: minimal).tasks[0].key, plan.tasks[0].key) // hashed id is stable
        XCTAssertThrowsError(try TickTickImport.plan(csv: "{\"not\": \"csv\"}\nhello")) { XCTAssertEqual(($0 as? TickTickBackupError)?.message, "This isn't a TickTick backup file.") }
        XCTAssertThrowsError(try TickTickImport.plan(csv: "\"Date: x\"\n\"A\",\"B\",\"C\"\n")) { XCTAssertEqual(($0 as? TickTickBackupError)?.line, 2) }
        XCTAssertThrowsError(try TickTickImport.plan(csv: "\"Title\",\"List Name\"\n\"open quote,x\n")) { XCTAssertEqual(($0 as? TickTickBackupError)?.line, 2) }
    }

    func testTickTickReminderAndRepeatParsing() {
        XCTAssertEqual(TickTickImport.reminderMinutes("TRIGGER:-PT30M"), 30)
        XCTAssertEqual(TickTickImport.reminderMinutes("TRIGGER:PT0S"), 0)
        XCTAssertEqual(TickTickImport.reminderMinutes("TRIGGER:-P1DT9H"), 1440 + 540)
        XCTAssertNil(TickTickImport.reminderMinutes("later"))
        var rule = TickTickImport.parseRepeat("RRULE:FREQ=MONTHLY;BYDAY=-1FR", due: nil)
        XCTAssertEqual(rule?.weekdays, [ImportWeekday(5, ordinal: -1)])
        XCTAssertEqual(rule?.pattern(), .exact(.object(["type": .string("monthly"), "interval": .number(1), "weekday": .number(5), "weekdayOrdinal": .number(-1)])))
        rule = TickTickImport.parseRepeat("RRULE:FREQ=YEARLY;INTERVAL=1;UNTIL=20281231T000000Z", due: "2026-12-24")
        if case .exact(let p)? = rule?.pattern() { XCTAssertEqual(p.object["endDate"], .string("2028-12-31")); XCTAssertEqual(p.object["monthOfYear"], .number(12)); XCTAssertEqual(p.object["dayOfMonth"], .number(24)) } else { XCTFail("yearly rule should map") }
        XCTAssertNil(TickTickImport.parseRepeat("ERULE:NAME=CUSTOM;FREQ=DAILY;TT_SKIP=HOLIDAY", due: nil))
        XCTAssertEqual(TickTickImport.parseRepeat("RRULE:FREQ=MONTHLY;BYMONTHDAY=-1", due: nil)?.pattern(), .lossy(reason: "it repeats on the last days of the month"))
    }

    // MARK: Reminders

    func testRemindersMapping() {
        let f = remindersFixture()
        var options = RemindersImport.Options(); options.sourceLabel = nil
        let plan = RemindersImport.plan(lists: f.lists, reminders: f.items, options: options)
        func task(_ id: String) -> ImportTask { plan.tasks.first { $0.key.id == id }! }
        XCTAssertEqual(plan.projects.map(\.name), ["Groceries", "Chores"])
        XCTAssertEqual(plan.projects[0].color, "#34C759")
        let milk = task("R1")
        XCTAssertEqual(milk.priority, 1); XCTAssertEqual(task("R6").priority, 3); XCTAssertEqual(task("R2").priority, 2)
        XCTAssertEqual(milk.labels, ["shop", "flagged"])
        XCTAssertEqual(milk.notes, "Oat\n\nhttps://example.com/list")
        XCTAssertEqual(milk.dueDate, "2026-12-04"); XCTAssertEqual(milk.dueTime, "17:00")
        XCTAssertEqual(milk.reminders.count, 2); XCTAssertEqual(milk.reminders.first, .before(minutes: 15))
        XCTAssertEqual(task("R2").parentKey, milk.key); XCTAssertNil(task("R2").projectKey)
        // Parents come first even though the subtask was listed first.
        XCTAssertLessThan(plan.tasks.firstIndex { $0.key.id == "R1" }!, plan.tasks.firstIndex { $0.key.id == "R2" }!)
        // Saturday weekly is exact; Mon+Tue monthly is not.
        XCTAssertEqual(task("R3").recurrence?.object["daysOfWeek"], .array([.number(6)]))
        XCTAssertNil(task("R4").recurrence); XCTAssertTrue(task("R4").notes.hasPrefix("Repeats: Every month on Mon, Tue"))
        // Completed skipped; a reminder in an unselected list goes to Inbox with a warning.
        XCTAssertNil(plan.tasks.first { $0.key.id == "R5" }); XCTAssertEqual(plan.completedSkipped, 1)
        XCTAssertNil(task("R7").projectKey)
        XCTAssertEqual(plan.warnings.count, 2)
        let withDone = RemindersImport.plan(lists: f.lists, reminders: f.items, options: { var o = RemindersImport.Options(); o.includeCompleted = true; return o }())
        XCTAssertNotNil(withDone.tasks.first { $0.key.id == "R5" })
    }

    func testRemindersPriorityBands() {
        XCTAssertEqual([0, 1, 4, 5, 6, 9].map(RemindersImport.priority), [4, 1, 1, 2, 3, 3])
    }

    func testRemindersRecurrenceMapping() {
        func rule(_ configure: (inout RemindersRecurrenceValue) -> Void, anchor: String? = "2026-12-24") -> ImportRecurrenceRule.Result {
            var v = RemindersRecurrenceValue(frequency: .daily); configure(&v); return v.rule(anchorDay: anchor).pattern()
        }
        XCTAssertEqual(rule { $0.interval = 2 }, .exact(.object(["type": .string("daily"), "interval": .number(2)])))
        XCTAssertEqual(rule { $0.frequency = .monthly; $0.daysOfWeek = [RemindersWeekdayValue(6, weekNumber: 2)] },
                       .exact(.object(["type": .string("monthly"), "interval": .number(1), "weekday": .number(5), "weekdayOrdinal": .number(2)])))
        XCTAssertEqual(rule { $0.frequency = .monthly }, .exact(.object(["type": .string("monthly"), "interval": .number(1), "dayOfMonth": .number(24)])))
        XCTAssertEqual(rule { $0.frequency = .monthly; $0.daysOfMonth = [1, 15] }, .exact(.object(["type": .string("monthly"), "interval": .number(1), "daysOfMonth": .array([.number(1), .number(15)])])))
        XCTAssertEqual(rule { $0.frequency = .weekly; $0.occurrenceCount = 4 }, .exact(.object(["type": .string("weekly"), "interval": .number(1), "count": .number(4)])))
        XCTAssertEqual(rule { $0.frequency = .weekly; $0.endDay = "2027-01-31" }, .exact(.object(["type": .string("weekly"), "interval": .number(1), "endDate": .string("2027-01-31")])))
        if case .lossy = rule({ $0.frequency = .monthly; $0.setPositions = [-1]; $0.daysOfWeek = [RemindersWeekdayValue(2), RemindersWeekdayValue(3)] }) {} else { XCTFail("multi-weekday position must be lossy") }
        if case .lossy = rule({ $0.frequency = .yearly; $0.monthsOfYear = [3, 9] }) {} else { XCTFail("two months must be lossy") }
    }

    func testRemindersMappingDoesNotTouchItsInput() {
        let f = remindersFixture()
        _ = RemindersImport.plan(lists: f.lists, reminders: f.items)
        XCTAssertEqual(f.items, remindersFixture().items) // value types: nothing to write back, and nothing can be
    }

    // MARK: Things

    func testThingsMapping() {
        let plan = things()
        func task(_ id: String) -> ImportTask { plan.tasks.first { $0.key.id == id }! }
        // Areas -> projects, projects -> sub-projects inside the area, headings -> sections.
        XCTAssertEqual(plan.projects.map(\.name), ["Home", "Work", "Renovation", "Side project"])
        XCTAssertEqual(plan.projects.filter(\.isGrouping).count, 2)
        XCTAssertEqual(plan.projects[2].parentKey, plan.projects[0].key)
        XCTAssertNil(plan.projects[3].parentKey)
        XCTAssertEqual(plan.sections.map(\.name), ["Kitchen", "Bath"])
        XCTAssertTrue(plan.projects[2].notes.contains("Deadline: 2027-03-01"))
        // Dates and planning.
        let tiles = task("T1")
        XCTAssertEqual(tiles.dueDate, "2026-12-12"); XCTAssertEqual(tiles.dueTime, "09:30"); XCTAssertEqual(tiles.deadlineDate, "2026-12-20")
        XCTAssertEqual(tiles.sectionKey, plan.sections[0].key)
        XCTAssertEqual(task("T2").dueDate, "2026-12-03")
        XCTAssertEqual(task("T3").planning, .evening); XCTAssertEqual(task("T3").dueDate, "2026-12-03"); XCTAssertEqual(task("T3").projectKey, plan.projects[0].key)
        XCTAssertEqual(task("T4").planning, .someday); XCTAssertNil(task("T4").dueDate); XCTAssertNil(task("T4").projectKey)
        // Tags dedupe case-insensitively and the marker label comes along.
        XCTAssertEqual(tiles.labels, ["errand", "from-things"])
        XCTAssertEqual(plan.labels.map(\.name), ["errand", "from-things"])
        // Checklist items become subtasks.
        let items = plan.tasks.filter { $0.parentKey == tiles.key }
        XCTAssertEqual(items.map(\.title), ["Measure", "Order samples"]); XCTAssertEqual(items.map(\.completed), [false, true])
        // Logbook off: completed project, completed, old and canceled to-dos are skipped.
        XCTAssertEqual(plan.completedSkipped, 4)
        XCTAssertEqual(plan.tasks.filter { !$0.isSubtask }.count, 6)
    }

    func testThingsRepeatingAndLogbook() {
        let plan = things()
        let rent = plan.tasks.first { $0.key.id == "T6" }!
        XCTAssertEqual(rent.recurrence?.object["dayOfMonth"], .number(1))
        let water = plan.tasks.first { $0.key.id == "T5" }!
        XCTAssertNil(water.recurrence)
        XCTAssertEqual(water.notes, "Repeats: Every 2 weeks, after completion")
        XCTAssertTrue(plan.warnings.contains { $0.key == water.key })
        let withLog = things(logbook: true)
        // Within 30 days: the recent completed to-do and the completed project come in; old and canceled do not.
        XCTAssertEqual(withLog.tasks.first { $0.key.id == "T7" }?.completed, true)
        XCTAssertNil(withLog.tasks.first { $0.key.id == "T8" })
        XCTAssertNil(withLog.tasks.first { $0.key.id == "T9" })
        XCTAssertEqual(withLog.completedSkipped, 2)
        XCTAssertTrue(withLog.projects.contains { $0.name == "Finished" })
    }

    // MARK: Preview

    func testThingsPreviewCountsRowsAndWarnings() {
        let plan = things()
        let preview = plan.preview()
        XCTAssertEqual(preview.counts.groupings, 2)
        XCTAssertEqual(preview.counts.projects, 2)
        XCTAssertEqual(preview.counts.sections, 2)
        XCTAssertEqual(preview.counts.tasks, 6)
        XCTAssertEqual(preview.counts.subtasks, 2)
        XCTAssertEqual(preview.counts.labels, 1)       // the marker label is not a tag
        XCTAssertEqual(preview.counts.recurring, 1)
        XCTAssertEqual(preview.counts.completedSkipped, 4)
        XCTAssertEqual(preview.taskTotal, 8)
        // The button counts what the summary calls tasks and names the subtasks that come with them.
        XCTAssertEqual(preview.importTitle, "Import 6 Tasks and 2 Subtasks")
        XCTAssertEqual(ImportWording.items(tasks: 1, subtasks: 1, capitalized: true), "1 Task and 1 Subtask")
        XCTAssertEqual(ImportWording.items(tasks: 0, subtasks: 0, capitalized: true), "0 Tasks")
        XCTAssertEqual(ImportWording.added(tasks: 6, subtasks: 2, projects: 4, from: "Things"), "Added 6 tasks, 2 subtasks and 4 projects from Things.")
        XCTAssertEqual(ImportWording.added(tasks: 1, subtasks: 0, projects: 0, from: "TickTick"), "Added 1 task from TickTick.")
        func count(_ from: String, _ to: String) -> Int? { preview.rows.first { $0.from == from && $0.to == to }?.count }
        XCTAssertEqual(count("Areas", "Projects"), 2)
        XCTAssertEqual(count("Projects", "Sub-projects"), 1)
        XCTAssertEqual(count("Projects", "Projects"), 1)
        XCTAssertEqual(count("Headings", "Sections"), 2)
        XCTAssertEqual(count("To-dos", "Tasks"), 6)
        XCTAssertEqual(count("Checklist items", "Subtasks"), 2)
        XCTAssertEqual(count("Tags", "Labels"), 1)
        XCTAssertEqual(count("Today", "Today"), 1)
        XCTAssertEqual(count("This Evening", "This Evening"), 1)
        XCTAssertEqual(count("Someday", "Someday"), 1)
        XCTAssertEqual(count("Deadlines", "Deadlines"), 1)
        XCTAssertEqual(count("When dates", "Due dates"), 1)
        XCTAssertEqual(count("Repeating", "Recurrence"), 1)
        // Lossy items: area tags, project deadline, Someday project, repeating rule that isn't expressible.
        XCTAssertEqual(preview.needsALook, 4)
        XCTAssertEqual(preview.summary, "6 tasks \u{00B7} 2 subtasks \u{00B7} 2 areas \u{00B7} 2 projects \u{00B7} 1 tag \u{00B7} 4 need a look")
    }

    func testPreviewCountsMatchTheMappingRowsForEverySource() throws {
        let f = remindersFixture()
        let reminders = RemindersImport.plan(lists: f.lists, reminders: f.items).preview()
        XCTAssertEqual(reminders.rows.first { $0.from == "Reminders" }?.count, reminders.counts.tasks)
        XCTAssertEqual(reminders.rows.first { $0.from == "Subtasks" }?.count, reminders.counts.subtasks)
        XCTAssertEqual(reminders.rows.first { $0.from == "Lists" }?.count, 2)
        XCTAssertEqual(reminders.rows.first { $0.from == "Flagged" }?.count, 1)
        let tick = try TickTickImport.plan(csv: Self.tickTickCSV).preview()
        XCTAssertEqual(tick.counts.tasks, 4); XCTAssertEqual(tick.counts.subtasks, 4)
        XCTAssertEqual(tick.rows.first { $0.from == "Folders" }?.count, 1)
        XCTAssertEqual(tick.rows.first { $0.from == "Lists" && $0.to == "Sub-projects" }?.count, 1)
        XCTAssertEqual(tick.rows.first { $0.from == "Lists" && $0.to == "Projects" }?.count, 1)
        XCTAssertEqual(tick.rows.first { $0.from == "Kanban columns" }?.count, 1)
        XCTAssertEqual(tick.rows.first { $0.from == "Checklist items" }?.count, 3)
        XCTAssertEqual(tick.rows.first { $0.from == "Priority" }?.count, 3)
        XCTAssertEqual(tick.counts.completedSkipped, 1)
        XCTAssertEqual(tick.counts.recurring, 1)
        XCTAssertEqual(tick.needsALook, 1)
        XCTAssertTrue(tick.notes.contains { $0.contains("Habits") })
        XCTAssertEqual(tick.summary, "4 tasks \u{00B7} 4 subtasks \u{00B7} 1 folder \u{00B7} 2 projects \u{00B7} 2 tags \u{00B7} 1 needs a look")
    }

    // MARK: Re-import

    func testReimportSkipsEverythingAlreadyImportedAndSaysSo() throws {
        let plan = try TickTickImport.plan(csv: Self.tickTickCSV)
        let first = plan.preview()
        XCTAssertEqual(first.alreadyImported, 0)
        // The second run reads the keys back out of the account's source_metadata.
        var rows: [Record] = []
        for key in plan.allKeys { rows.append(Record(["id": .string(UUID().uuidString), "source_metadata": key.metadata])) }
        rows.append(Record(["id": .string("native"), "source_metadata": .object(["provider": .string("todoist")])]))
        let known = ImportSourceKey.existing(in: rows)
        XCTAssertEqual(known, plan.allKeys)
        let second = plan.preview(alreadyImported: known)
        XCTAssertEqual(second.taskTotal, 0)
        XCTAssertEqual(second.alreadyImported, first.taskTotal)
        XCTAssertEqual(second.alreadyImportedLine, "\(first.taskTotal) already imported")
        XCTAssertFalse(second.canImport)
        XCTAssertEqual(second.summary, "Nothing new to import")
        XCTAssertEqual(second.needsALook, 0)
        // A later export with one new task adds only that task, still pointing at its (skipped) project by key.
        let grown = Self.tickTickCSV + "\n\"Work\",\"Launch\",\"New one\",\"TEXT\",\"\",\"\",\"N\",\"\",\"\",\"\",\"\",\"0\",\"0\",\"2026-12-01T10:00:00+0000\",\"\",\"7000\",\"Europe/Copenhagen\",\"true\",\"false\",\"\",\"\",\"list\",\"t9\",\"\",\"x\"\n"
        let next = try TickTickImport.plan(csv: grown).removingImported(known)
        XCTAssertEqual(next.tasks.map(\.title), ["New one"])
        XCTAssertEqual(next.tasks[0].projectKey, plan.projects[1].key)
        XCTAssertEqual(next.preview(alreadyImported: known).alreadyImported, 0)
        let merged = try TickTickImport.plan(csv: grown).preview(alreadyImported: known)
        XCTAssertEqual(merged.taskTotal, 1)
        XCTAssertEqual(merged.alreadyImported, first.taskTotal)
    }

    func testSourceKeysAreStableAndSeparateBySource() {
        let a = ImportSourceKey(.things, .task, "X"), b = ImportSourceKey(.reminders, .task, "X")
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(ImportSourceKey(metadata: a.metadata), a)
        XCTAssertNil(ImportSourceKey(metadata: .object(["provider": .string("todoist")])))
        XCTAssertEqual(ImportText.stableID(["a", "b"]), ImportText.stableID(["a", "b"]))
        XCTAssertNotEqual(ImportText.stableID(["a", "b"]), ImportText.stableID(["ab"]))
        let one = things(), two = things()
        XCTAssertEqual(one.allKeys, two.allKeys)
    }
}
