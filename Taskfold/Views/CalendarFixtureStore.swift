#if DEBUG
import Foundation
import EventKit

/// DEBUG-only in-memory calendar for tests and captures of the two-way link (`--calendar-link-fixture`). It stands in for EventKit
/// behind `CalendarBlockStoring`, so no test ever asks for calendar access or touches a real calendar. Like the real store it posts
/// `EKEventStoreChanged` after every write, its own included, so echo handling is exercised too. Release builds do not contain it.
actor CalendarFixtureStore: CalendarBlockStoring {
    static let shared = CalendarFixtureStore()
    static let calendar = PlannerCalendar(id: "fx-taskfold", title: "Taskfold", source: "Fixture")
    private var events: [CalendarBlocks.Event] = []
    private var counter = 0

    func access() -> CalendarBlockAccess { .full }
    func requestFullAccess() async throws -> Bool { true }
    func writableCalendars() -> [PlannerCalendar] { [Self.calendar] }
    func resolveCalendar(preferredID: String?) throws -> PlannerCalendar { Self.calendar }
    func markedEvents(calendarID: String, window: DateInterval) throws -> [CalendarBlocks.Event] {
        events.filter { $0.start < window.end && $0.end > window.start }
    }
    func apply(_ plan: CalendarBlocks.Plan, calendarID: String) async throws -> [String: String] {
        var created: [String: String] = [:]
        for block in plan.creates {
            counter += 1
            let identifier = "fx-event-\(counter)"
            events.append(CalendarBlocks.Event(identifier: identifier, taskID: block.taskID, title: block.title, start: block.start, end: block.end, created: Date()))
            created[block.taskID] = identifier
        }
        for update in plan.updates {
            guard let index = events.firstIndex(where: { $0.identifier == update.identifier }) else { continue }
            events[index].title = update.block.title; events[index].start = update.block.start; events[index].end = update.block.end
        }
        for identifier in plan.deletes { events.removeAll { $0.identifier == identifier } }
        await publish(changed: !plan.isEmpty)
        return created
    }
    func removeAll(calendarID: String) async throws -> Int {
        let count = events.count
        events.removeAll()
        await publish(changed: count > 0)
        return count
    }

    // MARK: Changes made "elsewhere" (the menu in the probe app)

    /// The earliest event moves by `minutes`, as if dragged in Apple Calendar.
    func simulateMove(minutes: Int) async {
        guard let index = events.indices.min(by: { events[$0].start < events[$1].start }) else { return }
        events[index].start = events[index].start.addingTimeInterval(Double(minutes) * 60)
        events[index].end = events[index].end.addingTimeInterval(Double(minutes) * 60)
        await publish(changed: true)
    }
    /// The earliest event is deleted in the other app.
    func simulateDelete() async {
        guard let index = events.indices.min(by: { events[$0].start < events[$1].start }) else { return }
        events.remove(at: index)
        await publish(changed: true)
    }

    /// "Title|HH:mm|HH:mm|taskID" per event, in time order. The probe's accessibility element shows these lines.
    func lines() -> [String] {
        let calendar = Calendar.current
        func clock(_ date: Date) -> String { let p = calendar.dateComponents([.hour, .minute], from: date); return String(format: "%02d:%02d", p.hour ?? 0, p.minute ?? 0) }
        return events.sorted { $0.start < $1.start }.map { "\($0.title)|\(clock($0.start))|\(clock($0.end))|\($0.taskID)" }
    }

    private func publish(changed: Bool) async {
        let snapshot = lines()
        await MainActor.run {
            CalendarFixtureMirror.shared.lines = snapshot
            if changed { NotificationCenter.default.post(name: .EKEventStoreChanged, object: nil) }
        }
    }
}

/// What the fixture calendar holds, for the UI tests (they cannot read memory) and for captures.
@MainActor @Observable final class CalendarFixtureMirror {
    static let shared = CalendarFixtureMirror()
    var lines: [String] = []
    /// Meetings added from the probe menu; the planner reads them with the fixture's own meetings.
    var meetings: [PlannerEvent] = []
}
#endif
