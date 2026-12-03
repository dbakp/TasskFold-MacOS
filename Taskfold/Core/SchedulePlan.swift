import Foundation

/// "Schedule my day": a proposal for one day built from `DayPlan.fit`, held as plain values until the user applies it.
/// Nothing here touches the store or the calendar. This file is identical in the iOS and Mac repositories.
///
/// Rules:
/// - Blocks come from `DayPlan.fit`, so they sit inside working hours, on the five-minute grid, with at least
///   `DayPlan.buffer` minutes to every meeting and every task that already has a time.
/// - The user may move a block (snapped to five minutes, kept inside working hours) or remove it. Overlap with a
///   meeting or another block is allowed and only flagged.
/// - Re-fit keeps the blocks that start before a given time and places the rest again after that time.
/// - The caller removes Taskfold's own calendar blocks from `events` (`CalendarBlocks.withoutBlocks`); the planner
///   already knows those tasks.
struct SchedulePlan: Equatable, Sendable {
    struct Block: Equatable, Identifiable, Sendable {
        var taskID: String
        var start: Date
        var end: Date
        var id: String { taskID }
        var minutes: Int { max(0, Int((end.timeIntervalSince(start) / 60).rounded())) }
        var interval: DateInterval { DateInterval(start: start, end: max(start, end)) }
        init(taskID: String, start: Date, end: Date) { self.taskID = taskID; self.start = start; self.end = end }
        init(_ block: CalendarBlocks.Block) { self.init(taskID: block.taskID, start: block.start, end: block.end) }
    }

    /// A block that runs into a meeting or into another block. Flagged, never blocked.
    struct Overlap: Equatable, Sendable {
        enum Other: Equatable, Sendable { case event(id: String, title: String), block(taskID: String) }
        var taskID: String
        var with: Other
    }

    enum State: Equatable, Sendable {
        /// At least one block.
        case proposal
        /// Estimated work exists but nothing fits: "No free time left today".
        case nothingFits
        /// Every task lacks an estimate: "Add estimates to N tasks first".
        case needsEstimates(count: Int)
        /// Nothing planned for the day.
        case nothingToPlan
    }

    struct Summary: Equatable, Sendable {
        var blockCount: Int
        var totalMinutes: Int
        /// End of the last block.
        var finish: Date?
        /// Working time left after meetings, timed tasks and the proposal, from the earliest allowed start.
        var freeMinutes: Int
    }

    /// What the proposal was built against, kept so moves and Re-fit need no extra input.
    struct Context: Equatable, Sendable {
        var day: Date
        var hours: WorkingHours?
        var events: [PlannerEvent]
        /// Not before this time (usually now), or nil for the whole day.
        var earliest: Date?
        var calendar: Calendar
    }

    var blocks: [Block]
    /// Reasons come from `DayPlan.fit`, input order.
    var didntFit: [DayPlanFit.Unplaced]
    /// Tasks the user took out of the proposal. Re-fit keeps them out.
    var removed: [String]
    var context: Context

    // MARK: Build

    static func make(tasks: [Record], events: [PlannerEvent], on day: Date, hours: WorkingHours?, eveningIDs: Set<String> = [],
                     placeEvening: Bool = false, notBefore: Date? = nil, calendar: Calendar = .current) -> SchedulePlan {
        let todays = DayPlan.todayTasks(tasks, day: TaskPlanner.dayKey(day, calendar: calendar), calendar: calendar)
        let fit = DayPlan.fit(tasks: todays, events: events, on: day, hours: hours, eveningIDs: eveningIDs, placeEvening: placeEvening, notBefore: notBefore, calendar: calendar)
        return SchedulePlan(blocks: fit.placements.map { Block(taskID: $0.taskID, start: $0.start, end: $0.end) }, didntFit: fit.didntFit, removed: [],
                            context: Context(day: day, hours: hours, events: events, earliest: notBefore, calendar: calendar))
    }

    // MARK: Editing the proposal

    /// The block's start snapped to the five-minute grid and kept inside working hours (or the day when there are none).
    /// A block longer than the window sits at its start.
    func clampedStart(of taskID: String, proposed: Date) -> Date? {
        guard let block = blocks.first(where: { $0.taskID == taskID }) else { return nil }
        let calendar = context.calendar
        let bounds = calendar.dateInterval(of: .day, for: context.day) ?? DateInterval(start: calendar.startOfDay(for: context.day), duration: 86400)
        let window = context.hours?.interval(on: context.day, calendar: calendar) ?? bounds
        let step = Double(DayPlan.grid) * 60
        let length = block.end.timeIntervalSince(block.start)
        let origin = bounds.start
        let snapped = origin.addingTimeInterval(((proposed.timeIntervalSince(origin)) / step).rounded() * step)
        let lowest = DayPlan.roundedUp(window.start, from: origin)
        let highest = origin.addingTimeInterval((window.end.addingTimeInterval(-length).timeIntervalSince(origin) / step).rounded(.down) * step)
        if highest < lowest { return lowest }
        return min(max(snapped, lowest), highest)
    }

    func moving(_ taskID: String, to start: Date) -> SchedulePlan {
        guard let index = blocks.firstIndex(where: { $0.taskID == taskID }), let target = clampedStart(of: taskID, proposed: start) else { return self }
        var copy = self
        let length = blocks[index].end.timeIntervalSince(blocks[index].start)
        copy.blocks[index].start = target
        copy.blocks[index].end = target.addingTimeInterval(length)
        copy.blocks.sort(by: Self.chronological)
        return copy
    }

    /// Arrow-key nudges: 15 minutes by default.
    func moving(_ taskID: String, byMinutes minutes: Int) -> SchedulePlan {
        guard let block = blocks.first(where: { $0.taskID == taskID }) else { return self }
        return moving(taskID, to: block.start.addingTimeInterval(Double(minutes) * 60))
    }

    func removing(_ taskID: String) -> SchedulePlan {
        guard blocks.contains(where: { $0.taskID == taskID }) else { return self }
        var copy = self
        copy.blocks.removeAll { $0.taskID == taskID }
        if !copy.removed.contains(taskID) { copy.removed.append(taskID) }
        return copy
    }

    /// The same proposal against a different list of meetings, for a meeting that appeared or moved. Blocks stay.
    func withEvents(_ events: [PlannerEvent]) -> SchedulePlan {
        var copy = self
        copy.context.events = events
        return copy
    }

    /// Re-run the proposal for the rest of the day. Blocks that start before `time` stay; everything else is placed
    /// again at or after `time` around `events` (the stored meetings when nil). Removed tasks stay out.
    func refitted(from time: Date, tasks: [Record], events: [PlannerEvent]? = nil, eveningIDs: Set<String> = [], placeEvening: Bool = false) -> SchedulePlan {
        let calendar = context.calendar
        let meetings = events ?? context.events
        let kept = blocks.filter { $0.start < time }
        let skip = Set(kept.map(\.taskID)).union(removed)
        let todays = DayPlan.todayTasks(tasks, day: TaskPlanner.dayKey(context.day, calendar: calendar), calendar: calendar).filter { !skip.contains($0.id) }
        let titles = Dictionary(tasks.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        let held = kept.map { PlannerEvent(id: "block:" + $0.taskID, calendarID: "taskfold", title: titles[$0.taskID] ?? "Block", start: $0.start, end: $0.end) }
        let earliest = max(time, context.earliest ?? time)
        let fit = DayPlan.fit(tasks: todays, events: meetings + held, on: context.day, hours: context.hours, eveningIDs: eveningIDs, placeEvening: placeEvening, notBefore: earliest, calendar: calendar)
        var copy = self
        copy.blocks = (kept + fit.placements.map { Block(taskID: $0.taskID, start: $0.start, end: $0.end) }).sorted(by: Self.chronological)
        copy.didntFit = fit.didntFit
        copy.context.events = meetings
        copy.context.earliest = earliest
        return copy
    }

    private static func chronological(_ a: Block, _ b: Block) -> Bool { a.start == b.start ? a.taskID < b.taskID : a.start < b.start }

    // MARK: Overlaps

    /// Every block that runs into a timed meeting or into another block. All-day events never count.
    static func overlaps(of blocks: [Block], events: [PlannerEvent]) -> [Overlap] {
        let timed = events.filter { !$0.allDay && $0.end > $0.start }
        var result: [Overlap] = []
        for block in blocks.sorted(by: chronological) where block.end > block.start {
            for event in timed where block.start < event.end && block.end > event.start {
                result.append(Overlap(taskID: block.taskID, with: .event(id: event.id, title: event.title)))
            }
            for other in blocks.sorted(by: chronological) where other.taskID != block.taskID && other.end > other.start && block.start < other.end && block.end > other.start {
                result.append(Overlap(taskID: block.taskID, with: .block(taskID: other.taskID)))
            }
        }
        return result
    }

    var overlaps: [Overlap] { Self.overlaps(of: blocks, events: context.events) }
    func isFlagged(_ taskID: String) -> Bool { overlaps.contains { $0.taskID == taskID } }

    /// "Overlaps Vendor call · Re-fit". Nil when nothing overlaps. Works for applied blocks too.
    static func notice(for overlaps: [Overlap]) -> String? {
        var titles: [String] = []
        for case .event(_, let title) in overlaps.map(\.with) where !titles.contains(title) { titles.append(title) }
        switch titles.count {
        case 0: return overlaps.isEmpty ? nil : "Blocks overlap · Re-fit"
        case 1: return "Overlaps \(titles[0]) · Re-fit"
        case 2: return "Overlaps \(titles[0]) and \(titles[1]) · Re-fit"
        default: return "Overlaps \(titles[0]) and \(titles.count - 1) more · Re-fit"
        }
    }
    var overlapNotice: String? { Self.notice(for: overlaps) }

    // MARK: Summary and state

    var summary: Summary {
        let calendar = context.calendar
        let total = blocks.reduce(0) { $0 + $1.minutes }
        var free = 0
        if var window = context.hours?.interval(on: context.day, calendar: calendar) {
            if let earliest = context.earliest, earliest > window.start { window = DateInterval(start: min(earliest, window.end), end: window.end) }
            let busy = context.events.filter { !$0.allDay && $0.end > $0.start }.map(\.interval) + blocks.map(\.interval)
            free = max(0, Int((window.duration / 60).rounded()) - TaskPlanner.unionMinutes(busy, clippedTo: window))
        }
        return Summary(blockCount: blocks.count, totalMinutes: total, finish: blocks.map(\.end).max(), freeMinutes: free)
    }

    var state: State {
        if !blocks.isEmpty { return .proposal }
        if didntFit.isEmpty { return .nothingToPlan }
        if didntFit.allSatisfy({ $0.reason == .noEstimate }) { return .needsEstimates(count: didntFit.count) }
        return .nothingFits
    }

    /// "HH:mm" in the plan's calendar.
    func clock(_ date: Date) -> String {
        let parts = context.calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// "Proposed: 5 blocks · 3h 45m · done by 16:45 · 45m free left", or the empty-state line.
    var headline: String {
        switch state {
        case .proposal:
            let s = summary
            var parts = [s.blockCount == 1 ? "1 block" : "\(s.blockCount) blocks", DayPlan.duration(s.totalMinutes)]
            if let finish = s.finish { parts.append("done by \(clock(finish))") }
            parts.append("\(DayPlan.duration(s.freeMinutes)) free left")
            return "Proposed: " + parts.joined(separator: " · ")
        case .nothingFits: return "No free time left today"
        case .needsEstimates(let count): return count == 1 ? "Add an estimate to 1 task first" : "Add estimates to \(count) tasks first"
        case .nothingToPlan: return "Nothing to schedule today"
        }
    }

    // MARK: Apply

    /// The proposal as a `DayPlanFit`, for `DayPlan.fieldChanges` and `DayPlan.applying`.
    var fit: DayPlanFit {
        DayPlanFit(placements: blocks.map { DayPlanPlacement(taskID: $0.taskID, start: $0.start, minutes: $0.minutes) }, didntFit: didntFit)
    }
    /// The task fields Apply writes, one entry per block. Skips a start that cannot be stored (an ambiguous clock time).
    func changes(tasks: [Record]) -> [(task: Record, fields: [String: JSON])] {
        DayPlan.fieldChanges(fit, tasks: tasks, calendar: context.calendar)
    }
}
