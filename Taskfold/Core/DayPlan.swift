import Foundation

/// The guided daily-planning ritual (triage, estimate, time-block, done) and the evening shutdown.
///
/// Everything here is pure: no Store, no UI. Writes are built from the existing `TaskPlanner.fields`,
/// `dayFields` and `tomorrowFields`, and committed by the callers through the ordinary Store paths, so undo,
/// sync, reminders and recurrence behave exactly as they do for any other schedule edit.
///
/// "Planned today" storage (no server schema change). Two reserved keys in the per-account `view_orders`
/// table, the same table and approach as This Evening and Someday (see Planning.swift):
///   - `planning:day:<yyyy-MM-dd>`       ids of the tasks planned for that civil day, in planned order
///   - `planning:shutdown:<yyyy-MM-dd>`  an empty marker: the day was shut down
/// Both are valid only on their own day and are removed with the next write of a later day, like the evening list.
/// Older clients never read the keys, and a lost or stale row only brings the gentle header prompt back.
enum DayPlanStep: Int, CaseIterable, Sendable {
    case triage, estimate, timeBlock, done
    var number: Int { rawValue + 1 }
    static var count: Int { allCases.count }
    var title: String {
        switch self { case .triage: "Triage"; case .estimate: "Estimate"; case .timeBlock: "Time-block"; case .done: "Done" }
    }
    /// "Step 2 of 4, Estimate"
    var accessibilityLabel: String { "Step \(number) of \(Self.count), \(title)" }
}

/// Why a task stays unscheduled after "Fit my day".
enum DayPlanSkip: String, Equatable, Sendable {
    case noEstimate, longerThanAnyGap, noRoom, noWorkingHours, evening
    var message: String {
        switch self {
        case .noEstimate: "Needs an estimate"
        case .longerThanAnyGap: "Longer than any free gap"
        case .noRoom: "No room left today"
        case .noWorkingHours: "No working hours today"
        case .evening: "Kept for this evening"
        }
    }
}

struct DayPlanPlacement: Equatable, Identifiable, Sendable {
    var taskID: String
    var start: Date
    var minutes: Int
    var id: String { taskID }
    var end: Date { start.addingTimeInterval(Double(minutes) * 60) }
}

struct DayPlanFit: Equatable, Sendable {
    struct Unplaced: Equatable, Identifiable, Sendable {
        var taskID: String
        var reason: DayPlanSkip
        var id: String { taskID }
    }
    /// Chronological.
    var placements: [DayPlanPlacement] = []
    /// Input order.
    var didntFit: [Unplaced] = []
    var placedMinutes: Int { placements.reduce(0) { $0 + $1.minutes } }
}

struct DayPlanTotals: Equatable, Sendable {
    var taskCount = 0
    var estimatedMinutes = 0
    var unestimatedCount = 0
    var workingMinutes = 0
    var busyMinutes = 0
    var freeMinutes: Int { max(0, workingMinutes - busyMinutes) }
    /// Minutes of estimated work beyond the free time, rounded up to five. Zero when it fits.
    var overMinutes: Int {
        let over = estimatedMinutes - freeMinutes
        return over > 0 ? DayPlan.roundedUp(over, to: 5) : 0
    }
    var isOver: Bool { overMinutes > 0 }
    var overNote: String? { isOver ? "About \(DayPlan.duration(overMinutes)) more than your free time" : nil }
    var capacityLabel: String { "\(DayPlan.duration(estimatedMinutes)) planned · \(DayPlan.duration(freeMinutes)) free" }
    var capacityAccessibility: String { "Capacity: \(DayPlan.spoken(estimatedMinutes)) planned, \(DayPlan.spoken(freeMinutes)) free" }
    /// 0...1 for a meter; full when over.
    var fraction: Double { freeMinutes > 0 ? min(1, Double(estimatedMinutes) / Double(freeMinutes)) : (estimatedMinutes > 0 ? 1 : 0) }
}

/// The capacity ring in the planner header: planned time against free time for one day.
/// Planned is the sum of `duration_minutes` of the day's open tasks; free is working hours minus timed calendar
/// events (see `DayPlan.totals`). Pure, so both apps and the tests read the same numbers.
struct CapacityRing: Equatable, Sendable {
    var plannedMinutes: Int
    var freeMinutes: Int
    var workingMinutes: Int
    var overMinutes: Int
    var unestimatedCount: Int
    init(totals: DayPlanTotals) {
        plannedMinutes = totals.estimatedMinutes; freeMinutes = totals.freeMinutes; workingMinutes = totals.workingMinutes
        overMinutes = totals.overMinutes; unestimatedCount = totals.unestimatedCount
    }
    /// Without working hours (a day off, or hours this version cannot read) there is no free time to compare with.
    var hasWorkingHours: Bool { workingMinutes > 0 }
    var isOver: Bool { hasWorkingHours && overMinutes > 0 }
    /// "Fit my day" is only offered when the plan does not fit.
    var offersFit: Bool { isOver }
    /// 0...1 of the ring; full when over or when work is planned with no free time.
    var fraction: Double {
        guard hasWorkingHours else { return 0 }
        return freeMinutes > 0 ? min(1, Double(plannedMinutes) / Double(freeMinutes)) : (plannedMinutes > 0 ? 1 : 0)
    }
    /// "9h planned · 6h free", or "9h planned. Set working hours to see what fits."
    var label: String {
        hasWorkingHours ? "\(DayPlan.duration(plannedMinutes)) planned · \(DayPlan.duration(freeMinutes)) free"
                        : "\(DayPlan.duration(plannedMinutes)) planned. Set working hours to see what fits."
    }
    /// "9 hours planned, 6 hours free, 3 hours over"
    var accessibilityLabel: String {
        var text = hasWorkingHours ? "Capacity: \(DayPlan.spoken(plannedMinutes)) planned, \(DayPlan.spoken(freeMinutes)) free"
                                   : "Capacity: \(DayPlan.spoken(plannedMinutes)) planned. Set working hours to see what fits."
        if isOver { text += ", \(DayPlan.spoken(overMinutes)) over" }
        if unestimatedCount > 0 { text += unestimatedCount == 1 ? ", 1 task without an estimate" : ", \(unestimatedCount) tasks without estimates" }
        return text
    }
}

/// What the Today header offers for the current day.
enum DayPlanPrompt: Equatable, Sendable { case plan, shutdown, planned, shutDown }

struct DayPlanState: Equatable, Sendable {
    var today: String
    var plannedIDs: [String] = []
    var planned = false
    var shutDown = false
    /// Rows of earlier days; removed with the next write.
    var expiredKeys: [String] = []
}

enum DayPlan {
    static let table = Planning.table
    static let plannedPrefix = "planning:day:"
    static let shutdownPrefix = "planning:shutdown:"
    /// Minutes kept free before and after anything already in the day.
    static let buffer = 5
    static let grid = 5
    /// Quick estimate chips, keys 1 to 4 on the Mac; key 5 is a custom value.
    static let chips: [Int] = [15, 30, 60, 120]
    /// Evening tasks, when the user opts in, are placed after working hours and never later than this.
    static let eveningEndMinute = 22 * 60
    /// Without usable working hours, the day is treated as over from here.
    static let fallbackEndMinute = 18 * 60

    static func plannedKey(_ day: String) -> String { plannedPrefix + day }
    static func shutdownKey(_ day: String) -> String { shutdownPrefix + day }

    // MARK: Formatting

    static func roundedUp(_ value: Int, to unit: Int) -> Int { unit > 0 ? ((value + unit - 1) / unit) * unit : value }

    /// "1h 30m", "45m", "2h".
    static func duration(_ minutes: Int) -> String {
        let minutes = max(0, minutes), h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m)m" }
        return m == 0 ? "\(h)h" : "\(h)h \(m)m"
    }
    /// "1 hour 30 minutes", for VoiceOver.
    static func spoken(_ minutes: Int) -> String {
        let minutes = max(0, minutes), h = minutes / 60, m = minutes % 60
        var parts: [String] = []
        if h > 0 { parts.append(h == 1 ? "1 hour" : "\(h) hours") }
        if m > 0 || h == 0 { parts.append(m == 1 ? "1 minute" : "\(m) minutes") }
        return parts.joined(separator: " ")
    }
    static func chipTitle(_ minutes: Int) -> String { duration(minutes) }

    /// "5 tasks · 4h 15m planned · finishes around 16:30". `finish` is already formatted for the user's locale.
    static func summaryLine(taskCount: Int, plannedMinutes: Int, finish: String?) -> String {
        var parts = [taskCount == 1 ? "1 task" : "\(taskCount) tasks", "\(duration(plannedMinutes)) planned"]
        if let finish { parts.append("finishes around \(finish)") }
        return parts.joined(separator: " · ")
    }

    // MARK: Which tasks

    /// Open, ordinary, top-level work planned for `day`. Headings, unsupported kinds, checklist children and
    /// completed tasks never enter the plan. Recurring tasks are ordinary here: this occurrence is today's work.
    static func todayTasks(_ tasks: [Record], day: String, calendar: Calendar = .current) -> [Record] {
        tasks.filter { Planning.eligible($0) && TaskPlanner.plannedDay($0, calendar: calendar) == day }
    }
    static func isTimed(_ task: Record, calendar: Calendar = .current) -> Bool { TaskPlanning.start(task, calendar: calendar) != nil }
    /// Priority bands first, the given order inside each band. The caller passes the manual order.
    static func prioritised(_ tasks: [Record]) -> [Record] {
        tasks.enumerated().sorted { $0.element.priority == $1.element.priority ? $0.offset < $1.offset : $0.element.priority < $1.element.priority }.map(\.element)
    }
    static func withoutEstimate(_ tasks: [Record]) -> [Record] { tasks.filter { $0.durationMinutes == nil } }

    // MARK: Steps

    /// The steps worth showing. Triage needs something to decide, Estimate needs a task, Time-block needs an
    /// estimated task that could be placed, and Done always closes the flow.
    static func eligibleSteps(triageCount: Int, today: [Record]) -> [DayPlanStep] {
        var steps: [DayPlanStep] = []
        if triageCount > 0 { steps.append(.triage) }
        if !today.isEmpty { steps.append(.estimate) }
        if today.contains(where: { $0.durationMinutes != nil }) { steps.append(.timeBlock) }
        steps.append(.done)
        return steps
    }
    static func next(after step: DayPlanStep, eligible: [DayPlanStep]) -> DayPlanStep {
        eligible.first { $0.rawValue > step.rawValue } ?? .done
    }
    static func previous(before step: DayPlanStep, eligible: [DayPlanStep]) -> DayPlanStep? {
        eligible.last { $0.rawValue < step.rawValue }
    }

    // MARK: Totals

    /// Free capacity comes from `PlannerCapacity` (working hours minus calendar events). All-day events are
    /// information, not busy time, so they never reduce it.
    static func totals(_ tasks: [Record], events: [PlannerEvent], on day: Date, hours: WorkingHours?, calendar: Calendar = .current) -> DayPlanTotals {
        let work = todayTasks(tasks, day: TaskPlanner.dayKey(day, calendar: calendar), calendar: calendar)
        let capacity = TaskPlanner.capacity(work, events: events.filter { !$0.allDay }, on: day, hours: hours, calendar: calendar)
        return DayPlanTotals(taskCount: work.count, estimatedMinutes: work.compactMap(\.durationMinutes).reduce(0, +),
                             unestimatedCount: work.filter { $0.durationMinutes == nil }.count,
                             workingMinutes: capacity.workingMinutes, busyMinutes: capacity.busyMinutes)
    }

    /// The header ring for `day`. All-day events never reduce free time (see `totals`).
    static func capacityRing(_ tasks: [Record], events: [PlannerEvent], on day: Date, hours: WorkingHours?, calendar: Calendar = .current) -> CapacityRing {
        CapacityRing(totals: totals(tasks, events: events, on: day, hours: hours, calendar: calendar))
    }

    /// The end of the latest timed, estimated task. Nil when nothing has both a time and an estimate.
    static func finishesAround(_ tasks: [Record], calendar: Calendar = .current) -> Date? {
        tasks.compactMap { task -> Date? in
            guard let start = TaskPlanning.start(task, calendar: calendar), let minutes = task.durationMinutes else { return nil }
            return start.addingTimeInterval(Double(minutes) * 60)
        }.max()
    }

    // MARK: Fit my day

    /// Places unscheduled, estimated tasks into the free slots of `day`, in priority then manual order.
    ///
    /// Slots are the working-hours window minus calendar events (all-day events do not block) minus tasks that
    /// already have a time, each padded by `buffer` minutes. Tasks go first-fit into the earliest slot that holds
    /// them, on a five-minute grid, never before `notBefore`. Every start is checked with `TaskPlanner.fields`
    /// (so an ambiguous clock time is skipped) and `TaskPlanner.conflicts`. Durations are real elapsed time, so a
    /// 23 or 25 hour day needs no special case. Tasks without an estimate, longer than any gap, or left without
    /// room stay unscheduled with a reason. Evening tasks stay untimed unless `placeEvening`, then they go after
    /// working hours and no later than 22:00.
    static func fit(tasks: [Record], events: [PlannerEvent], on day: Date, hours: WorkingHours?, eveningIDs: Set<String> = [],
                    placeEvening: Bool = false, notBefore: Date? = nil, buffer: Int = DayPlan.buffer, calendar: Calendar = .current) -> DayPlanFit {
        var result = DayPlanFit()
        let bounds = calendar.dateInterval(of: .day, for: day)
        let pad = Double(max(0, buffer)) * 60
        let timedEvents = events.filter { !$0.allDay && $0.end > $0.start }
        var busy = timedEvents.map(\.interval)
        var occupied: [Record] = []
        var candidates: [Record] = []
        for task in tasks where Planning.eligible(task) {
            if let start = TaskPlanning.start(task, calendar: calendar) {
                busy.append(DateInterval(start: start, end: start.addingTimeInterval(Double(task.durationMinutes ?? 0) * 60)))
                occupied.append(task)
            } else { candidates.append(task) }
        }
        let ordered = prioritised(candidates)
        let window = hours?.interval(on: day, calendar: calendar)
        let earliest = notBefore
        func region(_ interval: DateInterval?) -> DateInterval? {
            guard var interval else { return nil }
            if let earliest { interval = DateInterval(start: max(interval.start, earliest), end: max(interval.end, max(interval.start, earliest))) }
            return interval.duration > 0 ? interval : nil
        }
        var daytime = region(window).map { gaps(in: $0, busy: busy, pad: pad) } ?? []
        var evening: [DateInterval] = []
        if placeEvening, let window, let bounds,
           let end = TaskPlanning.wallTime(day: bounds.start, hour: eveningEndMinute / 60, minute: eveningEndMinute % 60, calendar: calendar),
           end > window.end, let area = region(DateInterval(start: window.end, end: min(end, bounds.end))) {
            evening = gaps(in: area, busy: busy, pad: pad)
        }
        let daytimeLongest = daytime.map(\.duration).max() ?? 0
        let eveningLongest = evening.map(\.duration).max() ?? 0
        let dayStart = bounds?.start ?? calendar.startOfDay(for: day)

        for task in ordered {
            guard let minutes = task.durationMinutes else { result.didntFit.append(.init(taskID: task.id, reason: .noEstimate)); continue }
            let isEvening = eveningIDs.contains(task.id)
            if isEvening && !placeEvening { result.didntFit.append(.init(taskID: task.id, reason: .evening)); continue }
            let length = Double(minutes) * 60
            var pool = isEvening ? evening : daytime
            var placed: Date?
            search: for index in pool.indices {
                var start = roundedUp(pool[index].start, from: dayStart)
                while start.addingTimeInterval(length) <= pool[index].end {
                    if (try? TaskPlanner.fields(task: task, start: start, calendar: calendar)) != nil,
                       TaskPlanner.conflicts(task: task, start: start, minutes: minutes, tasks: occupied, events: timedEvents, calendar: calendar).isEmpty {
                        placed = start
                        let next = roundedUp(start.addingTimeInterval(length + pad), from: dayStart)
                        if next < pool[index].end { pool[index] = DateInterval(start: next, end: pool[index].end) } else { pool.remove(at: index) }
                        break search
                    }
                    start = start.addingTimeInterval(Double(grid) * 60)
                }
            }
            if isEvening { evening = pool } else { daytime = pool }
            if let placed {
                result.placements.append(.init(taskID: task.id, start: placed, minutes: minutes))
                if let fields = try? TaskPlanner.fields(task: task, start: placed, calendar: calendar) {
                    var copy = task; for (key, value) in fields { copy[key] = value }
                    occupied.append(copy)
                }
                continue
            }
            let longest = isEvening ? eveningLongest : daytimeLongest
            let reason: DayPlanSkip = window == nil ? .noWorkingHours : (longest > 0 && length > longest ? .longerThanAnyGap : .noRoom)
            result.didntFit.append(.init(taskID: task.id, reason: reason))
        }
        result.placements.sort { $0.start == $1.start ? $0.taskID < $1.taskID : $0.start < $1.start }
        return result
    }

    /// Free intervals inside `region`, after removing each busy interval padded by `pad` seconds on both sides.
    static func gaps(in region: DateInterval, busy: [DateInterval], pad: TimeInterval) -> [DateInterval] {
        let blocked = busy.map { DateInterval(start: $0.start.addingTimeInterval(-pad), end: $0.end.addingTimeInterval(pad)) }
            .filter { $0.end > region.start && $0.start < region.end }.sorted { $0.start < $1.start }
        var cursor = region.start, free: [DateInterval] = []
        for block in blocked {
            if block.start > cursor { free.append(DateInterval(start: cursor, end: min(block.start, region.end))) }
            cursor = max(cursor, block.end)
            if cursor >= region.end { break }
        }
        if cursor < region.end { free.append(DateInterval(start: cursor, end: region.end)) }
        return free.filter { $0.duration > 0 }
    }

    /// The next point on the five-minute grid anchored at the start of the day, never earlier than `date`.
    static func roundedUp(_ date: Date, from dayStart: Date) -> Date {
        let step = Double(grid) * 60, elapsed = date.timeIntervalSince(dayStart)
        let steps = (elapsed / step - 1e-9).rounded(.up)
        return dayStart.addingTimeInterval(max(0, steps) * step)
    }

    /// The first start at which one task fits, for the "Place at…" suggestion. Nil when nothing fits.
    static func firstSlot(for task: Record, tasks: [Record], events: [PlannerEvent], on day: Date, hours: WorkingHours?, notBefore: Date? = nil, calendar: Calendar = .current) -> Date? {
        var solo = task
        for key in ["due_time", "time_zone", "scheduled_at"] { solo[key] = .null }
        return fit(tasks: [solo] + tasks.filter { $0.id != task.id && isTimed($0, calendar: calendar) }, events: events, on: day, hours: hours, notBefore: notBefore, calendar: calendar)
            .placements.first { $0.taskID == task.id }?.start
    }

    /// The task rows as they will be after the fit, for the preview timeline. Failures of `fields` cannot happen
    /// for a placement `fit` produced, but are skipped rather than trusted.
    static func fieldChanges(_ fit: DayPlanFit, tasks: [Record], calendar: Calendar = .current) -> [(task: Record, fields: [String: JSON])] {
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return fit.placements.compactMap { placement in
            guard let task = byID[placement.taskID], let fields = try? TaskPlanner.fields(task: task, start: placement.start, calendar: calendar), !fields.isEmpty else { return nil }
            return (task, fields)
        }
    }
    static func applying(_ fit: DayPlanFit, to tasks: [Record], calendar: Calendar = .current) -> [Record] {
        let changes = Dictionary(fieldChanges(fit, tasks: tasks, calendar: calendar).map { ($0.task.id, $0.fields) }, uniquingKeysWith: { first, _ in first })
        return tasks.map { task in
            guard let fields = changes[task.id] else { return task }
            var copy = task; for (key, value) in fields { copy[key] = value }
            return copy
        }
    }

    static func estimateFields(minutes: Int) throws -> [String: JSON] {
        guard (1...10080).contains(minutes) else { throw PlannerFailure(message: "Choose an estimate between 1 minute and 7 days.") }
        return ["duration_minutes": .number(Double(minutes))]
    }

    // MARK: Header prompt

    /// Whether working hours are over at `now`. Without hours for today, the day ends at 18:00.
    static func isAfterWorkingHours(now: Date, hours: WorkingHours?, calendar: Calendar = .current) -> Bool {
        if let end = hours?.interval(on: now, calendar: calendar)?.end { return now >= end }
        guard let bounds = calendar.dateInterval(of: .day, for: now),
              let fallback = TaskPlanning.wallTime(day: bounds.start, hour: fallbackEndMinute / 60, minute: fallbackEndMinute % 60, calendar: calendar) else { return false }
        return now >= fallback
    }

    /// The Today header: a gentle prompt to plan until the day is planned, a shutdown prompt once working hours
    /// are over, and a quiet confirmation afterwards. Nil when there is nothing to offer.
    /// Shut down is offered only after working hours and only for a day that has something to close: it was planned, or a
    /// task was completed today (`completedToday`). A fresh day with nothing done is not asked to shut down (mac-r2 L-10).
    static func prompt(state: DayPlanState, now: Date, hours: WorkingHours?, hasWork: Bool, completedToday: Int = 0, calendar: Calendar = .current) -> DayPlanPrompt? {
        if state.shutDown { return .shutDown }
        if isAfterWorkingHours(now: now, hours: hours, calendar: calendar) { return state.planned || completedToday > 0 ? .shutdown : nil }
        if state.planned { return .planned }
        return hasWork ? .plan : nil
    }

    // MARK: Planned-today state

    static func state(rows: [Record], account: String, today: String) -> DayPlanState {
        var state = DayPlanState(today: today)
        var seen = Set<String>()
        for row in rows where seen.insert(row.id).inserted && row.string("user_id") == account && !account.isEmpty {
            if row.id.hasPrefix(plannedPrefix) {
                let day = String(row.id.dropFirst(plannedPrefix.count))
                guard Dates.parse(day) != nil else { continue }
                if day == today { state.planned = true; state.plannedIDs = Planning.ids(row, account: account) } else if day < today { state.expiredKeys.append(row.id) }
            } else if row.id.hasPrefix(shutdownPrefix) {
                let day = String(row.id.dropFirst(shutdownPrefix.count))
                guard Dates.parse(day) != nil else { continue }
                if day == today { state.shutDown = true } else if day < today { state.expiredKeys.append(row.id) }
            }
        }
        state.expiredKeys.sort()
        return state
    }

    private static func upsert(_ key: String, ids: [String], rows: [Record], account: String) throws -> Mutation {
        guard !account.isEmpty else { throw AppFailure(message: "Open your workspace before planning tasks.") }
        guard key.utf8.count <= Planning.maxKeyBytes, ids.count <= Planning.maxIDs else { throw AppFailure(message: "This planning list could not be saved.") }
        let existing = rows.first { $0.id == key }
        guard existing == nil || existing?.string("user_id") == account else { throw AppFailure(message: "This planning list belongs to another workspace.") }
        return Mutation(table: table, recordID: key, method: existing == nil ? "POST" : "PATCH",
                        fields: ["id": .string(key), "user_id": .string(account), "ids": .array(ids.map(JSON.string))])
    }
    private static func cleanup(_ state: DayPlanState, rows: [Record], account: String) -> [Mutation] {
        state.expiredKeys.compactMap { key in
            rows.contains { $0.id == key && $0.string("user_id") == account } ? Mutation(table: table, recordID: key, method: "DELETE", fields: [:]) : nil
        }
    }

    /// Records that today was planned, with the ids planned. Nothing is written when the same ids are already saved.
    static func markPlanned(ids: [String], rows: [Record], account: String, today: String) throws -> [Mutation] {
        let state = state(rows: rows, account: account, today: today)
        var seen = Set<String>()
        let unique = ids.filter { !$0.isEmpty && seen.insert($0).inserted }
        if state.planned && state.plannedIDs == unique && state.expiredKeys.isEmpty { return [] }
        return cleanup(state, rows: rows, account: account) + [try upsert(plannedKey(today), ids: unique, rows: rows, account: account)]
    }
    static func markShutdown(rows: [Record], account: String, today: String) throws -> [Mutation] {
        let state = state(rows: rows, account: account, today: today)
        if state.shutDown && state.expiredKeys.isEmpty { return [] }
        return cleanup(state, rows: rows, account: account) + (state.shutDown ? [] : [try upsert(shutdownKey(today), ids: [], rows: rows, account: account)])
    }

    // MARK: Shutdown

    /// Root tasks completed on `day`, from their completion stamps.
    static func completedCount(_ tasks: [Record], on day: Date, calendar: Calendar = .current) -> Int {
        guard let bounds = calendar.dateInterval(of: .day, for: day) else { return 0 }
        // One parser pair for the whole count: a formatter per completed task made the Today hero slow on large lists.
        var instants = TaskPlanning.InstantRead()
        return tasks.filter { task in
            guard task.completed, LegacySubtaskReference.path(task.id) == nil, let at = instants.instant(task.string("completed_at")) else { return false }
            return at >= bounds.start && at < bounds.end
        }.count
    }

    /// Still-open work planned for today: due today, or listed in today's plan and not moved on. Order is kept.
    static func openForShutdown(_ tasks: [Record], plannedIDs: [String], day: String, calendar: Calendar = .current) -> [Record] {
        let planned = Set(plannedIDs)
        return tasks.filter { task in
            guard Planning.eligible(task) else { return false }
            let planDay = TaskPlanner.plannedDay(task, calendar: calendar)
            return planDay == day || (planned.contains(task.id) && !planDay.isEmpty && planDay <= day)
        }
    }

    static let closingLines = [
        "That's a day. Rest well.",
        "Good work today. Tomorrow can wait.",
        "The day is closed. Enjoy your evening.",
        "Nicely done. Step away with a clear head.",
        "You showed up today. That counts.",
    ]
    /// One line per civil day, stable while the sheet is open.
    static func closingLine(for day: String) -> String {
        let seed = day.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 10_007 }
        return closingLines[seed % closingLines.count]
    }
    /// "7-day streak", when goals are on and a daily streak is running.
    static func streakText(_ summary: MomentumSummary?) -> String? {
        guard let summary, summary.hasDailyGoal, summary.dailyStreak.length > 0 else { return nil }
        return "\(summary.dailyStreak.length)-day streak"
    }
}

// MARK: - Today ring (design review, redesign round 2)

/// One task's share of the Today header ring: its project colour, sized by its estimate.
struct RingSegment: Equatable, Identifiable, Sendable {
    var id: String
    var projectID: String
    var minutes: Int
    var done: Bool
    /// Where the segment starts and how long it is, as fractions of the full circle (0...1).
    var start: Double
    var length: Double
}

/// Today's header: a ring whose segments are today's estimated tasks (done ones at full colour, open ones as a tint)
/// on a track that stands for free capacity, beside "4h 10m of 6h". Free time and working hours come from
/// `DayPlan.capacityRing`, so the header and the planner always agree.
struct TodayRing: Equatable, Sendable {
    var segments: [RingSegment]
    /// Estimated minutes of today's tasks, open and done.
    var plannedMinutes: Int
    var doneMinutes: Int
    var freeMinutes: Int
    var hasWorkingHours: Bool
    var taskCount: Int
    var doneCount: Int
    var unestimatedCount: Int

    /// "4h 10m"
    var figure: String { DayPlan.duration(plannedMinutes) }
    /// "of 6h", or nil without working hours.
    var capacity: String? { hasWorkingHours ? "of " + DayPlan.duration(freeMinutes) : nil }
    var isOver: Bool { hasWorkingHours && plannedMinutes > freeMinutes }
    /// Round 3: the part of the circle no task covers (free time not yet planned), as a start and length in fractions of
    /// the circle. Only this part shows a track, as a dashed hairline; planned work has no grey under it.
    var remainder: (start: Double, length: Double) {
        let end = min(1, segments.last.map { $0.start + $0.length } ?? 0)
        return (end, max(0, 1 - end))
    }
    /// Where a task's segment is centred, as a fraction of the circle clockwise from 12 o'clock: the fold flies there.
    func midpoint(of id: String) -> Double? {
        segments.first { $0.id == id }.map { $0.start + $0.length / 2 }
    }
    /// Minutes planned beyond the free time. Zero without working hours, where there is nothing to be over.
    var overMinutes: Int { hasWorkingHours ? max(0, plannedMinutes - freeMinutes) : 0 }
    /// The overflow as a fraction of the free time, 0...1: the length of the thin outer arc on an overbooked day
    /// (7h 30m of 6h is a quarter of the circle).
    var overflowFraction: Double { hasWorkingHours && freeMinutes > 0 ? min(1, Double(overMinutes) / Double(freeMinutes)) : (overMinutes > 0 ? 1 : 0) }
    /// The same ring without its segments: a day off draws only the dashed outline, whatever is planned on it.
    var outline: TodayRing { var copy = self; copy.segments = []; return copy }
    /// One VoiceOver label carrying every figure the ring shows.
    var accessibilityLabel: String { accessibilityLabel(for: "Today") }
    /// The same label for another day or period, for example "Monday" or "This week".
    func accessibilityLabel(for name: String, reportsOver: Bool = false) -> String {
        var text = "\(name): \(DayPlan.spoken(plannedMinutes)) planned"
        text += hasWorkingHours ? " of \(DayPlan.spoken(freeMinutes)) free" : ". Working hours not set"
        if reportsOver && overMinutes > 0 { text += ", \(DayPlan.spoken(overMinutes)) over" }
        if doneMinutes > 0 { text += ", \(DayPlan.spoken(doneMinutes)) done" }
        if taskCount > 0 { text += ". \(doneCount) of \(taskCount) " + (taskCount == 1 ? "task" : "tasks") + " done" }
        if unestimatedCount > 0 { text += unestimatedCount == 1 ? ", 1 without an estimate" : ", \(unestimatedCount) without estimates" }
        return text
    }
}

extension DayPlan {
    /// The ring for `day`. Segments are today's ordinary top-level tasks with an estimate, open or done, timed tasks
    /// first by start, then the given order. The ring's full circle is the larger of free time and planned time, so the
    /// grey track left over is free capacity and an over-full day fills the ring. Without working hours the segments
    /// share the whole circle and the caller draws a dashed track.
    static func todayRing(_ tasks: [Record], events: [PlannerEvent], on day: Date, hours: WorkingHours?, calendar: Calendar = .current) -> TodayRing {
        ring(for: day, tasks: tasks, events: events, hours: hours, calendar: calendar)
    }
    /// The ring for any date: Today's header, an Upcoming day header and a Weekly review day all read this one function.
    /// Events outside `day` never reduce its free time, so callers may pass whatever they have loaded.
    static func ring(for day: Date, tasks: [Record], events: [PlannerEvent], hours: WorkingHours?, calendar: Calendar = .current) -> TodayRing {
        let key = TaskPlanner.dayKey(day, calendar: calendar)
        let capacity = capacityRing(tasks, events: events, on: day, hours: hours, calendar: calendar)
        let todays = tasks.enumerated().filter { _, task in
            !task.id.isEmpty && TaskKind.mayComplete(task) && LegacySubtaskReference.path(task.id) == nil && TaskPlanner.plannedDay(task, calendar: calendar) == key
        }
        let ordered = todays.sorted { a, b in
            let sa = TaskPlanning.start(a.element, calendar: calendar), sb = TaskPlanning.start(b.element, calendar: calendar)
            switch (sa, sb) {
            case let (x?, y?): return x == y ? a.offset < b.offset : x < y
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return a.offset < b.offset
            }
        }.map(\.element)
        let estimated = ordered.filter { $0.durationMinutes != nil }
        let planned = estimated.reduce(0) { $0 + ($1.durationMinutes ?? 0) }
        let done = estimated.filter(\.completed).reduce(0) { $0 + ($1.durationMinutes ?? 0) }
        let whole = capacity.hasWorkingHours ? max(capacity.freeMinutes, planned) : planned
        var cursor = 0.0
        var segments: [RingSegment] = []
        if whole > 0 {
            for task in estimated {
                let minutes = task.durationMinutes ?? 0
                let length = Double(minutes) / Double(whole)
                segments.append(RingSegment(id: task.id, projectID: task.string("project_id"), minutes: minutes, done: task.completed, start: cursor, length: length))
                cursor += length
            }
        }
        return TodayRing(segments: segments, plannedMinutes: planned, doneMinutes: done, freeMinutes: capacity.freeMinutes,
                         hasWorkingHours: capacity.hasWorkingHours, taskCount: ordered.count, doneCount: ordered.filter(\.completed).count,
                         unestimatedCount: ordered.filter { $0.durationMinutes == nil }.count)
    }
}

// MARK: - The ring on every list (design review round 6)

/// What an Upcoming day header says beside its ring: a bold lead and a secondary rest, "4h 10m" + " of 6h".
struct DayFigure: Equatable, Sendable {
    var lead: String
    /// The lead is crimson: the day is overbooked ("1h 30m over").
    var leadIsAlert = false
    var rest: String
    var text: String { lead + rest }
}

/// One project's estimated work due this week: a ring that is the whole circle (no free-time remainder) with the done
/// part lit, beside "1h 30m of 5h 45m this week" and one plain sentence about its share of the planned week.
struct ProjectWeekRing: Equatable, Sendable {
    var ring: TodayRing
    var plannedMinutes: Int
    var doneMinutes: Int
    /// Estimated minutes due this week across every project, open and done.
    var weekPlannedMinutes: Int
    /// "1h 30m", the done part.
    var figure: String { DayPlan.duration(doneMinutes) }
    /// "of 5h 45m this week"
    var rest: String { "of \(DayPlan.duration(plannedMinutes)) this week" }
    var share: Double { weekPlannedMinutes > 0 ? Double(plannedMinutes) / Double(weekPlannedMinutes) : 0 }
    /// "About a third of your planned week". Nil when the week has no planned time.
    var shareLine: String? {
        guard weekPlannedMinutes > 0, plannedMinutes > 0 else { return nil }
        let s = share
        let phrase: String
        switch s {
        case ..<0.08: phrase = "A small part of"
        case ..<0.15: phrase = "About a tenth of"
        case ..<0.225: phrase = "About a fifth of"
        case ..<0.29: phrase = "About a quarter of"
        case ..<0.4: phrase = "About a third of"
        case ..<0.57: phrase = "About half of"
        case ..<0.71: phrase = "About two thirds of"
        case ..<0.8: phrase = "About three quarters of"
        case ..<0.95: phrase = "Most of"
        case ..<1: phrase = "Nearly all of"
        default: phrase = "All of"
        }
        return phrase + " your planned week"
    }
    var accessibilityLabel: String { "This week: \(DayPlan.spoken(doneMinutes)) done of \(DayPlan.spoken(plannedMinutes))" + (shareLine.map { ". " + $0 } ?? "") }
}

extension DayPlan {
    /// "4h 10m of 6h", "1h 30m over · 7h 30m of 6h", "Day off · 1 task", or empty when nothing is planned. `hours` tells a day off (hours set, this day not
    /// in them) from hours never set, which says "4h 10m planned" and leaves the ring dashed.
    static func dayFigure(_ ring: TodayRing, hours: WorkingHours?) -> DayFigure {
        // Nothing planned on a working day: no figure at all, the empty ring track and the list already say so.
        if ring.plannedMinutes == 0 && (ring.hasWorkingHours || hours == nil) { return DayFigure(lead: "", rest: "") }
        if ring.hasWorkingHours {
            if ring.overMinutes > 0 {
                return DayFigure(lead: duration(ring.overMinutes) + " over", leadIsAlert: true, rest: " · \(duration(ring.plannedMinutes)) of \(duration(ring.freeMinutes))")
            }
            return DayFigure(lead: ring.figure, rest: " " + (ring.capacity ?? ""))
        }
        if hours == nil { return DayFigure(lead: ring.figure, rest: " planned") }
        return DayFigure(lead: "", rest: ring.taskCount == 0 ? "Day off" : "Day off · " + (ring.taskCount == 1 ? "1 task" : "\(ring.taskCount) tasks"))
    }
    /// Hours are set and this day is not one of them.
    static func isDayOff(_ ring: TodayRing, hours: WorkingHours?) -> Bool { hours != nil && !ring.hasWorkingHours }
    /// VoiceOver for a day header ring, for example "Monday 16 Nov: 7 hours 30 minutes planned of 6 hours free, 1 hour 30 minutes over".
    static func dayRingLabel(_ ring: TodayRing, name: String, hours: WorkingHours?) -> String {
        if !ring.hasWorkingHours && hours != nil {
            return name + ": day off" + (ring.taskCount == 0 ? "" : ", " + (ring.taskCount == 1 ? "1 task" : "\(ring.taskCount) tasks"))
        }
        return ring.accessibilityLabel(for: name, reportsOver: true)
    }

    /// `ring(for:)` for several days at once, keyed by day key. Tasks are sorted into their days in one pass, so a list of
    /// two weeks costs one scan of the tasks rather than fourteen.
    static func rings(for days: [Date], tasks: [Record], events: [PlannerEvent], hours: WorkingHours?, calendar: Calendar = .current) -> [String: TodayRing] {
        let keys = Set(days.map { TaskPlanner.dayKey($0, calendar: calendar) })
        var buckets: [String: [Record]] = [:]
        for task in tasks {
            let key = TaskPlanner.plannedDay(task, calendar: calendar)
            if keys.contains(key) { buckets[key, default: []].append(task) }
        }
        var result: [String: TodayRing] = [:]
        for day in days {
            let key = TaskPlanner.dayKey(day, calendar: calendar)
            result[key] = ring(for: day, tasks: buckets[key] ?? [], events: events, hours: hours, calendar: calendar)
        }
        return result
    }

    /// The seven days of the week that contains `day`, first weekday per the calendar.
    static func weekDays(containing day: Date, calendar: Calendar = .current) -> [Date] {
        guard let start = calendar.dateInterval(of: .weekOfYear, for: day)?.start else { return [] }
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }
    /// Estimated, ordinary, top-level tasks due on any of `days`, open or done, in day order then the given order.
    private static func estimatedTasks(_ tasks: [Record], days: [Date], calendar: Calendar) -> [Record] {
        let keys = days.map { TaskPlanner.dayKey($0, calendar: calendar) }
        let index = Dictionary(keys.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        return tasks.enumerated().compactMap { offset, task -> (Int, Int, Record)? in
            guard !task.id.isEmpty, task.durationMinutes != nil, TaskKind.mayComplete(task), LegacySubtaskReference.path(task.id) == nil,
                  let day = index[TaskPlanner.plannedDay(task, calendar: calendar)] else { return nil }
            return (day, offset, task)
        }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map { $0.2 }
    }
    /// One project's estimated work due in the week that contains `day`. Nil when the project has nothing estimated that
    /// week, so the page hides the block. Done work comes first around the circle so the lit part reads as progress.
    static func projectWeekRing(_ tasks: [Record], project: String, on day: Date, calendar: Calendar = .current) -> ProjectWeekRing? {
        guard !project.isEmpty else { return nil }
        let week = estimatedTasks(tasks, days: weekDays(containing: day, calendar: calendar), calendar: calendar)
        let mine = week.filter { $0.string("project_id") == project }
        let planned = mine.reduce(0) { $0 + ($1.durationMinutes ?? 0) }
        guard planned > 0 else { return nil }
        let ordered = mine.filter(\.completed) + mine.filter { !$0.completed }
        var cursor = 0.0
        let segments = ordered.map { task -> RingSegment in
            let minutes = task.durationMinutes ?? 0, length = Double(minutes) / Double(planned)
            defer { cursor += length }
            return RingSegment(id: task.id, projectID: project, minutes: minutes, done: task.completed, start: cursor, length: length)
        }
        let done = mine.filter(\.completed).reduce(0) { $0 + ($1.durationMinutes ?? 0) }
        let ring = TodayRing(segments: segments, plannedMinutes: planned, doneMinutes: done, freeMinutes: planned, hasWorkingHours: true,
                             taskCount: mine.count, doneCount: mine.filter(\.completed).count, unestimatedCount: 0)
        return ProjectWeekRing(ring: ring, plannedMinutes: planned, doneMinutes: done, weekPlannedMinutes: week.reduce(0) { $0 + ($1.durationMinutes ?? 0) })
    }
}

/// Upcoming's quiet days (mac-r2 L-7): a run of two or more days with nothing planned reads as one line,
/// "Mon 23 – Fri 27 · nothing planned", instead of repeating "Nothing planned" under every day header.
enum UpcomingDayRuns {
    enum Item: Equatable {
        case day(String)
        /// Consecutive empty days; `first` and `last` are the day keys at either end, `count` is how many days.
        case quiet(first: String, last: String, count: Int)
    }
    /// `days` are day keys in order with whether each has nothing planned. Days in `keeping` (today) are never folded
    /// into a run, and `minimumRun` is how many consecutive empty days it takes to fold.
    static func collapse(_ days: [(day: String, isEmpty: Bool)], keeping: Set<String> = [], minimumRun: Int = 2) -> [Item] {
        var items: [Item] = []
        var run: [String] = []
        func flush() {
            if run.count >= minimumRun, let first = run.first, let last = run.last { items.append(.quiet(first: first, last: last, count: run.count)) }
            else { items.append(contentsOf: run.map(Item.day)) }
            run = []
        }
        for entry in days {
            if entry.isEmpty && !keeping.contains(entry.day) { run.append(entry.day) }
            else { flush(); items.append(.day(entry.day)) }
        }
        flush()
        return items
    }
}

// MARK: - The day ring as Today's hero, and Plan into the ring (day-ring design round, frames A, C, D, E, F)

/// What the Today hero says to the right of its 72pt ring: a figure ("4h 30m of 7h 30m", or "1h 15m over · 8h 45m of
/// 7h 30m" with the lead in crimson) over one quieter line ("3h free · 1h 30m done"). An empty day (no estimates) has
/// no figure: the header teaches instead (`isEmpty`).
struct DayHeroFigure: Equatable, Sendable {
    var figure: DayFigure
    var meta: String
    var isEmpty: Bool { figure.text.isEmpty }
}

/// The figures a drag over the ring previews: the ring with the task's lit ghost segment appended, the tooltip
/// "Drop to plan · +45m → 5h 15m of 7h 30m", and the header figure as it would read after the drop.
struct RingDropPreview: Equatable, Sendable {
    /// The ring as it would be after the drop; `ghostID` names the segment to draw as the ghost (nil without an estimate).
    var ring: TodayRing
    var ghostID: String?
    var addedMinutes: Int?
    var tooltip: String
    var hero: DayHeroFigure
}

/// Candidates for Plan your day's tray, under three headings. Every task is open, ordinary and top-level, not in
/// Someday and not already in Today (due today, or overdue by less than `DayPlan.waitingOverdueDays`).
struct PlanCandidates: Equatable, Sendable {
    /// "Inbox": unscheduled work added recently (undated, created within `DayPlan.waitingUndatedDays`), newest first.
    var inbox: [Record]
    /// "Tomorrow": planned for tomorrow, in the given order.
    var tomorrow: [Record]
    /// "Waiting a while": undated for `waitingUndatedDays` or more, or overdue by `waitingOverdueDays` or more, oldest first.
    var waiting: [Record]
    var isEmpty: Bool { inbox.isEmpty && tomorrow.isEmpty && waiting.isEmpty }
    var all: [Record] { inbox + tomorrow + waiting }
}

extension TodayRing {
    /// This ring with one more task appended as the last segment. The circle is rescaled exactly as `DayPlan.ring(for:)`
    /// would: the larger of free and planned time (planned alone without working hours). Zero or nil minutes add nothing.
    func adding(id: String, projectID: String, minutes: Int?) -> TodayRing {
        guard let minutes, minutes > 0 else { return self }
        var copy = self
        copy.plannedMinutes += minutes
        copy.taskCount += 1
        let whole = hasWorkingHours ? max(freeMinutes, copy.plannedMinutes) : copy.plannedMinutes
        guard whole > 0 else { return copy }
        var cursor = 0.0
        copy.segments = (segments + [RingSegment(id: id, projectID: projectID, minutes: minutes, done: false, start: 0, length: 0)]).map { segment in
            var next = segment
            next.start = cursor
            next.length = Double(segment.minutes) / Double(whole)
            cursor += next.length
            return next
        }
        return copy
    }
}

extension DayPlan {
    /// "Inbox" holds undated work younger than this many days; older undated work is "Waiting a while".
    static let waitingUndatedDays = 14
    /// Overdue work this many days or more is "Waiting a while"; more recent overdue work is already in Today.
    static let waitingOverdueDays = 7
    /// Each tray heading shows at most this many tasks.
    static let candidateLimit = 8

    /// Frame A's right-hand figure. Within the hours: "4h 30m" + " of 7h 30m" over "3h free · 1h 30m done". Overbooked
    /// (frame E): "1h 15m over" (alert) + " · 8h 45m of 7h 30m"; the second line is then the fix suggestion, which the
    /// caller supplies. Without working hours: "4h 30m" + " planned". Nothing estimated: empty (frame F).
    static func heroFigure(_ ring: TodayRing, suggestion: String? = nil) -> DayHeroFigure {
        guard ring.plannedMinutes > 0 else { return DayHeroFigure(figure: DayFigure(lead: "", rest: ""), meta: "") }
        let done = ring.doneMinutes > 0 ? duration(ring.doneMinutes) + " done" : nil
        guard ring.hasWorkingHours else {
            return DayHeroFigure(figure: DayFigure(lead: ring.figure, rest: " planned"), meta: done ?? "")
        }
        if ring.overMinutes > 0 {
            return DayHeroFigure(figure: DayFigure(lead: duration(ring.overMinutes) + " over", leadIsAlert: true, rest: " · \(ring.figure) of \(duration(ring.freeMinutes))"),
                                 meta: suggestion ?? done ?? "")
        }
        let free = ring.freeMinutes - ring.plannedMinutes
        let freeText = free > 0 ? duration(free) + " free" : "No free time left"
        return DayHeroFigure(figure: DayFigure(lead: ring.figure, rest: " of " + duration(ring.freeMinutes)), meta: [freeText, done].compactMap { $0 }.joined(separator: " · "))
    }

    /// Frame C: a task held over the ring. Its estimate joins the ring as a ghost segment, the tooltip reads
    /// "Drop to plan · +45m → 5h 15m of 7h 30m" and the header previews "5h 15m of 7h 30m" over "2h 15m free after this".
    /// Without an estimate there is no ghost and the tooltip reads "Drop to plan · no estimate yet".
    static func dropPreview(_ ring: TodayRing, id: String, projectID: String, minutes: Int?) -> RingDropPreview {
        guard let minutes, minutes > 0 else {
            return RingDropPreview(ring: ring, ghostID: nil, addedMinutes: nil, tooltip: "Drop to plan · no estimate yet", hero: heroFigure(ring))
        }
        let after = ring.adding(id: id, projectID: projectID, minutes: minutes)
        let total = after.hasWorkingHours ? "\(after.figure) of \(duration(after.freeMinutes))" : "\(after.figure) planned"
        let meta: String
        if !after.hasWorkingHours { meta = "\(after.figure) planned after this" }
        else if after.overMinutes > 0 { meta = "\(duration(after.overMinutes)) over after this" }
        else if after.freeMinutes > after.plannedMinutes { meta = "\(duration(after.freeMinutes - after.plannedMinutes)) free after this" }
        else { meta = "No free time left after this" }
        let figure = after.hasWorkingHours ? DayFigure(lead: after.figure, rest: " of " + duration(after.freeMinutes)) : DayFigure(lead: after.figure, rest: " planned")
        return RingDropPreview(ring: after, ghostID: id, addedMinutes: minutes, tooltip: "Drop to plan · +\(duration(minutes)) → \(total)",
                               hero: DayHeroFigure(figure: figure, meta: meta))
    }

    /// Frame D's toast: "Planned “Draft the newsletter intro” for today · 45m".
    static func plannedToast(title: String, minutes: Int?) -> String {
        let name = title.isEmpty ? "Untitled task" : title
        return "Planned \u{201C}\(name)\u{201D} for today" + (minutes.map { $0 > 0 ? " · " + duration($0) : "" } ?? "")
    }

    /// The tray's candidates on `today`. See `PlanCandidates` for the three headings and their order. `someday` is the
    /// listed Someday ids (they stay out); each heading is capped at `limit`.
    static func planCandidates(_ tasks: [Record], today: Date, someday: Set<String> = [], limit: Int = candidateLimit, calendar: Calendar = .current) -> PlanCandidates {
        let todayKey = TaskPlanner.dayKey(today, calendar: calendar)
        let start = calendar.startOfDay(for: today)
        let tomorrowKey = calendar.date(byAdding: .day, value: 1, to: start).map { TaskPlanner.dayKey($0, calendar: calendar) } ?? ""
        let overdueCutoff = calendar.date(byAdding: .day, value: -waitingOverdueDays, to: start).map { TaskPlanner.dayKey($0, calendar: calendar) } ?? ""
        let undatedCutoff = calendar.date(byAdding: .day, value: -waitingUndatedDays, to: start) ?? start
        var inbox: [(Record, String)] = [], tomorrow: [Record] = [], waiting: [(Record, String)] = []
        for task in tasks where Planning.eligible(task) && task.string("parent_id").isEmpty && !Planning.isSomeday(task, listed: someday, calendar: calendar) {
            let day = TaskPlanner.plannedDay(task, calendar: calendar)
            let created = TaskPlanning.instant(task.string("created_at"))
            if day == tomorrowKey {
                tomorrow.append(task)
            } else if day.isEmpty {
                if let created, created < undatedCutoff { waiting.append((task, TaskPlanner.dayKey(created, calendar: calendar))) }
                else { inbox.append((task, task.string("created_at"))) }
            } else if day < todayKey && day <= overdueCutoff {
                waiting.append((task, day))
            }
        }
        let newestFirst = inbox.enumerated().sorted { $0.element.1 == $1.element.1 ? $0.offset < $1.offset : $0.element.1 > $1.element.1 }.map(\.element.0)
        let oldestFirst = waiting.enumerated().sorted { $0.element.1 == $1.element.1 ? $0.offset < $1.offset : $0.element.1 < $1.element.1 }.map(\.element.0)
        return PlanCandidates(inbox: Array(newestFirst.prefix(limit)), tomorrow: Array(tomorrow.prefix(limit)), waiting: Array(oldestFirst.prefix(limit)))
    }

    /// Frame E: the smallest set of today's open, unscheduled (untimed), estimated tasks whose move to tomorrow brings
    /// the day back within its hours. One task is preferred: the smallest that is big enough on its own (the later one
    /// on a tie). Otherwise the fewest tasks, largest first, with the last pick swapped for the smallest that still
    /// covers the overflow. If even every candidate is not enough, all of them. Empty when the day is not over.
    /// The result keeps the given order.
    static func overflowFix(_ tasks: [Record], ring: TodayRing, on day: Date, calendar: Calendar = .current) -> [Record] {
        let over = ring.overMinutes
        guard over > 0 else { return [] }
        let key = TaskPlanner.dayKey(day, calendar: calendar)
        let candidates = tasks.enumerated().filter { _, task in
            Planning.eligible(task) && TaskPlanner.plannedDay(task, calendar: calendar) == key && (task.durationMinutes ?? 0) > 0
                && !isTimed(task, calendar: calendar) && task.string("due_time").isEmpty
        }.map { (offset: $0.offset, task: $0.element, minutes: $0.element.durationMinutes ?? 0) }
        guard !candidates.isEmpty else { return [] }
        func ordered(_ picks: [(offset: Int, task: Record, minutes: Int)]) -> [Record] { picks.sorted { $0.offset < $1.offset }.map(\.task) }
        if let single = candidates.filter({ $0.minutes >= over }).min(by: { $0.minutes == $1.minutes ? $0.offset > $1.offset : $0.minutes < $1.minutes }) {
            return [single.task]
        }
        let largest = candidates.sorted { $0.minutes == $1.minutes ? $0.offset > $1.offset : $0.minutes > $1.minutes }
        var picks: [(offset: Int, task: Record, minutes: Int)] = []
        var total = 0
        for candidate in largest where total < over { picks.append(candidate); total += candidate.minutes }
        guard total >= over else { return ordered(picks) }
        // Same count, less moved: swap the last pick for the smallest unpicked task that still covers the overflow.
        let last = picks.removeLast(); total -= last.minutes
        let chosen = Set(picks.map(\.offset))
        let swap = candidates.filter { !chosen.contains($0.offset) && total + $0.minutes >= over }
            .min { $0.minutes == $1.minutes ? $0.offset > $1.offset : $0.minutes < $1.minutes } ?? last
        return ordered(picks + [swap])
    }

    /// Frame E's suggestion line: "Move “Rewrite the pitch deck” to tomorrow?", "Move “A” and “B” to tomorrow?", or
    /// "Move 3 tasks to tomorrow?". Nil when there is nothing to move.
    static func overflowSuggestion(_ tasks: [Record]) -> String? {
        func quoted(_ task: Record) -> String { "\u{201C}" + (task.title.isEmpty ? "Untitled task" : task.title) + "\u{201D}" }
        switch tasks.count {
        case 0: return nil
        case 1: return "Move \(quoted(tasks[0])) to tomorrow?"
        case 2: return "Move \(quoted(tasks[0])) and \(quoted(tasks[1])) to tomorrow?"
        default: return "Move \(tasks.count) tasks to tomorrow?"
        }
    }
    /// The toast after Fix it: "Moved “Rewrite the pitch deck” to tomorrow" or "Moved 2 tasks to tomorrow".
    static func overflowFixToast(_ tasks: [Record]) -> String {
        tasks.count == 1 ? "Moved \u{201C}\(tasks[0].title.isEmpty ? "Untitled task" : tasks[0].title)\u{201D} to tomorrow" : "Moved \(tasks.count) tasks to tomorrow"
    }
}
