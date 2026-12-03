import SwiftUI

// The Mac side of the two-way Calendar link (Phase 11.3). The logic is Core (`CalendarLink`, `CalendarBlocksController`); this file
// is the glue that needs the Store and the Workspace: it tells the controller how to read the tasks and how to apply what
// changed in Calendar, through the normal Store path as one undo group, with the toast.

struct CalendarLinkBridge: ViewModifier {
    @Environment(Store.self) private var store
    @Environment(Workspace.self) private var workspace
    @State private var controller = CalendarBlocksController.shared

    func body(content: Content) -> some View {
        content
            .task { controller.configureLink(tasks: { store.tasks }, apply: { actions in apply(actions) }) }
            .onChange(of: controller.fallbackNotice) { _, notice in
                guard let notice else { return }
                workspace.confirm(notice, undoable: false)
                controller.clearFallbackNotice()
            }
            #if DEBUG
            .task { await CalendarLinkFixture.start(controller: controller) }
            #endif
    }

    /// One undo group for the whole batch ("Moved to 14:00 from Calendar · Undo"). Tasks are never deleted; an unscheduled task keeps its date.
    @MainActor private func apply(_ actions: [CalendarLink.Action]) -> Bool {
        let changes = actions.map { Mutation(table: "tasks", recordID: $0.taskID, method: "PATCH", fields: $0.fields, baseline: $0.previous) }
        var saved = false
        workspace.run("Update from Calendar") { saved = store.commit(changes) }
        guard saved, let message = CalendarLink.Reconciliation(actions: actions, ledger: CalendarLink.Ledger()).message else { return saved }
        workspace.confirm(message)
        return saved
    }
}

#if DEBUG
/// `--calendar-link-fixture` (with `--uitesting` and `--schedule-fixture`) swaps EventKit for the in-memory `CalendarFixtureStore`,
/// switches "Time blocks in Calendar" on, and shows what the fake calendar holds in one accessibility element. A "Calendar Fixture"
/// menu in the probe app moves or deletes the earliest event and adds a meeting, as another calendar app would.
enum CalendarLinkFixture {
    static var enabled: Bool { ProcessInfo.processInfo.arguments.contains("--calendar-link-fixture") }

    /// Called from the app's init, before anything reads `CalendarBlocksController.shared`.
    @MainActor static func install() {
        guard enabled, let defaults = UserDefaults(suiteName: "calendar-link-fixture-" + UUID().uuidString) else { return }
        CalendarBlocksController.debugFixture = (CalendarFixtureStore.shared, defaults, .milliseconds(400))
    }

    @MainActor static func start(controller: CalendarBlocksController) async {
        guard enabled else { return }
        for _ in 0..<50 where controller.account.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        guard !controller.active else { return }
        await controller.enable()
    }
    /// `--calendar-link-state=applied|completed|moved|overlap` for captures: applies the proposal, waits for the events, then does the
    /// one thing named (completes the first task, moves its event from "another app", or adds a meeting over it) and pins the toast.
    @MainActor static func drive(store: Store, workspace: Workspace, proposal: ScheduleProposal) async {
        guard enabled, let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--calendar-link-state=") }) else { return }
        let state = String(arg.dropFirst("--calendar-link-state=".count))
        guard let plan = proposal.plan else { return }
        workspace.run("Schedule My Day") { _ = store.applyDayFit(plan.fit, tasks: store.tasks) }
        proposal.discard()
        for _ in 0..<150 where CalendarFixtureMirror.shared.lines.count < plan.blocks.count { try? await Task.sleep(for: .milliseconds(100)) }
        try? await Task.sleep(for: .milliseconds(600))
        switch state {
        case "completed":
            if let first = plan.blocks.first, let task = store.record("tasks", id: first.taskID) { workspace.run("Complete Task") { store.toggle(task) } }
        case "moved": move(minutes: 15)
        case "overlap": addMeeting(tasks: store.tasks)
        default: break
        }
        if state == "moved" {
            for _ in 0..<100 where workspace.confirmation == nil { try? await Task.sleep(for: .milliseconds(100)) }
            workspace.confirmationHovering = true   // keep the toast up for the capture
        }
    }
    static func move(minutes: Int) { Task { await CalendarFixtureStore.shared.simulateMove(minutes: minutes) } }
    static func deleteEvent() { Task { await CalendarFixtureStore.shared.simulateDelete() } }
    /// A 30 minute "Vendor call" starting 5 minutes into the earliest open task that has a time today.
    @MainActor static func addMeeting(tasks: [Record]) {
        guard let start = tasks.filter({ !$0.completed && $0.durationMinutes != nil }).compactMap({ TaskPlanning.start($0) }).min() else { return }
        let begin = start.addingTimeInterval(5 * 60)
        CalendarFixtureMirror.shared.meetings.append(PlannerEvent(id: "fx-vendor", calendarID: "work", title: "Vendor call", source: "Work", start: begin, end: begin.addingTimeInterval(30 * 60), color: "#1BADF8"))
    }
}

/// The fake calendar's events as one accessibility element (label: lines of "Title|HH:mm|HH:mm|taskID"). One point, nearly transparent.
struct CalendarFixtureProbe: View {
    private var mirror: CalendarFixtureMirror { CalendarFixtureMirror.shared }
    var body: some View {
        Text(mirror.lines.joined(separator: "\n")).font(.system(size: 1)).foregroundStyle(.clear).frame(width: 1, height: 1)
            .accessibilityElement().accessibilityLabel(mirror.lines.joined(separator: "\n")).accessibilityIdentifier("calendarFixtureEvents")
    }
}
#endif
