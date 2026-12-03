import Foundation

// The tools an AI agent can call: list_tasks, get_task, list_projects, add_tasks, get_day, propose_schedule (Phase 11.6),
// update_task, complete_task and reopen_task (Phase 11.7).
//
// Every call goes through the same steps: `AgentAccess.check` (switch, pause, scope, project limit), redaction of what comes
// back, the rate limiter and the bulk gate for writes, then the normal `Workspace` mutation path so undo, sync and
// reminders behave as they do for a user edit. Each call leaves an `AgentActivityLog` entry.

enum AgentToolOutcome: Equatable {
    case success(String)
    case refused(reason: String, message: String)
}

@MainActor struct AgentToolRunner {
    let runtime: AgentRuntime
    let connection: AgentConnection

    private var calendar: Calendar { .current }

    func run(_ tool: AgentTool, arguments: MCPObject) async -> AgentToolOutcome {
        guard let store = runtime.store, let workspace = runtime.workspace else { return fail(AgentWire.Reason.failed, "Taskfold isn’t ready yet. Try again in a moment.") }
        switch tool {
        case .listTasks: return listTasks(arguments, store: store)
        case .getTask: return getTask(arguments, store: store)
        case .listProjects: return listProjects(store: store)
        case .addTasks: return await addTasks(arguments, store: store, workspace: workspace)
        case .getDay: return getDay(arguments, store: store)
        case .proposeSchedule: return proposeSchedule(store: store)
        case .updateTask: return await updateTask(arguments, store: store, workspace: workspace)
        case .completeTask: return await setCompletion(arguments, complete: true, store: store, workspace: workspace)
        case .reopenTask: return await setCompletion(arguments, complete: false, store: store, workspace: workspace)
        }
    }

    // MARK: Outcomes

    private func fail(_ reason: String, _ message: String) -> AgentToolOutcome { .refused(reason: reason, message: message) }
    private func invalid(_ message: String) -> AgentToolOutcome { fail(AgentWire.Reason.invalid, message) }
    private func ok(_ object: MCPObject) -> AgentToolOutcome { .success(MCPJSON.line(object)) }

    private func denied(_ denial: AgentDenial) -> AgentToolOutcome {
        switch denial {
        case .mainSwitchOff: return fail(AgentWire.Reason.switchOff, denial.message)
        case .paused: return fail(AgentWire.Reason.paused, denial.message)
        default: return fail(AgentWire.Reason.denied, denial.message)
        }
    }

    // MARK: Reading the store as an agent may

    private func isShared(_ projectID: String?, store: Store) -> Bool { runtime.isShared(projectID, store: store) }

    private func projectName(_ id: String?, store: Store) -> String { runtime.projectName(id, store: store) }

    /// "Inbox", a project id, or a project name (exactly one, ignoring case). `found == false` when nothing matches.
    private func resolveProject(_ text: String, store: Store) -> (id: String?, found: Bool) {
        let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if wanted.isEmpty || wanted.lowercased() == "inbox" || wanted.lowercased() == AgentProjectLimit.inboxID { return (nil, true) }
        if let byID = store.projects.first(where: { $0.id == wanted }) { return (byID.id, true) }
        let named = store.projects.filter { $0.name.compare(wanted, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        if named.count == 1 { return (named[0].id, true) }
        return (nil, false)
    }

    private func snapshot(_ task: Record, store: Store) -> AgentTaskSnapshot { runtime.snapshot(task, store: store) }

    /// Open tasks (not headings) the connection may see, with notes removed unless allowed.
    private func visible(_ records: [Record], store: Store) -> [(record: Record, view: AgentTaskSnapshot)] {
        records.filter(TaskKind.mayComplete).compactMap { record in
            AgentAccess.redact(snapshot(record, store: store), for: connection).map { (record, $0) }
        }
    }

    private static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private func taskJSON(_ record: Record, view: AgentTaskSnapshot, store: Store) -> MCPObject {
        var value: MCPObject = ["id": record.id, "title": view.title, "project": projectName(view.projectID, store: store),
                                "priority": record.priority, "completed": record.completed]
        if let projectID = view.projectID { value["project_id"] = projectID }
        let due = record.string("due_date")
        if !due.isEmpty { value["due_date"] = due }
        if let start = TaskPlanning.start(record, calendar: calendar) { value["start"] = Self.iso(start) }
        if let minutes = record.durationMinutes { value["estimate_minutes"] = minutes }
        let labels = record["labels"].list.map(\.text).filter { !$0.isEmpty }
        if !labels.isEmpty { value["labels"] = labels }
        if let notes = view.notes, !notes.isEmpty { value["notes"] = notes }
        return value
    }

    private func logRead(count: Int, places: [String]) {
        runtime.append(AgentActivityEntry.read(connection, time: runtime.now(), taskCount: count, places: places))
    }

    // MARK: list_tasks

    private func listTasks(_ arguments: MCPObject, store: Store) -> AgentToolOutcome {
        let view = (arguments["view"] as? String)?.lowercased()
        let projectArgument = arguments["project"] as? String
        let query = (arguments["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let includeCompleted = (arguments["include_completed"] as? Bool) ?? false
        let limit = min(max((arguments["limit"] as? Int) ?? 50, 1), 200)

        var scope: TaskScope = .today
        var target: AgentTarget?
        var place = "Today"
        if let projectArgument {
            let resolved = resolveProject(projectArgument, store: store)
            guard resolved.found else { return invalid("No project matches “\(projectArgument.prefix(60))”. Use list_projects.") }
            scope = resolved.id.map { .project($0) } ?? .inbox
            target = AgentTarget(projectID: resolved.id, isShared: isShared(resolved.id, store: store))
            place = projectName(resolved.id, store: store)
        } else {
            switch view ?? "today" {
            case "today": scope = .today; place = "Today"
            case "inbox": scope = .inbox; place = "Inbox"; target = AgentTarget(projectID: nil)
            case "upcoming": scope = .upcoming; place = "Upcoming"
            case "all": scope = .all; place = "All tasks"
            case "completed": scope = .completed; place = "Completed"
            default: return invalid("view must be one of today, inbox, upcoming, all, completed.")
            }
        }
        if case .denied(let denial) = AgentAccess.check(connection, tool: .listTasks, targets: target.map { [$0] } ?? [], settings: runtime.settings) { return denied(denial) }

        let records = store.matching(TaskQuery(scope: scope, includeCompleted: includeCompleted || scope == .completed))
        var seen = visible(records, store: store)
        if !query.isEmpty {
            seen = seen.filter { $0.view.title.localizedCaseInsensitiveContains(query) || ($0.view.notes?.localizedCaseInsensitiveContains(query) ?? false) }
        }
        let shown = Array(seen.prefix(limit))
        logRead(count: shown.count, places: [place])
        return ok(["view": place, "count": shown.count, "total": seen.count, "truncated": seen.count > shown.count,
                   "tasks": shown.map { taskJSON($0.record, view: $0.view, store: store) }])
    }

    // MARK: get_task

    private func getTask(_ arguments: MCPObject, store: Store) -> AgentToolOutcome {
        guard let id = arguments["id"] as? String, !id.isEmpty else { return invalid("id is required.") }
        let record = store.record("tasks", id: id)
        let target = record.map { snapshot($0, store: store).target } ?? AgentTarget()
        if case .denied(let denial) = AgentAccess.check(connection, tool: .getTask, targets: record == nil ? [] : [target], settings: runtime.settings) {
            // A task outside the limit looks exactly like one that does not exist.
            if case .projectOutsideLimit = denial { return invalid("No task with that id.") }
            if case .sharedProjectExcluded = denial { return invalid("No task with that id.") }
            return denied(denial)
        }
        guard let record, TaskKind.mayComplete(record), let view = AgentAccess.redact(snapshot(record, store: store), for: connection) else { return invalid("No task with that id.") }
        logRead(count: 1, places: [projectName(view.projectID, store: store)])
        return ok(["task": taskJSON(record, view: view, store: store)])
    }

    // MARK: list_projects

    private func listProjects(store: Store) -> AgentToolOutcome {
        if case .denied(let denial) = AgentAccess.check(connection, tool: .listProjects, settings: runtime.settings) { return denied(denial) }
        var infos = [AgentProjectInfo(id: AgentProjectLimit.inboxID, name: "Inbox")]
        infos += store.projects.map { AgentProjectInfo(id: $0.id, name: $0.name, isShared: isShared($0.id, store: store)) }
        let allowed = AgentAccess.visibleProjects(infos, for: connection)
        runtime.append(AgentActivityEntry(connectionID: connection.id, connectionName: connection.shortName, time: runtime.now(), kind: .read,
                                          summary: "Listed \(allowed.count) \(allowed.count == 1 ? "project" : "projects")"))
        return ok(["projects": allowed.map { ["id": $0.id, "name": $0.name, "shared": $0.isShared] as MCPObject }])
    }

    // MARK: add_tasks

    private func addTasks(_ arguments: MCPObject, store: Store, workspace: Workspace) async -> AgentToolOutcome {
        guard let raw = arguments["tasks"] as? [Any] else { return invalid("tasks must be a list of text lines.") }
        guard raw.allSatisfy({ $0 is String }) else { return invalid("Every item in tasks must be text.") }
        let lines = raw.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var projectID: String?
        if let project = arguments["project"] as? String {
            let resolved = resolveProject(project, store: store)
            guard resolved.found else { return invalid("No project matches “\(project.prefix(60))”. Use list_projects.") }
            projectID = resolved.id
        }
        let target = AgentTarget(projectID: projectID, isShared: isShared(projectID, store: store))
        if case .denied(let denial) = AgentAccess.check(connection, tool: .addTasks, targets: [target], itemCount: lines.count, settings: runtime.settings) { return denied(denial) }

        switch runtime.limits.consume(lines.count, connectionID: connection.id, at: runtime.now()) {
        case .allowed: break
        case .limited(let retryAfter):
            let wait = retryAfter.isFinite ? "Try again in \(max(1, Int(retryAfter))) seconds." : "Add fewer tasks at a time."
            return fail(AgentWire.Reason.limited, "Too many changes in a minute (the limit is 60). \(wait)")
        }
        if case .needsConfirmation(let count) = AgentGuards.bulkGate(changing: lines.count, threshold: runtime.settings.bulkThreshold) {
            guard await runtime.confirmBulk(connection: connection, summary: "add \(count) tasks", count: count) else {
                return fail(AgentWire.Reason.declined, "The user declined this change in Taskfold. Nothing was added.")
            }
            // The question can sit for a while: the switch or the connection may have changed meanwhile.
            if case .denied(let denial) = AgentAccess.check(runtime.connection(id: connection.id) ?? connection, tool: .addTasks, targets: [target], itemCount: lines.count, settings: runtime.settings) { return denied(denial) }
        }

        var added: [MCPObject] = [], failed: [MCPObject] = []
        for line in lines {
            // The project comes from the `project` argument, never from "#Project" typed in the text, so the limit above holds.
            let id = workspace.add(line, project: projectID ?? "", date: nil, declined: ["project_id", "section_id", "assigned_to"], scope: .inbox)
            guard let id, let record = store.record("tasks", id: id) else { failed.append(["line": String(line.prefix(120)), "reason": store.error ?? "Taskfold couldn’t add this line."]); continue }
            let view = snapshot(record, store: store)
            runtime.append(AgentActivityEntry.added(connection, time: runtime.now(), task: view))
            added.append(taskJSON(record, view: view, store: store))
        }
        return ok(["added": added, "failed": failed])
    }

    // MARK: update_task

    /// A task id the connection may touch, or nil (which reads as "no such task"): out of limit, shared or not a task.
    private func writable(_ id: String, tool: AgentTool, store: Store) -> (record: Record, view: AgentTaskSnapshot)? {
        guard let record = store.record("tasks", id: id), TaskKind.mayComplete(record) else { return nil }
        let view = snapshot(record, store: store)
        guard !view.isShared || connection.includeShared, connection.projectLimit.allows(projectID: view.projectID) else { return nil }
        return (record, view)
    }

    private static let sharedWriteMessage = "Changing tasks in shared projects isn’t available to agents yet."

    private func updateTask(_ arguments: MCPObject, store: Store, workspace: Workspace) async -> AgentToolOutcome {
        guard let id = arguments["id"] as? String, !id.isEmpty else { return invalid("id is required.") }
        // Scope, switch and pause first, so a connection without Change learns that before anything about the task.
        if case .denied(let denial) = AgentAccess.check(connection, tool: .updateTask, settings: runtime.settings) { return denied(denial) }
        guard let found = writable(id, tool: .updateTask, store: store) else { return invalid("No task with that id.") }
        let before = found.view
        if before.isShared { return fail(AgentWire.Reason.denied, Self.sharedWriteMessage) }

        var fields: [String: JSON] = [:]
        if let value = arguments["title"] {
            guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return invalid("title must be text that isn’t empty.") }
            fields["title"] = .string(String(text.prefix(500)))
        }
        if let value = arguments["notes"] {
            guard let text = value as? String else { return invalid("notes must be text.") }
            guard connection.includeNotes else { return fail(AgentWire.Reason.denied, "This connection can’t change notes because Include notes is off. Change it in Taskfold Settings ▸ Agents.") }
            fields["description"] = .string(String(text.prefix(20_000)))
        }
        if let value = arguments["due_date"] {
            if value is NSNull || (value as? String)?.isEmpty == true {
                fields.merge(["due_date": .null, "due_time": .null, "time_zone": .null, "scheduled_at": .null]) { _, new in new }
            } else if let text = value as? String, Dates.parse(text, calendar: calendar) != nil {
                fields.merge(TaskPlanner.dayFields(task: found.record, day: text, calendar: calendar)) { _, new in new }
                if fields["due_date"] == nil { fields["due_date"] = .string(text) }
            } else { return invalid("due_date must be YYYY-MM-DD, or an empty string to remove the date.") }
        }
        if let value = arguments["priority"] {
            guard let number = value as? Int, (1...4).contains(number) else { return invalid("priority must be a whole number from 1 (highest) to 4.") }
            fields["priority"] = .number(Double(number))
        }
        if let value = arguments["project"] {
            guard let text = value as? String else { return invalid("project must be text.") }
            let resolved = resolveProject(text, store: store)
            guard resolved.found else { return invalid("No project matches “\(text.prefix(60))”. Use list_projects.") }
            let destination = AgentTarget(projectID: resolved.id, isShared: isShared(resolved.id, store: store), taskID: id)
            if destination.isShared { return fail(AgentWire.Reason.denied, Self.sharedWriteMessage) }
            if case .denied(let denial) = AgentAccess.check(connection, tool: .updateTask, targets: [destination], settings: runtime.settings) { return denied(denial) }
            fields["project_id"] = resolved.id.map { .string($0) } ?? .null
        }
        guard !fields.isEmpty else { return invalid("Give at least one of title, notes, due_date, priority or project to change.") }

        switch runtime.limits.consume(1, connectionID: connection.id, at: runtime.now()) {
        case .allowed: break
        case .limited(let retryAfter): return fail(AgentWire.Reason.limited, "Too many changes in a minute (the limit is 60). Try again in \(max(1, Int(retryAfter.isFinite ? retryAfter : 60))) seconds.")
        }
        guard workspace.updateTasks([id], fields: fields, name: "Change Task (Agent)"), let updated = store.record("tasks", id: id) else {
            return fail(AgentWire.Reason.failed, store.error ?? "Taskfold couldn’t change this task.")
        }
        let after = snapshot(updated, store: store)
        if before.fieldValues != after.fieldValues {
            runtime.append(AgentActivityEntry.changed(connection, time: runtime.now(), before: before, after: after))
        }
        return ok(["task": taskJSON(updated, view: AgentAccess.redact(after, for: connection) ?? after, store: store), "changed": before.fieldValues != after.fieldValues])
    }

    // MARK: complete_task and reopen_task

    private func setCompletion(_ arguments: MCPObject, complete: Bool, store: Store, workspace: Workspace) async -> AgentToolOutcome {
        let tool: AgentTool = complete ? .completeTask : .reopenTask
        var requested: [String] = []
        if let single = arguments["id"] as? String, !single.isEmpty { requested.append(single) }
        if let many = arguments["ids"] {
            guard let list = many as? [Any], list.allSatisfy({ $0 is String }) else { return invalid("ids must be a list of task ids.") }
            requested += list.compactMap { $0 as? String }
        }
        var seen = Set<String>()
        let ids = requested.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !ids.isEmpty else { return invalid("Give a task id in id, or a list in ids.") }
        guard ids.count <= AgentTool.maxAddPerCall else { return invalid("\(complete ? "Complete" : "Reopen") at most \(AgentTool.maxAddPerCall) tasks per call.") }
        if case .denied(let denial) = AgentAccess.check(connection, tool: tool, settings: runtime.settings) { return denied(denial) }

        var failed: [MCPObject] = [], unchanged: [String] = [], todo: [(record: Record, view: AgentTaskSnapshot)] = []
        for id in ids {
            guard let found = writable(id, tool: tool, store: store) else { failed.append(["id": id, "reason": "No task with that id."]); continue }
            if found.view.isShared { failed.append(["id": id, "reason": Self.sharedWriteMessage]); continue }
            if found.record.completed == complete { unchanged.append(id) } else { todo.append(found) }
        }
        if !todo.isEmpty {
            switch runtime.limits.consume(todo.count, connectionID: connection.id, at: runtime.now()) {
            case .allowed: break
            case .limited(let retryAfter): return fail(AgentWire.Reason.limited, "Too many changes in a minute (the limit is 60). Try again in \(max(1, Int(retryAfter.isFinite ? retryAfter : 60))) seconds.")
            }
            if case .needsConfirmation(let count) = AgentGuards.bulkGate(changing: todo.count, threshold: runtime.settings.bulkThreshold) {
                guard await runtime.confirmBulk(connection: connection, summary: "\(complete ? "complete" : "reopen") \(count) tasks", count: count) else {
                    return fail(AgentWire.Reason.declined, "The user declined this change in Taskfold. Nothing was changed.")
                }
                if case .denied(let denial) = AgentAccess.check(runtime.connection(id: connection.id) ?? connection, tool: tool, settings: runtime.settings) { return denied(denial) }
            }
        }
        // One commit, so Edit ▸ Undo takes the whole request back in one step.
        let current = todo.compactMap { store.record("tasks", id: $0.record.id) }.filter { $0.completed != complete }
        var changes: [Mutation] = []
        for task in current { changes += store.toggleChanges(task) }
        var saved = changes.isEmpty
        if !changes.isEmpty { workspace.run(complete ? "Complete Tasks (Agent)" : "Reopen Tasks (Agent)") { saved = store.commit(changes) } }
        guard saved else { return fail(AgentWire.Reason.failed, store.error ?? "Taskfold couldn’t save this change.") }

        var done: [MCPObject] = []
        for old in todo {
            guard let after = store.record("tasks", id: old.record.id) else { continue }
            let view = snapshot(after, store: store)
            let time = runtime.now()
            runtime.append(complete ? AgentActivityEntry.completed(connection, time: time, task: view) : AgentActivityEntry.reopened(connection, time: time, task: view))
            done.append(taskJSON(after, view: AgentAccess.redact(view, for: connection) ?? view, store: store))
        }
        return ok([complete ? "completed" : "reopened": done, "already": unchanged, "failed": failed])
    }

    // MARK: Days

    private func dayArgument(_ arguments: MCPObject) -> Date? {
        guard let text = arguments["date"] as? String, !text.isEmpty else { return calendar.startOfDay(for: Date()) }
        return Dates.parse(text, calendar: calendar).map { calendar.startOfDay(for: $0) }
    }

    private func events(on day: Date) -> [PlannerEvent] { PlannerFixtureSource.events(on: day, live: CalendarBusyStore.shared.events) }

    private func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }

    private func getDay(_ arguments: MCPObject, store: Store) -> AgentToolOutcome {
        guard let day = dayArgument(arguments) else { return invalid("date must be YYYY-MM-DD.") }
        if case .denied(let denial) = AgentAccess.check(connection, tool: .getDay, settings: runtime.settings) { return denied(denial) }
        let seen = visible(store.tasks, store: store)
        let hours = PlannerFixtureSource.hours(live: store.workingHours)
        let dayEvents = events(on: day)
        let bounds = calendar.dateInterval(of: .day, for: day) ?? DateInterval(start: day, duration: 86_400)
        let timed = dayEvents.filter { !$0.allDay && $0.end > $0.start && $0.interval.intersection(with: bounds) != nil }
        let totals = DayPlan.totals(seen.map(\.record), events: dayEvents, on: day, hours: hours, calendar: calendar)
        let planned = DayPlan.todayTasks(seen.map(\.record), day: TaskPlanner.dayKey(day, calendar: calendar), calendar: calendar)
        let byID = Dictionary(seen.map { ($0.record.id, $0.view) }, uniquingKeysWith: { first, _ in first })

        var result: MCPObject = [
            "date": Dates.day(day),
            "capacity": ["planned_minutes": totals.estimatedMinutes, "free_minutes": totals.freeMinutes, "working_minutes": totals.workingMinutes,
                         "busy_minutes": totals.busyMinutes, "over_minutes": totals.overMinutes, "unestimated_tasks": totals.unestimatedCount,
                         "task_count": totals.taskCount] as MCPObject,
            // Busy time only: meeting titles, people and places never leave Taskfold.
            "busy": timed.map { ["start": Self.iso(max($0.start, bounds.start)), "end": Self.iso(min($0.end, bounds.end))] as MCPObject },
            "all_day_events": dayEvents.filter { $0.allDay }.count,
            "tasks": planned.compactMap { record in byID[record.id].map { taskJSON(record, view: $0, store: store) } }
        ]
        if let window = hours?.interval(on: day, calendar: calendar) { result["working_hours"] = ["start": Self.iso(window.start), "end": Self.iso(window.end)] as MCPObject }
        else { result["working_hours"] = NSNull() }
        var fixtureEvents = false
        #if DEBUG
        fixtureEvents = ScheduleFixture.enabled || DayPlanFixture.enabled
        #endif
        if !CalendarBusyStore.shared.anyConnected && !fixtureEvents { result["note"] = "No calendar is connected in Taskfold, so meetings are not counted." }
        logRead(count: planned.count, places: [Dates.day(day) == Dates.day(Date()) ? "Today" : Dates.day(day)])
        return ok(result)
    }

    // MARK: propose_schedule

    private func proposeSchedule(store: Store) -> AgentToolOutcome {
        if case .denied(let denial) = AgentAccess.check(connection, tool: .proposeSchedule, settings: runtime.settings) { return denied(denial) }
        let day = calendar.startOfDay(for: Date())
        let seen = visible(store.tasks, store: store)
        var notBefore: Date? = Date()
        #if DEBUG
        if ScheduleFixture.enabled { notBefore = nil }
        #endif
        let plan = SchedulePlan.make(tasks: seen.map(\.record), events: events(on: day), on: day, hours: PlannerFixtureSource.hours(live: store.workingHours),
                                     eveningIDs: Set(store.planningState.evening), notBefore: notBefore, calendar: calendar)
        let titles = Dictionary(seen.map { ($0.record.id, $0.view.title) }, uniquingKeysWith: { first, _ in first })
        let state: String
        switch plan.state {
        case .proposal: state = "proposal"
        case .nothingFits: state = "nothing_fits"
        case .needsEstimates: state = "needs_estimates"
        case .nothingToPlan: state = "nothing_to_plan"
        }
        logRead(count: plan.blocks.count, places: ["Today"])
        return ok(["applied": false, "state": state, "headline": plan.headline,
                   "note": "This is only a proposal. Nothing was changed. The user applies a schedule inside Taskfold.",
                   "blocks": plan.blocks.map { ["task_id": $0.taskID, "title": titles[$0.taskID] ?? "", "start": Self.iso($0.start), "end": Self.iso($0.end), "minutes": $0.minutes] as MCPObject },
                   "didnt_fit": plan.didntFit.map { ["task_id": $0.taskID, "title": titles[$0.taskID] ?? "", "reason": $0.reason.message] as MCPObject }])
    }
}
