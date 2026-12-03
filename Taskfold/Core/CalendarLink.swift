import Foundation

/// The two-way half of "Time blocks in Calendar": reading changes made to Taskfold's marked events back into tasks.
/// Everything here is pure. The platform layer reads the marked events (`CalendarBlockStoring.markedEvents`), calls
/// `reconcile`, executes the returned plain-value `Action`s as one undo group, and then runs the existing
/// task-to-event sync (`CalendarBlockSync`), which finds nothing left to write. This file is identical in the iOS
/// and Mac repositories.
///
/// Rules:
/// - Echo loops: `Ledger` remembers, per event identifier, what Taskfold last wrote. An event that still matches the
///   ledger produces no task change, so Taskfold's own write coming back as a store-changed notification is silent.
/// - An event moved or resized elsewhere updates the task's start and duration (never its title or notes).
/// - An event deleted elsewhere unschedules the task: it keeps its date and estimate, loses its time, and is never
///   deleted. Completed tasks are left alone.
/// - If the task changed in Taskfold after the last write, the task wins and the next sync rewrites the event.
/// - Idempotent: a change already present on the task yields no action, so two devices that see the same event
///   change both converge, and applying the same actions twice changes nothing.
/// - A completed task keeps its event with "✓ " in front of the title; reopening removes it. That is a task-to-event
///   rule and lives in `CalendarBlocks.blocks(includeCompleted:)`; `eventTitle(for:)` is the same rule for one task.
/// - The caller must only call `reconcile` after a successful read of the calendar, and persist the returned ledger
///   only after the actions were applied. Events outside `window` are never treated as deleted.
enum CalendarLink {
    static let donePrefix = CalendarBlocks.donePrefix

    /// What the calendar event for `task` should be called: its title, with "✓ " when the task is done.
    static func eventTitle(for task: Record) -> String {
        let title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return (task.completed ? donePrefix : "") + (title.isEmpty ? CalendarBlocks.untitled : title)
    }
    static func hasDonePrefix(_ title: String) -> Bool { title.hasPrefix(donePrefix) }
    static func removingDonePrefix(_ title: String) -> String { hasDonePrefix(title) ? String(title.dropFirst(donePrefix.count)) : title }

    // MARK: Slots

    /// A start (to the minute) and a length in minutes: the part of an event or a task that the link keeps in step.
    struct Slot: Equatable, Sendable {
        var start: Date
        var minutes: Int
        var end: Date { start.addingTimeInterval(Double(minutes) * 60) }
        init(start: Date, minutes: Int) { self.start = Self.minute(start); self.minutes = min(10080, max(1, minutes)) }
        init(start: Date, end: Date) { self.init(start: start, minutes: Int((end.timeIntervalSince(start) / 60).rounded())) }
        private static func minute(_ date: Date) -> Date { Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded() * 60) }
    }

    /// The task's start and estimate, or nil when either is missing.
    static func slot(of task: Record, calendar: Calendar = .current) -> Slot? {
        guard let start = TaskPlanning.start(task, calendar: calendar), let minutes = task.durationMinutes else { return nil }
        return Slot(start: start, minutes: minutes)
    }

    // MARK: Last-written ledger

    struct Written: Equatable, Codable, Sendable {
        var taskID: String
        var title: String
        var start: Date
        var end: Date
        var slot: Slot { Slot(start: start, end: end) }
        init(taskID: String, title: String, start: Date, end: Date) { self.taskID = taskID; self.title = title; self.start = start; self.end = end }
        init(_ block: CalendarBlocks.Block) { self.init(taskID: block.taskID, title: block.title, start: block.start, end: block.end) }
        init(_ event: CalendarBlocks.Event) { self.init(taskID: event.taskID, title: event.title, start: event.start, end: event.end) }
    }

    /// Event identifier to what Taskfold last wrote there. One per device; it is never synced.
    struct Ledger: Equatable, Codable, Sendable {
        var entries: [String: Written] = [:]
        init(entries: [String: Written] = [:]) { self.entries = entries }

        /// The ledger after the platform applied `plan`: creates and updates record what was written, deletes forget,
        /// and an unchanged event with no entry yet is recorded as the baseline.
        func recording(plan: CalendarBlocks.Plan, desired: [CalendarBlocks.Block], created: [String: String]) -> Ledger {
            var next = self
            let wanted = Dictionary(desired.map { ($0.taskID, $0) }, uniquingKeysWith: { first, _ in first })
            for identifier in plan.deletes { next.entries[identifier] = nil }
            for update in plan.updates { next.entries[update.identifier] = Written(update.block) }
            for (taskID, identifier) in created { if let block = wanted[taskID] { next.entries[identifier] = Written(block) } }
            for (taskID, identifier) in plan.keep where next.entries[identifier] == nil {
                if let block = wanted[taskID] { next.entries[identifier] = Written(block) }
            }
            return next
        }
    }

    // MARK: Actions

    /// A change to one task, as plain values. `fields` are the task columns to write; `previous` holds their values
    /// before, so one undo group can put them back.
    struct Action: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case moved, resized, unscheduled }
        var kind: Kind
        var taskID: String
        var title: String
        var eventIdentifier: String
        var fields: [String: JSON]
        var previous: [String: JSON]
        /// The toast text, without "Undo": "Moved to 14:00 from Calendar".
        var message: String
    }

    struct Reconciliation: Equatable, Sendable {
        var actions: [Action] = []
        /// The ledger to store once the actions are applied.
        var ledger: Ledger
        var isEmpty: Bool { actions.isEmpty }
        /// One toast for the whole group: the single action's message, or a count.
        var message: String? {
            switch actions.count {
            case 0: return nil
            case 1: return actions[0].message
            default: return "Updated \(actions.count) tasks from Calendar"
            }
        }
    }

    static let unscheduleFields: [String: JSON] = ["due_time": .null, "time_zone": .null, "scheduled_at": .null]

    // MARK: Reconcile

    /// Compare the marked events with the tasks and the ledger.
    /// - Parameters:
    ///   - events: marked events read from the chosen calendar over `window`.
    ///   - window: the span that was read (`CalendarBlocks.window`). A missing event is only a deletion inside it.
    static func reconcile(tasks: [Record], events: [CalendarBlocks.Event], ledger: Ledger, window: DateInterval, calendar: Calendar = .current) -> Reconciliation {
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var next = ledger
        var actions: [Action] = []
        let grouped = Dictionary(grouping: events, by: \.taskID)
        let present = Set(events.map(\.identifier))

        // Moved or resized.
        for taskID in grouped.keys.sorted() {
            guard let task = byID[taskID], TaskKind.mayComplete(task), let event = grouped[taskID]?.sorted(by: CalendarBlocks.survivesFirst).first else { continue }
            let seen = Slot(start: event.start, end: event.end)
            let current = slot(of: task, calendar: calendar)
            guard let written = ledger.entries[event.identifier] else {
                // No baseline on this device: record it when the task agrees, otherwise the task is the truth.
                if current == seen { next.entries[event.identifier] = Written(event) }
                continue
            }
            if written.slot == seen { continue }                      // Our own write, or an edit that left time alone.
            if current == seen { next.entries[event.identifier] = Written(event); continue } // Another device got there first.
            guard let current, current == written.slot else { continue } // The task changed here since: the task wins.
            guard let action = moved(task, event: event, from: current, to: seen, calendar: calendar) else { continue }
            actions.append(action)
            next.entries[event.identifier] = Written(event)
        }

        // Deleted elsewhere.
        for identifier in ledger.entries.keys.sorted() where !present.contains(identifier) {
            guard let written = ledger.entries[identifier] else { continue }
            let inWindow = written.start < window.end && written.end > window.start
            guard inWindow else { continue }                           // Fell out of the read; say nothing.
            next.entries[identifier] = nil
            guard grouped[written.taskID] == nil, let task = byID[written.taskID], TaskKind.mayComplete(task), !task.completed,
                  let current = slot(of: task, calendar: calendar), current == written.slot else { continue }
            let fields = unscheduleFields.filter { task[$0.key] != $0.value }
            guard !fields.isEmpty else { continue }
            let title = CalendarLink.plainTitle(task)
            actions.append(Action(kind: .unscheduled, taskID: task.id, title: title, eventIdentifier: identifier, fields: fields,
                                  previous: Dictionary(uniqueKeysWithValues: fields.keys.map { ($0, task[$0]) }),
                                  message: "Unscheduled \u{2018}\(title)\u{2019} (event removed)"))
        }
        return Reconciliation(actions: actions, ledger: next)
    }

    private static func plainTitle(_ task: Record) -> String {
        let title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? CalendarBlocks.untitled : title
    }

    private static func moved(_ task: Record, event: CalendarBlocks.Event, from old: Slot, to new: Slot, calendar: Calendar) -> Action? {
        let startMoved = old.start != new.start
        // An ambiguous clock time (a repeated hour) cannot be stored for a floating task; leave the task alone.
        guard let all = try? TaskPlanner.fields(task: task, start: new.start, minutes: new.minutes, calendar: calendar) else { return nil }
        let fields = all.filter { task[$0.key] != $0.value }
        guard !fields.isEmpty else { return nil }
        let parts = calendar.dateComponents([.hour, .minute], from: new.start)
        let clock = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
        return Action(kind: startMoved ? .moved : .resized, taskID: task.id, title: plainTitle(task), eventIdentifier: event.identifier, fields: fields,
                      previous: Dictionary(uniqueKeysWithValues: fields.keys.map { ($0, task[$0]) }),
                      message: startMoved ? "Moved to \(clock) from Calendar" : "Resized to \(DayPlan.duration(new.minutes)) from Calendar")
    }

    // MARK: Applying

    /// The tasks after the actions, for tests and for the platform's optimistic update.
    static func applying(_ actions: [Action], to tasks: [Record]) -> [Record] {
        let changes = Dictionary(actions.map { ($0.taskID, $0.fields) }, uniquingKeysWith: { first, second in first.merging(second) { _, new in new } })
        return tasks.map { task in
            guard let fields = changes[task.id] else { return task }
            var copy = task; for (key, value) in fields { copy[key] = value }
            return copy
        }
    }
    /// The inverse of one reconciliation, for its single undo entry.
    static func undoing(_ actions: [Action], on tasks: [Record]) -> [Record] {
        let changes = Dictionary(actions.map { ($0.taskID, $0.previous) }, uniquingKeysWith: { first, _ in first })
        return tasks.map { task in
            guard let fields = changes[task.id] else { return task }
            var copy = task; for (key, value) in fields { copy[key] = value }
            return copy
        }
    }
}
