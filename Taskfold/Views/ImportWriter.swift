import Foundation

// Phase 11.9: turns an `ImportPlan` (Core, 11.8) into the records the normal Store path writes. The whole import is
// ONE `commit`, so it is one Undo. Every imported project and task carries `source_metadata` (the plan's
// `ImportSourceKey`), which is how a second run skips what is already there. Sections and labels have no such column, so
// they are matched by name: a section by (project, name), a label by name.

struct ImportWrite {
    var mutations: [Mutation]
    /// Top-level tasks created; subtasks are counted apart.
    var tasksAdded: Int
    var subtasksAdded = 0
    var projectsAdded: Int
}

enum ImportWriter {
    /// What is already in the workspace.
    struct Existing {
        var projects: [Record] = []
        var sections: [Record] = []
        var labels: [Record] = []
        var tasks: [Record] = []
        var viewOrders: [Record] = []
    }

    /// Keys that an earlier run (or a name match for sections and labels) already brought in.
    static func alreadyImported(_ plan: ImportPlan, existing: Existing) -> Set<ImportSourceKey> {
        var keys = ImportSourceKey.existing(in: existing.projects + existing.tasks)
        let projectIDs = projectMap(existing)
        for section in plan.sections {
            guard let projectID = projectIDs[section.projectKey] else { continue }
            if existing.sections.contains(where: { $0.string("project_id") == projectID && $0.name.lowercased() == section.name.lowercased() }) { keys.insert(section.key) }
        }
        let names = Set(existing.labels.map { $0.name.lowercased() })
        for label in plan.labels where names.contains(label.name.lowercased()) { keys.insert(label.key) }
        return keys
    }

    private static func projectMap(_ existing: Existing) -> [ImportSourceKey: String] {
        var map: [ImportSourceKey: String] = [:]
        for row in existing.projects + existing.tasks { if let key = ImportSourceKey(metadata: row["source_metadata"]) { map[key] = row.id } }
        return map
    }

    static func write(_ plan: ImportPlan, account: String, existing: Existing, today: String, now: Date = Date()) -> ImportWrite {
        let imported = alreadyImported(plan, existing: existing)
        let fresh = plan.removingImported(imported)
        var changes: [Mutation] = []
        var ids = projectMap(existing)               // key -> record id, for new and already imported items
        let stamp = ISO8601DateFormatter()
        func uuid() -> String { UUID().uuidString.lowercased() }

        // Labels, by name.
        var labelIDs = Dictionary(existing.labels.map { ($0.name.lowercased(), $0.id) }, uniquingKeysWith: { first, _ in first })
        var labelCount = 0
        func labelID(_ name: String) -> String {
            let folded = name.lowercased()
            if let id = labelIDs[folded] { return id }
            let id = uuid(); labelIDs[folded] = id
            let row = Record(["id": .string(id), "user_id": .string(account), "name": .string(name), "color": .string("#8b5cf6")])
            changes.append(Mutation(table: "labels", recordID: id, method: "POST", fields: row.fields, insertOnly: true)); labelCount += 1
            return id
        }
        for label in fresh.labels { _ = labelID(label.name) }

        // Projects, parents first.
        var order = (existing.projects.map { $0["order_index"].integer }.max() ?? -1) + 1
        var projectsAdded = 0
        for project in fresh.projects {
            let id = uuid(); ids[project.key] = id
            let row = Record(["id": .string(id), "user_id": .string(account), "name": .string(project.name), "color": .string(project.color ?? "#8b5cf6"),
                              "order_index": .number(Double(order)), "description": .string(project.notes), "is_archived": .bool(false),
                              "parent_id": project.parentKey.flatMap { ids[$0] }.map(JSON.string) ?? .null, "source_metadata": project.key.metadata])
            order += 1; projectsAdded += 1
            changes.append(Mutation(table: "projects", recordID: id, method: "POST", fields: row.fields, insertOnly: true))
        }

        // Sections.
        var sectionIDs: [ImportSourceKey: String] = [:]
        var sectionOrder: [String: Int] = [:]
        for section in plan.sections {
            guard let projectID = ids[section.projectKey] else { continue }
            if let match = existing.sections.first(where: { $0.string("project_id") == projectID && $0.name.lowercased() == section.name.lowercased() }) { sectionIDs[section.key] = match.id; continue }
            let id = uuid(); sectionIDs[section.key] = id
            let index = sectionOrder[projectID, default: (existing.sections.filter { $0.string("project_id") == projectID }.map { $0["order_index"].integer }.max() ?? -1) + 1]
            sectionOrder[projectID] = index + 1
            let row = Record(["id": .string(id), "user_id": .string(account), "project_id": .string(projectID), "name": .string(section.name), "order_index": .number(Double(index))])
            changes.append(Mutation(table: "sections", recordID: id, method: "POST", fields: row.fields, insertOnly: true))
        }

        // Tasks, parents first.
        var tasksAdded = 0, subtasksAdded = 0
        var rows: [ImportSourceKey: Record] = [:]
        var childCount: [String: Int] = [:]
        for row in existing.tasks { let parent = row.string("parent_id"); if !parent.isEmpty { childCount[parent, default: 0] += 1 } }
        var evening: [String] = [], someday: [String] = []
        let calendar = Calendar.current
        for (index, item) in fresh.tasks.enumerated() {
            let id = uuid(); ids[item.key] = id
            let created = createdStamp(item.createdAt, fallback: now.addingTimeInterval(-Double(index)), formatter: stamp)
            var row = Record.task(user: account, createdAt: created)
            row["id"] = .string(id)
            row["title"] = .string(item.title)
            var notes = item.notes
            row["priority"] = .number(Double(item.priority))
            row["labels"] = .array(item.labels.map { .string(labelID($0)) })
            row["source_metadata"] = item.key.metadata
            if let parentKey = item.parentKey, let parentID = ids[parentKey] {
                // A subtask or checklist item lives in its parent's project and section.
                let parent = rows[parentKey] ?? existing.tasks.first { $0.id == parentID }
                row["parent_id"] = .string(parentID)
                childCount[parentID, default: 0] += 1
                row["child_order"] = .number(Double(childCount[parentID] ?? 1))
                row["project_id"] = parent?["project_id"] ?? .null
                row["section_id"] = parent?["section_id"] ?? .null
            } else {
                if let key = item.projectKey, let project = ids[key] { row["project_id"] = .string(project) }
                if let key = item.sectionKey, let section = sectionIDs[key] { row["section_id"] = .string(section) }
            }
            if let day = item.dueDate { row["due_date"] = .string(day); if let time = item.dueTime { row["due_time"] = .string(time) } }
            if let deadline = item.deadlineDate { row["deadline_date"] = .string(deadline) }
            if let rule = item.recurrence {
                row["is_recurring"] = .bool(true); row["recurrence_pattern"] = rule
                if case .object(let fields) = rule, let end = fields["endDate"], end != .null { row["recurrence_end_date"] = end }
            }
            var specs: [JSON] = []
            for reminder in item.reminders {
                switch reminder {
                case .before(let minutes):
                    if item.dueDate != nil { specs.append(.object(ReminderSpec.relative(-minutes).raw)) }
                case .at(let when):
                    if let date = date(when, calendar: calendar) { specs.append(.object(ReminderSpec.absolute(date).raw)) }
                case .location(let place):
                    // Place reminders belong to a place saved on this device; the details go to the notes instead.
                    notes = ImportText.appending("\(place.arriving ? "When I arrive at" : "When I leave") \(place.title) (\(String(format: "%.4f, %.4f", place.latitude, place.longitude)))", to: notes)
                }
            }
            if !specs.isEmpty { row["reminder_specs"] = .array(Array(specs.prefix(ReminderSpec.maximum))) }
            row["description"] = .string(notes)
            if item.completed {
                row["completed"] = .bool(true)
                row["completed_at"] = .string(createdStamp(item.completedAt, fallback: now, formatter: stamp))
            } else if item.planning == .someday { someday.append(id) }
            else if item.planning == .evening { evening.append(id) }
            rows[item.key] = row
            if item.isSubtask { subtasksAdded += 1 } else { tasksAdded += 1 }
            changes.append(Mutation(table: "tasks", recordID: id, method: "POST", fields: row.fields, insertOnly: true))
        }

        // This Evening and Someday are lists in `view_orders` (Core/Planning.swift).
        func planning(_ key: String, add: [String]) {
            guard !add.isEmpty else { return }
            let current = existing.viewOrders.first { $0.id == key }
            let kept = Planning.ids(current, account: account).filter { !add.contains($0) }
            let ids = (add + kept).map(JSON.string)
            changes.append(Mutation(table: "view_orders", recordID: key, method: current == nil ? "POST" : "PATCH", fields: ["id": .string(key), "user_id": .string(account), "ids": .array(ids)]))
        }
        planning(Planning.somedayKey, add: someday)
        planning(Planning.eveningKey(today), add: evening)

        return ImportWrite(mutations: changes, tasksAdded: tasksAdded, subtasksAdded: subtasksAdded, projectsAdded: projectsAdded)
    }

    private static func createdStamp(_ value: String?, fallback: Date, formatter: ISO8601DateFormatter) -> String {
        guard let value, let day = ImportText.validDay(value) else { return formatter.string(from: fallback) }
        if value.count > 10, let full = formatter.date(from: value) { return formatter.string(from: full) }
        return day + "T12:00:00Z"
    }
    private static func date(_ value: ImportDateTime, calendar: Calendar) -> Date? {
        guard let day = Dates.parse(value.day, calendar: calendar) else { return nil }
        let parts = (ImportText.validTime(value.time) ?? "09:00").split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        return calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: day)
    }
}
