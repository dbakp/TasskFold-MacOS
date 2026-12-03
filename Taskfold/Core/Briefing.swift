import Foundation

/// Your day at a glance (Phase 11.13): the morning card and the wrap-up card on Today.
///
/// Calm, not chatbot-y: computed facts, at most one suggestion and one or two buttons. Nothing here uses a model, speaks in
/// the first person or sends a notification. Everything is deterministic from the clock, the calendar and the tasks the
/// caller passes in, so the same facts and the same rule decide on every platform.
///
/// What is shown (at most one card at a time):
///   - **Morning card**: the day is not marked planned, it is before the cut-off (12:00, or the midpoint of the day's
///     working hours when that is later), working hours are not over, Shutdown has not run, "Not today" has not been
///     tapped for this day, there is something to say (a planned task or a drop suggestion), and vacation mode is off.
///   - **Wrap-up card**: working hours are over (the same rule as the Today header, 18:00 without hours), there are still
///     open tasks planned for today, Shutdown has not run, and vacation mode is off. It cannot be dismissed; it is gone
///     once Shutdown has run. When working hours end before the morning cut-off, the wrap-up card wins.
///
/// What rolls over: the dismissal is one `view_orders` row per day, `planning:brief:<yyyy-MM-dd>`, written like the
/// `planning:day:` and `planning:shutdown:` markers (no undo entry, no schema change). Rows of earlier days are removed with
/// the next write, and a row of another day never hides today's card. Nothing else is stored; the facts are recomputed.
enum Briefing {
    static let table = DayPlan.table
    static let dismissPrefix = "planning:brief:"
    static func dismissKey(_ day: String) -> String { dismissPrefix + day }

    /// An overdue task is only suggested for Someday once it has been overdue this many days.
    static let dropAfterDays = 7
    /// The morning card is hidden from here on, unless the working-day midpoint is later.
    static let morningCutoffMinute = 12 * 60

    // MARK: Output

    /// One run of a line. `strong` runs are the figures the line is about (semibold on screen).
    struct Segment: Equatable, Sendable {
        var text: String
        var strong = false
        /// Drawn in the caution colour (amber): the day holds more than the free time.
        var alert = false
    }
    enum Tone: Equatable, Sendable { case normal, warning }
    struct Line: Equatable, Sendable {
        var segments: [Segment]
        /// The line as VoiceOver reads it ("4 hours 30 minutes free", not "4h 30m free").
        var spoken: String
        var tone: Tone = .normal
        var text: String { segments.map(\.text).joined() }
    }
    /// "Consider dropping <title> / Overdue for 9 days", with a Someday button on the card.
    struct Drop: Equatable, Sendable {
        var taskID: String
        var title: String
        var daysOverdue: Int
        var detail: String { "Overdue for \(daysOverdue) days" }
        var spoken: String { "Consider dropping \(title.isEmpty ? "an untitled task" : title). Overdue for \(daysOverdue) days" }
    }
    /// What the primary button does. Without a task that has an estimate and no time yet, "Schedule my day" would have
    /// nothing to place, so the card offers Plan your day, which reaches the Estimate step.
    enum Action: Equatable, Sendable {
        case scheduleMyDay, planMyDay
        var title: String { self == .scheduleMyDay ? "Schedule My Day" : "Plan My Day" }
    }

    struct Morning: Equatable, Sendable {
        var day: String
        /// "Thursday at a glance".
        var title: String
        /// Meetings and free time. Nil with no calendar and no working hours.
        var agenda: Line?
        var plan: Line
        /// The ring's figures the lines were written from: estimated minutes, free minutes (nil without working hours) and the overrun.
        var plannedMinutes: Int
        var freeMinutes: Int?
        var overMinutes: Int
        var drop: Drop?
        var action: Action
        /// The whole card as one VoiceOver group. The buttons stay separate elements.
        var spoken: String {
            ([title] + [agenda?.spoken, plan.spoken, drop?.spoken].compactMap { $0 }).joined(separator: ". ")
        }
    }
    struct WrapUp: Equatable, Sendable {
        var day: String
        var title: String { "Wrap up the day" }
        var done: Int
        var open: Int
        /// "5 done · 2 still open".
        var detail: String { "\(done) done · \(open) still open" }
        var spoken: String { "\(title). \(done) done, \(open) still open" }
        var action: String { "Shut Down" }
    }

    enum Hidden: Equatable, Sendable {
        case vacation, planned, dismissed, shutDown, pastMorning, nothingToBrief, nothingOpen
    }
    enum Outcome: Equatable, Sendable {
        case morning(Morning)
        case wrapUp(WrapUp)
        case hidden(Hidden)

        var morning: Morning? { if case .morning(let card) = self { return card }; return nil }
        var wrapUp: WrapUp? { if case .wrapUp(let card) = self { return card }; return nil }
    }

    struct Inputs {
        /// Every task the app holds (completed ones included is fine; each rule filters for itself).
        var tasks: [Record]
        /// Today's calendar events. Ignored without `calendarConnected`.
        var events: [PlannerEvent] = []
        /// False when the calendar is not connected or access was denied: the agenda line then uses working hours.
        var calendarConnected = true
        var hours: WorkingHours?
        var state: DayPlanState
        /// "Not today" was tapped for this day (`dismissed(rows:account:today:)`).
        var dismissed = false
        /// Momentum vacation mode covers today.
        var vacation = false
        /// Root tasks completed today, from the same counter the Shutdown prompt uses.
        var completedToday = 0
        /// Tasks that must never be suggested for Someday, because they are shared and keep their date for the team.
        var sharedTaskIDs: Set<String> = []
        var now: Date
        var calendar: Calendar = .current
        var locale: Locale = .current
    }

    // MARK: Decision

    static func outcome(_ inputs: Inputs) -> Outcome {
        if inputs.vacation { return .hidden(.vacation) }
        let calendar = inputs.calendar
        let today = TaskPlanner.dayKey(inputs.now, calendar: calendar)
        if inputs.state.shutDown { return .hidden(.shutDown) }

        if DayPlan.isAfterWorkingHours(now: inputs.now, hours: inputs.hours, calendar: calendar) {
            let open = DayPlan.openForShutdown(inputs.tasks, plannedIDs: inputs.state.plannedIDs, day: today, calendar: calendar)
            guard !open.isEmpty else { return .hidden(.nothingOpen) }
            return .wrapUp(WrapUp(day: today, done: max(0, inputs.completedToday), open: open.count))
        }

        if inputs.state.planned { return .hidden(.planned) }
        if inputs.dismissed { return .hidden(.dismissed) }
        guard isBeforeMorningCutoff(now: inputs.now, hours: inputs.hours, calendar: calendar) else { return .hidden(.pastMorning) }
        return morning(inputs, today: today)
    }

    /// Before 12:00, or before the midpoint of today's working hours when that is later.
    static func isBeforeMorningCutoff(now: Date, hours: WorkingHours?, calendar: Calendar = .current) -> Bool {
        guard let bounds = calendar.dateInterval(of: .day, for: now),
              let noon = TaskPlanning.wallTime(day: bounds.start, hour: morningCutoffMinute / 60, minute: morningCutoffMinute % 60, calendar: calendar) else { return false }
        var cutoff = noon
        if let window = hours?.interval(on: now, calendar: calendar) {
            let midpoint = window.start.addingTimeInterval(window.duration / 2)
            cutoff = max(noon, midpoint)
        }
        return now < cutoff
    }

    private static func morning(_ inputs: Inputs, today: String) -> Outcome {
        let calendar = inputs.calendar
        let todays = DayPlan.todayTasks(inputs.tasks, day: today, calendar: calendar)
        let overdue = overdueTasks(inputs.tasks, today: today, calendar: calendar)
        let drop = dropCandidate(inputs.tasks, today: today, excluding: inputs.sharedTaskIDs, calendar: calendar)
        // Nothing planned and nothing overdue: there is nothing to brief on (the empty Today state takes over).
        guard !todays.isEmpty || !overdue.isEmpty else { return .hidden(.nothingToBrief) }

        // Only today's events count, however many the caller loaded.
        let bounds = calendar.dateInterval(of: .day, for: inputs.now)
        let events = inputs.calendarConnected ? inputs.events.filter { event in bounds.map { event.end > $0.start && event.start < $0.end } ?? true } : []
        // The figures are the Today ring's, taken from the same function, so the card and the header never disagree
        // (the ring counts done tasks too, and its free time already has the day's meetings taken out).
        let ring = DayPlan.todayRing(inputs.tasks, events: events, on: inputs.now, hours: inputs.hours, calendar: calendar)
        let totals = DayPlanTotals(taskCount: ring.taskCount, estimatedMinutes: ring.plannedMinutes, unestimatedCount: ring.unestimatedCount,
                                   workingMinutes: ring.hasWorkingHours ? ring.freeMinutes : 0, busyMinutes: 0)
        let ready = todays.contains { $0.durationMinutes != nil && !DayPlan.isTimed($0, calendar: calendar) }
        let card = Morning(day: today, title: title(inputs.now, calendar: calendar, locale: inputs.locale),
                           agenda: agendaLine(events: events, connected: inputs.calendarConnected, totals: totals, now: inputs.now, calendar: calendar, locale: inputs.locale),
                           plan: planLine(totals: totals), plannedMinutes: ring.plannedMinutes, freeMinutes: ring.hasWorkingHours ? ring.freeMinutes : nil,
                           overMinutes: ring.overMinutes, drop: drop, action: ready ? .scheduleMyDay : .planMyDay)
        return .morning(card)
    }

    // MARK: Lines

    static func title(_ now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale; formatter.calendar = calendar; formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("EEEE")
        return formatter.string(from: now) + " at a glance"
    }

    /// "3 meetings, first at 9:30 · 4h 30m free", or "4h 30m of working hours" without calendar access.
    static func agendaLine(events: [PlannerEvent], connected: Bool, totals: DayPlanTotals, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> Line? {
        let hasHours = totals.workingMinutes > 0
        guard connected else {
            guard hasHours else { return nil }
            let minutes = totals.workingMinutes
            return Line(segments: [Segment(text: DayPlan.duration(minutes), strong: true), Segment(text: " of working hours")],
                        spoken: "\(DayPlan.spoken(minutes)) of working hours")
        }
        let meetings = events.filter { !$0.allDay && $0.end > $0.start }.sorted { $0.start < $1.start }
        var segments: [Segment] = [], spoken: [String] = []
        if let first = meetings.first {
            let count = meetings.count == 1 ? "1 meeting" : "\(meetings.count) meetings"
            let clock = ClockFormat.string(first.start, locale: locale, calendar: calendar)
            segments += [Segment(text: count, strong: true), Segment(text: ", first at \(clock)")]
            spoken.append("\(count), first at \(clock)")
        } else {
            segments.append(Segment(text: "No meetings", strong: true))
            spoken.append("No meetings")
        }
        if hasHours {
            segments += [Segment(text: " · "), Segment(text: DayPlan.duration(totals.freeMinutes) + " free", strong: true)]
            spoken.append("\(DayPlan.spoken(totals.freeMinutes)) free")
        } else if meetings.isEmpty { return nil }
        return Line(segments: segments, spoken: spoken.joined(separator: ", "))
    }

    /// "6 planned, 3h 45m · fits with 45m to spare", amber "about 1h 15m more than your free time", or
    /// "6 planned · no estimates yet". Tasks without an estimate are counted at the end, never guessed.
    static func planLine(totals: DayPlanTotals) -> Line {
        let count = totals.taskCount
        guard count > 0 else { return Line(segments: [Segment(text: "Nothing planned yet")], spoken: "Nothing planned yet") }
        let planned = "\(count) planned"
        guard totals.estimatedMinutes > 0 else {
            return Line(segments: [Segment(text: planned, strong: true), Segment(text: " · no estimates yet")], spoken: "\(planned), no estimates yet")
        }
        let figure = DayPlan.duration(totals.estimatedMinutes)
        var segments = [Segment(text: planned, strong: true), Segment(text: ", \(figure)")]
        var spoken = "\(planned), \(DayPlan.spoken(totals.estimatedMinutes))"
        var tone = Tone.normal
        if totals.workingMinutes > 0 {
            let over = totals.estimatedMinutes - totals.freeMinutes
            if over > 0 {
                segments += [Segment(text: " · "), Segment(text: "about \(DayPlan.duration(over)) more than your free time", alert: true)]
                spoken += ", about \(DayPlan.spoken(over)) more than your free time"
                tone = .warning
            } else {
                let spare = totals.freeMinutes - totals.estimatedMinutes
                if spare > 0 {
                    segments.append(Segment(text: " · fits with \(DayPlan.duration(spare)) to spare"))
                    spoken += ", fits with \(DayPlan.spoken(spare)) to spare"
                } else {
                    segments.append(Segment(text: " · fits exactly"))
                    spoken += ", fits exactly"
                }
            }
        }
        if totals.unestimatedCount > 0 {
            let note = totals.unestimatedCount == 1 ? "1 without an estimate" : "\(totals.unestimatedCount) without an estimate"
            segments.append(Segment(text: " · \(note)"))
            spoken += ", \(note)"
        }
        return Line(segments: segments, spoken: spoken, tone: tone)
    }

    // MARK: The drop rule

    /// Open, ordinary tasks planned before today.
    static func overdueTasks(_ tasks: [Record], today: String, calendar: Calendar = .current) -> [Record] {
        tasks.filter { task in
            guard Planning.eligible(task) else { return false }
            let day = TaskPlanner.plannedDay(task, calendar: calendar)
            return !day.isEmpty && day < today
        }
    }

    /// The one task the card may suggest dropping: the oldest overdue task, overdue `dropAfterDays` days or more, with no
    /// priority and no deadline. Never a repeating task, a shared task, or one that is not ordinary work. Nil when none
    /// qualifies. The oldest planned day wins; a tie goes to the earlier created task, then to the smaller id.
    static func dropCandidate(_ tasks: [Record], today: String, excluding shared: Set<String> = [], calendar: Calendar = .current) -> Drop? {
        guard let todayDate = Dates.parse(today, calendar: calendar) else { return nil }
        var best: (task: Record, day: String, days: Int)?
        for task in overdueTasks(tasks, today: today, calendar: calendar) {
            guard task.priority == 4, task.string("deadline_date").isEmpty, !Planning.isRepeating(task), !shared.contains(task.id) else { continue }
            let day = TaskPlanner.plannedDay(task, calendar: calendar)
            guard let planned = Dates.parse(day, calendar: calendar) else { continue }
            let days = calendar.dateComponents([.day], from: planned, to: todayDate).day ?? 0
            guard days >= dropAfterDays else { continue }
            if let current = best {
                let older = day != current.day ? day < current.day
                    : task.string("created_at") != current.task.string("created_at") ? task.string("created_at") < current.task.string("created_at")
                    : task.id < current.task.id
                if !older { continue }
            }
            best = (task, day, days)
        }
        return best.map { Drop(taskID: $0.task.id, title: $0.task.title, daysOverdue: $0.days) }
    }

    // MARK: Dismissal ("Not today")

    /// True when `planning:brief:<today>` exists for this account. Rows of other days and other accounts never count.
    static func dismissed(rows: [Record], account: String, today: String) -> Bool {
        !account.isEmpty && rows.contains { $0.id == dismissKey(today) && $0.string("user_id") == account }
    }

    /// Rows of earlier days (they expire at midnight and are removed with the next write).
    static func expiredKeys(rows: [Record], account: String, today: String) -> [String] {
        var seen = Set<String>()
        return rows.compactMap { row -> String? in
            guard row.id.hasPrefix(dismissPrefix), row.string("user_id") == account, seen.insert(row.id).inserted else { return nil }
            let day = String(row.id.dropFirst(dismissPrefix.count))
            return Dates.parse(day) != nil && day < today ? row.id : nil
        }.sorted()
    }

    /// Records "Not today" for `today`. Nothing is written when it is already recorded.
    static func markDismissed(rows: [Record], account: String, today: String) throws -> [Mutation] {
        guard !account.isEmpty else { throw AppFailure(message: "Open your workspace before planning tasks.") }
        let key = dismissKey(today)
        guard key.utf8.count <= Planning.maxKeyBytes else { throw AppFailure(message: "This planning list could not be saved.") }
        let existing = rows.first { $0.id == key }
        guard existing == nil || existing?.string("user_id") == account else { throw AppFailure(message: "This planning list belongs to another workspace.") }
        let cleanup = expiredKeys(rows: rows, account: account, today: today).map { Mutation(table: table, recordID: $0, method: "DELETE", fields: [:]) }
        if existing != nil { return cleanup }
        return cleanup + [Mutation(table: table, recordID: key, method: "POST", fields: ["id": .string(key), "user_id": .string(account), "ids": .array([])])]
    }
}
