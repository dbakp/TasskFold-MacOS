import Foundation

// Apple Reminders -> Taskfold (Phase 11.8). The platform layer reads EventKit and fills these plain values; this file
// only maps them. Reminders are never changed by the mapping.

struct RemindersListValue: Equatable, Sendable {
    var id: String
    var title: String
    var colorHex: String?
    init(id: String, title: String, colorHex: String? = nil) { self.id = id; self.title = title; self.colorHex = colorHex }
}

struct RemindersWeekdayValue: Equatable, Sendable {
    /// EKWeekday: 1 = Sunday ... 7 = Saturday.
    var weekday: Int
    /// 0 = every such weekday; 1...5 or -1 for the nth.
    var weekNumber: Int
    init(_ weekday: Int, weekNumber: Int = 0) { self.weekday = weekday; self.weekNumber = weekNumber }
}

struct RemindersRecurrenceValue: Equatable, Sendable {
    enum Frequency: String, Sendable { case daily, weekly, monthly, yearly }
    var frequency: Frequency
    var interval = 1
    var daysOfWeek: [RemindersWeekdayValue] = []
    var daysOfMonth: [Int] = []
    var monthsOfYear: [Int] = []
    var setPositions: [Int] = []
    var endDay: String?
    var occurrenceCount = 0
    init(frequency: Frequency, interval: Int = 1) { self.frequency = frequency; self.interval = interval }

    var text: String {
        var parts = ["Every \(interval == 1 ? "" : "\(interval) ")" + [Frequency.daily: "day", .weekly: "week", .monthly: "month", .yearly: "year"][frequency]! + (interval == 1 ? "" : "s")]
        let names = ["", "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        if !daysOfWeek.isEmpty { parts.append("on " + daysOfWeek.map { (0...7).contains($0.weekday) ? (($0.weekNumber == 0 ? "" : "\($0.weekNumber). ") + names[$0.weekday]) : "?" }.joined(separator: ", ")) }
        if !daysOfMonth.isEmpty { parts.append("on day " + daysOfMonth.map(String.init).joined(separator: ", ")) }
        if !monthsOfYear.isEmpty { parts.append("in month " + monthsOfYear.map(String.init).joined(separator: ", ")) }
        if !setPositions.isEmpty { parts.append("position " + setPositions.map(String.init).joined(separator: ", ")) }
        if let endDay { parts.append("until " + endDay) }
        if occurrenceCount > 0 { parts.append("\(occurrenceCount) times") }
        return parts.joined(separator: " ")
    }
    func rule(anchorDay: String?) -> ImportRecurrenceRule {
        var rule = ImportRecurrenceRule(frequency: ImportRecurrenceRule.Frequency(rawValue: frequency.rawValue) ?? .daily)
        rule.interval = interval
        rule.weekdays = daysOfWeek.map { ImportWeekday($0.weekday - 1, ordinal: $0.weekNumber == 0 ? nil : $0.weekNumber) }
        rule.monthDays = daysOfMonth
        rule.months = monthsOfYear
        rule.setPosition = setPositions.count == 1 ? setPositions[0] : nil
        if setPositions.count > 1 { rule.setPosition = 0 } // forces "can't express"
        rule.endDay = endDay
        rule.count = occurrenceCount > 0 ? occurrenceCount : nil
        rule.anchorDay = anchorDay
        return rule
    }
}

enum RemindersAlarmValue: Equatable, Sendable {
    /// Seconds from the due date; negative = before.
    case relative(seconds: Double)
    case absolute(ImportDateTime)
    case location(ImportLocation)
}

struct RemindersReminderValue: Equatable, Sendable {
    var id: String
    var listID: String
    var title: String
    var notes = ""
    var due: ImportDateTime?
    /// EventKit priority: 0 none, 1...4 high (1), 5 medium, 6...9 low (9).
    var priority = 0
    var isFlagged = false
    var isCompleted = false
    var completionDay: String?
    var creationDay: String?
    var recurrence: RemindersRecurrenceValue?
    var url: String?
    var parentID: String?
    var sectionName: String?
    var tags: [String] = []
    var alarms: [RemindersAlarmValue] = []
    init(id: String, listID: String, title: String) { self.id = id; self.listID = listID; self.title = title }
}

enum RemindersImport {
    struct Options: Equatable, Sendable {
        /// Completed reminders are counted and skipped unless this is on.
        var includeCompleted = false
        /// "from-reminders"; nil turns the marker label off.
        var sourceLabel: String? = ImportSource.reminders.sourceLabel
        var flaggedLabel = "flagged"
        init() {}
    }

    /// EventKit priority bands to Taskfold: 1...4 -> P1, 5 -> P2, 6...9 -> P3, 0 -> P4.
    static func priority(_ value: Int) -> Int {
        switch value {
        case 1...4: return 1
        case 5: return 2
        case 6...9: return 3
        default: return 4
        }
    }

    static func plan(lists: [RemindersListValue], reminders: [RemindersReminderValue], options: Options = Options()) -> ImportPlan {
        var builder = ImportPlanBuilder(source: .reminders)
        var projectKeys: [String: ImportSourceKey] = [:]
        for list in lists where projectKeys[list.id] == nil {
            let name = ImportText.trimmed(list.title)
            let key = ImportSourceKey(.reminders, .project, list.id)
            projectKeys[list.id] = key
            builder.add(ImportProject(key: key, name: name.isEmpty ? "Reminders" : name, color: ImportText.color(list.colorHex), mapping: ImportMapping("Lists", "Projects")))
        }
        var sectionKeys: [String: ImportSourceKey] = [:]
        let order = orderedParentsFirst(reminders)
        let byID = Dictionary(order.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var imported = Set<String>()
        for item in order {
            if item.isCompleted && !options.includeCompleted { builder.skipCompleted(); continue }
            guard let list = projectKeys[item.listID] else {
                builder.warn(ImportSourceKey(.reminders, .task, item.id), item.title, "Its list isn't part of this import, so it goes to the Inbox.")
                imported.insert(item.id)
                let mapped = task(item, project: nil, section: nil, parent: nil, options: options, builder: &builder)
                builder.add(mapped)
                continue
            }
            var parent: ImportSourceKey?
            if let parentID = item.parentID, !parentID.isEmpty {
                if let ancestor = nearestImported(parentID, byID: byID, imported: imported) { parent = ImportSourceKey(.reminders, .task, ancestor) }
                else { builder.warn(ImportSourceKey(.reminders, .task, item.id), item.title, "Its parent reminder isn't part of this import, so it is a task of its own.") }
            }
            var section: ImportSourceKey?
            if parent == nil, let name = item.sectionName.map(ImportText.trimmed), !name.isEmpty {
                let id = list.id + "/" + name.lowercased()
                section = ImportSourceKey(.reminders, .section, id)
                if sectionKeys[id] == nil {
                    sectionKeys[id] = section
                    builder.add(ImportSection(key: section!, projectKey: list, name: name, mapping: ImportMapping("Sections", "Sections")))
                }
            }
            imported.insert(item.id)
            let mapped = task(item, project: list, section: section, parent: parent, options: options, builder: &builder)
            builder.add(mapped)
        }
        return builder.build()
    }

    private static func nearestImported(_ id: String, byID: [String: RemindersReminderValue], imported: Set<String>) -> String? {
        var current: String? = id, steps = 0
        while let candidate = current, steps < 50 {
            if imported.contains(candidate) { return candidate }
            current = byID[candidate]?.parentID; steps += 1
        }
        return nil
    }

    /// Parents first, so a child never refers to something the writer hasn't created. Cycles are broken, not followed.
    private static func orderedParentsFirst(_ items: [RemindersReminderValue]) -> [RemindersReminderValue] {
        let ids = Set(items.map(\.id))
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func depth(_ item: RemindersReminderValue) -> Int {
            var d = 0, current = item, seen: Set<String> = [item.id]
            while let parent = current.parentID, ids.contains(parent), let next = byID[parent], seen.insert(parent).inserted { d += 1; current = next }
            return d
        }
        return items.enumerated().sorted { (depth($0.element), $0.offset) < (depth($1.element), $1.offset) }.map(\.element)
    }

    private static func task(_ item: RemindersReminderValue, project: ImportSourceKey?, section: ImportSourceKey?, parent: ImportSourceKey?,
                             options: Options, builder: inout ImportPlanBuilder) -> ImportTask {
        let key = ImportSourceKey(.reminders, .task, item.id)
        let title = ImportText.trimmed(item.title)
        var task = ImportTask(key: key, title: title.isEmpty ? "Untitled reminder" : title, projectKey: parent == nil ? project : nil, sectionKey: section, parentKey: parent)
        task.notes = ImportText.trimmed(item.notes)
        if let url = item.url.map(ImportText.trimmed), !url.isEmpty { task.notes = ImportText.appending(url, to: task.notes) }
        task.mappings.append(parent == nil ? ImportMapping("Reminders", "Tasks") : ImportMapping("Subtasks", "Subtasks"))
        if item.url != nil { task.mappings.append(ImportMapping("URLs", "Notes")) }
        task.priority = priority(item.priority)
        if item.priority != 0 { task.mappings.append(ImportMapping("Priority", "P1\u{2013}P3")) }
        task.createdAt = item.creationDay
        task.completed = item.isCompleted
        task.completedAt = item.isCompleted ? item.completionDay : nil
        if let due = item.due, let day = ImportText.validDay(due.day) {
            task.dueDate = day; task.dueTime = ImportText.validTime(due.time)
            task.mappings.append(ImportMapping("Due dates", "Due dates"))
        } else if item.due != nil { builder.warn(key, task.title, "Its due date can't be read and was left out.") }
        var labels: [String] = []
        for tag in item.tags { if let name = builder.label(tag, mapping: ImportMapping("Tags", "Labels")) { labels.append(name) } }
        if item.isFlagged, let name = builder.label(options.flaggedLabel, mapping: nil) { labels.append(name); task.mappings.append(ImportMapping("Flagged", "Label \u{201C}\(options.flaggedLabel)\u{201D}")) }
        if let marker = options.sourceLabel, let name = builder.label(marker, mapping: nil) { labels.append(name) }
        task.labels = ImportText.unique(labels)
        for alarm in item.alarms {
            switch alarm {
            case .relative(let seconds):
                if seconds <= 0 { task.reminders.append(.before(minutes: Int((-seconds / 60).rounded()))) }
                else { builder.warn(key, task.title, "An alert after the due time isn't kept.") }
            case .absolute(let when): task.reminders.append(.at(when))
            case .location(let place): task.reminders.append(.location(place)); task.mappings.append(ImportMapping("Location alerts", "Location reminders"))
            }
        }
        if task.reminders.contains(where: { if case .before = $0 { return true }; if case .at = $0 { return true }; return false }) { task.mappings.append(ImportMapping("Alerts", "Reminders")) }
        if let repeating = item.recurrence {
            builder.applyRecurrence(repeating.rule(anchorDay: task.dueDate), text: repeating.text, to: &task)
        }
        return task
    }
}
