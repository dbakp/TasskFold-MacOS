import Foundation
import AppKit

#if DEBUG
// DEBUG fixtures for the Agents tab, the connect sheet, the activity log and row attribution (Phase 11.7).
// Demo content only: fictional names, in memory, never written to the person's files or Keychain.

extension AgentRuntime {
    /// `--agents-fixture --agents-demo`: three connections and an activity log to look at and to test.
    func seedDemo(store: Store, workspace: Workspace) {
        let calendar = Calendar.current
        let current = now()
        // Today at 10:41, or yesterday's when the clock has not reached 10:44 yet, so every time stays in the past.
        var base = calendar.date(bySettingHour: 10, minute: 41, second: 0, of: current) ?? current
        if base > current.addingTimeInterval(-180) { base = calendar.date(byAdding: .day, value: -1, to: base) ?? base }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: current)).flatMap { calendar.date(bySettingHour: 17, minute: 2, second: 0, of: $0) } ?? current

        // Projects and tasks the log refers to.
        func project(_ id: String, _ name: String, _ color: String, _ order: Double) -> Record {
            Record(["id": .string(id), "name": .string(name), "user_id": .string("preview"), "color": .string(color), "order_index": .number(order)])
        }
        let work = project("demo-work", "Work", "#3b82f6", 10), writing = project("demo-writing", "Writing", "#8b5cf6", 11), health = project("demo-health", "Health", "#22c55e", 12)
        var projects = store.snapshot.tables["projects"] ?? []
        projects += [work, writing, health].filter { new in !projects.contains { $0.id == new.id } }
        store.snapshot.tables["projects"] = projects

        let friday = calendar.nextDate(after: current, matching: DateComponents(weekday: 6), matchingPolicy: .nextTime) ?? current
        let monday = calendar.nextDate(after: current, matching: DateComponents(weekday: 2), matchingPolicy: .nextTime) ?? current
        let thursday = calendar.date(byAdding: .day, value: -1, to: friday) ?? current
        func task(_ title: String, project: String, due: Date?, priority: Int = 4, done: Bool = false) -> Record {
            var value = Record.task(user: "preview", project: project, date: due)
            value["title"] = .string(title); value["priority"] = .number(Double(priority))
            if done { value["completed"] = .bool(true); value["completed_at"] = .string(Dates.timestamp()) }
            return value
        }
        let venue = task("Book the venue for the March offsite", project: work.id, due: friday, priority: 2)
        let agenda = task("Send the agenda to the team", project: work.id, due: friday)
        let numbers = task("Review the Q4 numbers", project: work.id, due: monday, priority: 2)
        let invoices = task("Send invoices", project: work.id, due: nil, done: true)
        let plan = task("Q1 plan, first draft", project: work.id, due: nil)
        let flaky = task("Fix the flaky export test", project: "", due: nil)
        store.snapshot.tables["tasks"] = (store.snapshot.tables["tasks"] ?? []) + [venue, agenda, numbers, invoices, plan, flaky]

        // Connections. Two are paired (they hold a secret), one has been paused for a month.
        var desktop = AgentConnection(id: "7Q4-K2M", displayName: "Claude Desktop", kind: .claudeDesktop, scopes: [.read, .create, .complete],
                                      projectLimit: .only([work.id, writing.id]), createdAt: current.addingTimeInterval(-9 * 86_400), lastUsedAt: base.addingTimeInterval(120))
        desktop.includeNotes = false
        let code = AgentConnection(id: "HJK-MNP", displayName: "Claude Code · laptop scripts", kind: .claudeCode, createdAt: current.addingTimeInterval(-20 * 86_400), lastUsedAt: yesterday)
        let research = AgentConnection(id: "R8K-2PD", displayName: "Research helper", kind: .other, createdAt: current.addingTimeInterval(-60 * 86_400),
                                       lastUsedAt: current.addingTimeInterval(-31 * 86_400), paused: true)
        let connections = [desktop, code, research]
        for connection in connections { secrets.set("demo-secret-" + connection.id, for: connection.secretReference) }

        // The log, as in the design: five changes and a read in one session, one change yesterday.
        func at(_ seconds: Double) -> Date { base.addingTimeInterval(seconds) }
        func view(_ record: Record) -> AgentTaskSnapshot { snapshot(record, store: store) }
        var thursdayView = view(numbers); thursdayView.due = thursday
        var fridayView = view(numbers); fridayView.due = friday
        var oldPlan = view(plan); oldPlan.title = "Q1 plan"
        var entries: [AgentActivityEntry] = [
            AgentActivityEntry(connectionID: desktop.id, connectionName: desktop.shortName, time: at(0), kind: .read, summary: AgentActivityLog.readSummary(count: 42, places: ["Today", "Work", "Writing"])),
            AgentActivityEntry.added(desktop, time: at(5), task: view(venue)),
            AgentActivityEntry.added(desktop, time: at(25), task: view(agenda)),
            AgentActivityEntry.changed(desktop, time: at(70), before: thursdayView, after: fridayView),
            AgentActivityEntry.completed(desktop, time: at(80), task: view(invoices)),
            AgentActivityEntry.changed(desktop, time: at(125), before: oldPlan, after: view(plan)),
            AgentActivityEntry.added(code, time: yesterday, task: view(flaky))
        ]
        // Keep the log in time order, as the real one is.
        entries.sort { $0.time < $1.time }
        load(AgentPersistedState(settings: AgentSettings(mainSwitch: true), connections: connections, log: AgentActivityLog(entries: entries)))
    }

    /// `--agents-open-log`, `--agents-show-prompt=pairing|bulk`: open the surfaces for a capture or a test.
    func openDebugSurfaces() async {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--agents-open-log") { try? await Task.sleep(for: .milliseconds(900)); AgentActivityWindow.show() }
        if let kind = arguments.first(where: { $0.hasPrefix("--agents-show-prompt=") }).map({ String($0.dropFirst("--agents-show-prompt=".count)) }) {
            try? await Task.sleep(for: .milliseconds(900))
            Task { @MainActor in
                if kind == "bulk" { _ = await PanelAgentPrompts().allowBulk(name: "Claude", summary: "complete 14 tasks", count: 14) }
                else { _ = await PanelAgentPrompts().allowPairing(client: "Claude Desktop", code: "7Q4-K2M", isRepair: false) }
            }
        }
    }
}
#endif
