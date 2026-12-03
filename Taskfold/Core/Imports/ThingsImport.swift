import Foundation

// Things 3 -> Taskfold (Phase 11.8). The Mac platform layer reads the running Things through Apple Events and fills
// these plain values (11.9); this file only maps them. No Apple Events calls live in Core.

enum ThingsWhen: Equatable, Sendable {
    case none            // Inbox / Anytime: no date
    case today
    case evening         // This Evening
    case someday
    case date(String)    // yyyy-MM-dd (Upcoming)
}

enum ThingsStatus: String, Sendable { case open, completed, canceled }

struct ThingsAreaValue: Equatable, Sendable {
    var id: String
    var name: String
    var tags: [String] = []
    init(id: String, name: String) { self.id = id; self.name = name }
}

struct ThingsHeadingValue: Equatable, Sendable {
    var id: String
    var name: String
    init(id: String, name: String) { self.id = id; self.name = name }
}

struct ThingsChecklistItemValue: Equatable, Sendable {
    var id: String?
    var name: String
    var completed = false
    init(id: String? = nil, name: String, completed: Bool = false) { self.id = id; self.name = name; self.completed = completed }
}

/// A repeat rule as far as the platform layer could read it. Things' scripting dictionary doesn't expose the
/// rule, so most repeating items arrive as `text` only (e.g. "Every 2 weeks, after completion").
struct ThingsRepeatValue: Equatable, Sendable {
    var text: String
    var rule: ImportRecurrenceRule?
    init(text: String, rule: ImportRecurrenceRule? = nil) { self.text = text; self.rule = rule }
}

struct ThingsProjectValue: Equatable, Sendable {
    var id: String
    var name: String
    var notes = ""
    var areaID: String?
    var tags: [String] = []
    var when = ThingsWhen.none
    var deadline: String?
    var status = ThingsStatus.open
    var headings: [ThingsHeadingValue] = []
    init(id: String, name: String) { self.id = id; self.name = name }
}

struct ThingsTodoValue: Equatable, Sendable {
    var id: String
    var name: String
    var notes = ""
    var projectID: String?
    var headingID: String?
    var areaID: String?
    var tags: [String] = []
    var when = ThingsWhen.none
    /// The reminder time that goes with a dated or Today to-do ("HH:mm").
    var reminderTime: String?
    var deadline: String?
    var status = ThingsStatus.open
    var completionDay: String?
    var creationDay: String?
    var checklist: [ThingsChecklistItemValue] = []
    var repeating: ThingsRepeatValue?
    init(id: String, name: String) { self.id = id; self.name = name }
}

enum ThingsImport {
    struct Options: Equatable, Sendable {
        /// The user's current civil day: "Today" and "This Evening" are dated to it.
        var today: String
        /// "from-things"; nil turns the marker label off.
        var sourceLabel: String? = ImportSource.things.sourceLabel
        /// Bring completed to-dos from the Logbook (last `logbookDays` days). Canceled ones are never brought.
        var includeLogbook = false
        var logbookDays = 30
        init(today: String) { self.today = today }
    }

    static func plan(areas: [ThingsAreaValue], projects: [ThingsProjectValue], todos: [ThingsTodoValue], options: Options) -> ImportPlan {
        var builder = ImportPlanBuilder(source: .things, groupingNoun: "area")
        var areaKeys: [String: ImportSourceKey] = [:], projectKeys: [String: ImportSourceKey] = [:]
        var headingKeys: [String: ImportSourceKey] = [:], headingProject: [String: String] = [:]
        for area in areas where areaKeys[area.id] == nil {
            let key = ImportSourceKey(.things, .project, "area:" + area.id)
            areaKeys[area.id] = key
            let name = ImportText.trimmed(area.name)
            builder.add(ImportProject(key: key, name: name.isEmpty ? "Area" : name, isGrouping: true, mapping: ImportMapping("Areas", "Projects")))
            if !area.tags.isEmpty { builder.warn(key, name, "Area tags aren't kept. Tag the tasks you want labelled.") }
        }
        for project in projects where projectKeys[project.id] == nil {
            let completed = project.status != .open
            if completed && !(options.includeLogbook && project.status == .completed) { builder.skipCompleted(); continue }
            let key = ImportSourceKey(.things, .project, "project:" + project.id)
            projectKeys[project.id] = key
            let name = ImportText.trimmed(project.name)
            var notes = ImportText.trimmed(project.notes)
            if let day = ImportText.validDay(project.deadline) { notes = ImportText.appending("Deadline: " + day, to: notes); builder.warn(key, name, "Projects have no deadline in Taskfold, so it is written in the project's description.") }
            switch project.when {
            case .none: break
            case .today, .evening, .someday, .date: builder.warn(key, name, "Projects have no start date or Someday in Taskfold, so it is just a project.")
            }
            let parent = project.areaID.flatMap { areaKeys[$0] }
            builder.add(ImportProject(key: key, name: name.isEmpty ? "Project" : name, notes: notes, parentKey: parent,
                                      mapping: parent == nil ? ImportMapping("Projects", "Projects") : ImportMapping("Projects", "Sub-projects")))
            if !project.tags.isEmpty { builder.warn(key, name, "Project tags aren't kept. Tag the tasks you want labelled.") }
            for heading in project.headings where headingKeys[heading.id] == nil {
                let hkey = ImportSourceKey(.things, .section, heading.id)
                headingKeys[heading.id] = hkey; headingProject[heading.id] = project.id
                builder.add(ImportSection(key: hkey, projectKey: key, name: ImportText.trimmed(heading.name), mapping: ImportMapping("Headings", "Sections")))
            }
        }
        var seen = Set<String>()
        for todo in todos {
            guard seen.insert(todo.id).inserted else { continue }
            let title = ImportText.trimmed(todo.name)
            if todo.status != .open {
                let keep = options.includeLogbook && todo.status == .completed && recent(todo.completionDay, today: options.today, within: options.logbookDays)
                if !keep { builder.skipCompleted(); continue }
            }
            let key = ImportSourceKey(.things, .task, todo.id)
            var task = ImportTask(key: key, title: title.isEmpty ? "Untitled" : title)
            task.notes = ImportText.trimmed(todo.notes)
            task.createdAt = todo.creationDay
            task.mappings.append(ImportMapping("To-dos", "Tasks"))
            if let pid = todo.projectID, let project = projectKeys[pid] {
                task.projectKey = project
                if let hid = todo.headingID, let section = headingKeys[hid], headingProject[hid] == pid { task.sectionKey = section }
            } else if let pid = todo.projectID, !pid.isEmpty {
                builder.warn(key, task.title, "Its project isn't part of this import, so it goes to the Inbox.")
            } else if let aid = todo.areaID, let area = areaKeys[aid] {
                task.projectKey = area
            }
            var labels: [String] = []
            for tag in todo.tags { if let name = builder.label(tag, mapping: ImportMapping("Tags", "Labels")) { labels.append(name) } }
            if let marker = options.sourceLabel, let name = builder.label(marker, mapping: nil) { labels.append(name) }
            task.labels = ImportText.unique(labels)
            switch todo.when {
            case .none: break
            case .today:
                task.dueDate = options.today; task.dueTime = ImportText.validTime(todo.reminderTime)
                task.mappings.append(ImportMapping("Today", "Today"))
            case .evening:
                task.dueDate = options.today; task.planning = .evening
                task.mappings.append(ImportMapping("This Evening", "This Evening"))
            case .someday:
                task.planning = .someday
                task.mappings.append(ImportMapping("Someday", "Someday"))
            case .date(let day):
                if let valid = ImportText.validDay(day) {
                    task.dueDate = valid; task.dueTime = ImportText.validTime(todo.reminderTime)
                    task.mappings.append(ImportMapping("When dates", "Due dates"))
                } else { builder.warn(key, task.title, "Its When date can't be read and was left out.") }
            }
            if let deadline = todo.deadline {
                if let day = ImportText.validDay(deadline) { task.deadlineDate = day; task.mappings.append(ImportMapping("Deadlines", "Deadlines")) }
                else { builder.warn(key, task.title, "Its deadline can't be read and was left out.") }
            }
            if todo.status == .completed { task.completed = true; task.completedAt = todo.completionDay }
            if let repeating = todo.repeating {
                builder.applyRecurrence(repeating.rule, text: repeating.text, to: &task)
            }
            builder.add(task)
            for (n, item) in todo.checklist.enumerated() {
                let name = ImportText.trimmed(item.name)
                guard !name.isEmpty else { continue }
                var child = ImportTask(key: ImportSourceKey(.things, .task, item.id ?? todo.id + "#\(n)"), title: name, parentKey: key)
                child.completed = item.completed
                child.mappings = [ImportMapping("Checklist items", "Subtasks")]
                builder.add(child)
            }
        }
        return builder.build()
    }

    private static func recent(_ day: String?, today: String, within days: Int) -> Bool {
        guard let day = ImportText.validDay(day), let age = ImportText.days(from: day, to: today) else { return false }
        return age >= 0 && age <= days
    }
}
