import Foundation

// Reading and writing tasks the way an agent may (Phase 11.7): the snapshot the access checks work on, and Undo for an
// activity-log entry. Every write goes through the normal `Workspace` mutation path, so the window's undo, sync and reminders
// behave as they do for a person's edit.

extension AgentRuntime {
    // MARK: Reading

    func isShared(_ projectID: String?, store: Store) -> Bool {
        guard let projectID, !projectID.isEmpty else { return false }
        if store.nativeConversationTeamCache?.knownTeams[projectID] != nil { return true }
        guard let project = store.record("projects", id: projectID) else { return false }
        return project["team_id"] != .null && project["team_id"] != .string("")
    }

    func projectName(_ id: String?, store: Store) -> String {
        guard let id, !id.isEmpty else { return "Inbox" }
        return store.record("projects", id: id)?.name ?? "Project"
    }

    func snapshot(_ task: Record, store: Store) -> AgentTaskSnapshot {
        let project = task.string("project_id")
        let id: String? = project.isEmpty ? nil : project
        return AgentTaskSnapshot(id: task.id, title: task.title, notes: task.string("description"), projectID: id, isShared: isShared(id, store: store),
                                 due: task.due, priority: task.priority, isDone: task.completed)
    }

    func currentSnapshot(taskID: String?) -> AgentTaskSnapshot? {
        guard let taskID, let store, let record = store.record("tasks", id: taskID) else { return nil }
        return snapshot(record, store: store)
    }

    // MARK: Undo

    func undoPlan(for entry: AgentActivityEntry) -> AgentUndoPlan {
        AgentUndo.plan(for: entry, current: currentSnapshot(taskID: entry.taskID))
    }

    /// One entry, one undo group. Disabled when the task was changed since ("Changed since").
    @discardableResult
    func undo(_ entryID: UUID) -> AgentUndoResult {
        guard let entry = log.entries.first(where: { $0.id == entryID }) else { return .unavailable("That entry is no longer in the log.") }
        switch undoPlan(for: entry) {
        case .available(let action):
            let result = perform(action, name: "Undo \(entry.connectionName)’s Change")
            if result == .undone { markUndone(entryID) }
            return result
        case .changedSince: return .unavailable("Changed since")
        case .taskGone: return .unavailable("The task is gone.")
        case .alreadyUndone: return .unavailable("Already undone.")
        case .notUndoable: return .unavailable("Nothing to undo.")
        }
    }

    /// "Undo All" for a session: newest first, each against the task as it is by then. Entries changed since stay as they are.
    @discardableResult
    func undoAll(sessionID: String) -> (undone: Int, kept: Int) {
        guard let session = log.sessions().first(where: { $0.id == sessionID }) else { return (0, 0) }
        var undone = 0, kept = 0
        for entry in session.changes.reversed() {
            if entry.undoneAt != nil { continue }
            if case .available = undoPlan(for: entry), undo(entry.id) == .undone { undone += 1 } else { kept += 1 }
        }
        return (undone, kept)
    }

    private func perform(_ action: AgentUndoAction, name: String) -> AgentUndoResult {
        guard let store, let workspace else { return .unavailable("Taskfold isn’t ready.") }
        switch action {
        case .deleteCreatedTask(let id):
            guard store.record("tasks", id: id) != nil else { return .unavailable("The task is gone.") }
            guard store.children(of: id).isEmpty else { return .unavailable("Changed since") }
            var saved = false
            workspace.run(name) { saved = store.commit([Mutation(table: "tasks", recordID: id, method: "DELETE", fields: [:])]) }
            return saved ? .undone : .unavailable(store.error ?? "Taskfold couldn’t undo this.")
        case .reopen(let id): return setCompletion(id, completed: false, name: name)
        case .complete(let id): return setCompletion(id, completed: true, name: name)
        case .restoreFields(let id, let values):
            guard let record = store.record("tasks", id: id) else { return .unavailable("The task is gone.") }
            var fields: [String: JSON] = [:]
            if let title = values[AgentField.title.rawValue] { fields["title"] = .string(title) }
            if let notes = values[AgentField.notes.rawValue] { fields["description"] = .string(notes) }
            if let priority = values[AgentField.priority.rawValue].flatMap(Double.init) { fields["priority"] = .number(priority) }
            if let project = values[AgentField.project.rawValue] { fields["project_id"] = project == AgentProjectLimit.inboxID ? .null : .string(project) }
            if let due = values[AgentField.due.rawValue] {
                if due.isEmpty { fields.merge(["due_date": .null, "due_time": .null, "time_zone": .null, "scheduled_at": .null]) { _, new in new } }
                else if let seconds = Double(due) {
                    let day = Dates.day(Date(timeIntervalSince1970: seconds))
                    fields.merge(TaskPlanner.dayFields(task: record, day: day)) { _, new in new }
                    if fields["due_date"] == nil { fields["due_date"] = .string(day) }
                }
            }
            guard !fields.isEmpty else { return .undone }
            return workspace.updateTasks([id], fields: fields, name: name) ? .undone : .unavailable(store.error ?? "Taskfold couldn’t undo this.")
        }
    }

    private func setCompletion(_ id: String, completed: Bool, name: String) -> AgentUndoResult {
        guard let store, let workspace, let task = store.record("tasks", id: id) else { return .unavailable("The task is gone.") }
        if task.completed == completed { return .undone }
        var saved = false
        workspace.run(name) { saved = store.commit(store.toggleChanges(task)) }
        return saved ? .undone : .unavailable(store.error ?? "Taskfold couldn’t undo this.")
    }
}
