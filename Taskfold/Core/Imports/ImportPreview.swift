import Foundation

// Shared model for "Switch in one minute" (Phase 11.8). The three source mappers (Reminders, TickTick, Things) turn
// plain value types into one `ImportPlan`; the plan produces the preview and the stable source keys that make a
// re-import add only what is new. Nothing here talks to EventKit, Apple Events or the network.

enum ImportSource: String, Codable, Sendable, CaseIterable {
    case reminders, ticktick, things
    var title: String {
        switch self {
        case .reminders: return "Reminders"
        case .ticktick: return "TickTick"
        case .things: return "Things"
        }
    }
    /// The optional label that marks everything one run brought in ("from-things").
    var sourceLabel: String { "from-" + rawValue }
}

enum ImportItemKind: String, Codable, Sendable { case project, section, task, label }

/// One source item's identity: source + kind + the source's own id. Stored in `source_metadata` the way the Todoist
/// import stores its provider, so a later run can read the set of keys already in the account and skip them.
struct ImportSourceKey: Hashable, Codable, Sendable {
    let source: ImportSource
    let kind: ImportItemKind
    let id: String
    init(_ source: ImportSource, _ kind: ImportItemKind, _ id: String) { self.source = source; self.kind = kind; self.id = id }
    var rawValue: String { "\(source.rawValue):\(kind.rawValue):\(id)" }
    /// Written to the record's `source_metadata`.
    var metadata: JSON { .object(["provider": .string(source.rawValue), "kind": .string(kind.rawValue), "source_id": .string(id)]) }
    init?(metadata: JSON) {
        guard case .object(let fields) = metadata, case .string(let provider)? = fields["provider"], let source = ImportSource(rawValue: provider),
              case .string(let kind)? = fields["kind"], let kind = ImportItemKind(rawValue: kind),
              case .string(let id)? = fields["source_id"], !id.isEmpty else { return nil }
        self.init(source, kind, id)
    }
    /// Every key already present in `rows` (projects, sections, tasks, labels), for the dedupe set.
    static func existing(in rows: [Record]) -> Set<ImportSourceKey> {
        Set(rows.compactMap { ImportSourceKey(metadata: $0["source_metadata"]) })
    }
}

/// "In Things" and "In Taskfold" for one mapping row.
struct ImportMapping: Hashable, Sendable {
    let from: String
    let to: String
    init(_ from: String, _ to: String) { self.from = from; self.to = to }
}

struct ImportMappingRow: Equatable, Sendable {
    let from: String
    let to: String
    let count: Int
}

/// A civil date plus an optional wall-clock time, both already in the user's own zone.
struct ImportDateTime: Equatable, Sendable {
    var day: String
    var time: String?
    init(day: String, time: String? = nil) { self.day = day; self.time = time }
}

struct ImportLocation: Equatable, Sendable {
    var title: String
    var latitude: Double
    var longitude: Double
    var radius: Double
    var arriving: Bool
}

enum ImportReminder: Equatable, Sendable {
    /// Minutes before the due time (0 = at the due time).
    case before(minutes: Int)
    case at(ImportDateTime)
    case location(ImportLocation)
}

enum ImportPlanning: String, Sendable { case none, evening, someday }

struct ImportProject: Equatable, Sendable {
    var key: ImportSourceKey
    var name: String
    var color: String?
    var notes = ""
    var parentKey: ImportSourceKey?
    /// An area or folder: a container the source calls something other than a project.
    var isGrouping = false
    var mapping: ImportMapping
}

struct ImportSection: Equatable, Sendable {
    var key: ImportSourceKey
    var projectKey: ImportSourceKey
    var name: String
    var mapping: ImportMapping
}

struct ImportLabel: Equatable, Sendable {
    var key: ImportSourceKey
    var name: String
    /// nil for the marker labels Taskfold adds itself (they are not a source tag).
    var mapping: ImportMapping?
}

struct ImportTask: Equatable, Sendable {
    var key: ImportSourceKey
    var title: String
    var notes = ""
    var projectKey: ImportSourceKey?
    var sectionKey: ImportSourceKey?
    /// Set for subtasks and checklist items; they inherit the parent's project.
    var parentKey: ImportSourceKey?
    /// Taskfold priority, 1 (highest) ... 4 (none).
    var priority = 4
    var labels: [String] = []
    var dueDate: String?
    var dueTime: String?
    var deadlineDate: String?
    var planning = ImportPlanning.none
    /// A valid `recurrence_pattern` object, only when the rule is expressible exactly.
    var recurrence: JSON?
    var reminders: [ImportReminder] = []
    var completed = false
    var completedAt: String?
    var createdAt: String?
    var mappings: [ImportMapping] = []
    var isSubtask: Bool { parentKey != nil }
    var isRecurring: Bool { recurrence != nil }
}

struct ImportWarning: Equatable, Sendable {
    var key: ImportSourceKey?
    var itemTitle: String
    /// One plain sentence.
    var message: String
    var text: String { itemTitle.isEmpty ? message : "\u{201C}\(itemTitle)\u{201D}: \(message)" }
}

struct ImportCounts: Equatable, Sendable {
    var groupings = 0
    var projects = 0
    var sections = 0
    var tasks = 0
    var subtasks = 0
    var labels = 0
    var recurring = 0
    var completedSkipped = 0
}

/// One wording for the summary, the Import button, the progress line and the done line, so they always agree.
enum ImportWording {
    static func items(tasks: Int, subtasks: Int, capitalized: Bool = false) -> String {
        func part(_ n: Int, _ one: String, _ many: String) -> String { "\(n) " + (capitalized ? (n == 1 ? one : many).capitalized : (n == 1 ? one : many)) }
        if subtasks == 0 { return part(tasks, "task", "tasks") }
        if tasks == 0 { return part(subtasks, "subtask", "subtasks") }
        return part(tasks, "task", "tasks") + " and " + part(subtasks, "subtask", "subtasks")
    }
    /// The done line: "Added 11 tasks, 3 subtasks and 6 projects from Things."
    static func added(tasks: Int, subtasks: Int, projects: Int, from source: String) -> String {
        var parts = [(tasks, "task", "tasks"), (subtasks, "subtask", "subtasks"), (projects, "project", "projects")]
            .filter { $0.0 > 0 }.map { "\($0.0) " + ($0.0 == 1 ? $0.1 : $0.2) }
        if parts.isEmpty { parts = ["0 tasks"] }
        let list = parts.count == 1 ? parts[0] : parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
        return "Added \(list) from \(source)."
    }
}

struct ImportPreview: Equatable, Sendable {
    let source: ImportSource
    let counts: ImportCounts
    let rows: [ImportMappingRow]
    let warnings: [ImportWarning]
    /// Informational lines that are not problems ("Habits aren't imported.").
    let notes: [String]
    /// Tasks and subtasks left out because an earlier run already imported them.
    let alreadyImported: Int
    let summary: String
    var taskTotal: Int { counts.tasks + counts.subtasks }
    var needsALook: Int { warnings.count }
    var canImport: Bool { taskTotal + counts.projects + counts.groupings + counts.sections + counts.labels > 0 }
    /// The button: counts what the summary calls tasks and names the subtasks that come with them.
    var importTitle: String { "Import " + ImportWording.items(tasks: counts.tasks, subtasks: counts.subtasks, capitalized: true) }
    var alreadyImportedLine: String? { alreadyImported > 0 ? "\(alreadyImported) already imported" : nil }
}

/// The complete mapped result for one source. Parents come before children in every array.
struct ImportPlan: Equatable, Sendable {
    var source: ImportSource
    var projects: [ImportProject] = []
    var sections: [ImportSection] = []
    var labels: [ImportLabel] = []
    var tasks: [ImportTask] = []
    var warnings: [ImportWarning] = []
    var notes: [String] = []
    var completedSkipped = 0
    /// What the source calls its grouping container ("area", "folder"); nil when it has none.
    var groupingNoun: String?

    var allKeys: Set<ImportSourceKey> {
        Set(projects.map(\.key) + sections.map(\.key) + labels.map(\.key) + tasks.map(\.key))
    }

    /// The plan without anything an earlier run already brought in. Items that stay still refer to skipped parents
    /// by key; the platform resolves those keys through its import map.
    func removingImported(_ imported: Set<ImportSourceKey>) -> ImportPlan {
        guard !imported.isEmpty else { return self }
        var plan = self
        plan.projects = projects.filter { !imported.contains($0.key) }
        plan.sections = sections.filter { !imported.contains($0.key) }
        plan.labels = labels.filter { !imported.contains($0.key) }
        plan.tasks = tasks.filter { !imported.contains($0.key) }
        plan.warnings = warnings.filter { $0.key.map { !imported.contains($0) } ?? true }
        return plan
    }

    func preview(alreadyImported imported: Set<ImportSourceKey> = []) -> ImportPreview {
        let fresh = removingImported(imported)
        var counts = ImportCounts()
        counts.groupings = fresh.projects.filter(\.isGrouping).count
        counts.projects = fresh.projects.count - counts.groupings
        counts.sections = fresh.sections.count
        counts.labels = fresh.labels.filter { $0.mapping != nil }.count
        counts.tasks = fresh.tasks.filter { !$0.isSubtask }.count
        counts.subtasks = fresh.tasks.filter(\.isSubtask).count
        counts.recurring = fresh.tasks.filter(\.isRecurring).count
        counts.completedSkipped = completedSkipped
        var order: [ImportMapping] = [], totals: [ImportMapping: Int] = [:]
        func add(_ mapping: ImportMapping) {
            if totals[mapping] == nil { order.append(mapping) }
            totals[mapping, default: 0] += 1
        }
        fresh.projects.forEach { add($0.mapping) }
        fresh.sections.forEach { add($0.mapping) }
        fresh.tasks.forEach { task in task.mappings.forEach(add) }
        fresh.labels.compactMap(\.mapping).forEach(add)
        let rows = order.map { ImportMappingRow(from: $0.from, to: $0.to, count: totals[$0] ?? 0) }
        let skipped = tasks.filter { imported.contains($0.key) }.count
        func part(_ n: Int, _ one: String, _ many: String) -> String? { n > 0 ? "\(n) " + (n == 1 ? one : many) : nil }
        var pieces = [part(counts.tasks, "task", "tasks"), part(counts.subtasks, "subtask", "subtasks")]
        if let noun = groupingNoun { pieces.append(part(counts.groupings, noun, noun + "s")) }
        pieces += [part(counts.projects, "project", "projects"), part(counts.labels, "tag", "tags")]
        pieces.append(part(fresh.warnings.count, "needs a look", "need a look"))
        let summary = pieces.compactMap { $0 }.joined(separator: " \u{00B7} ")
        return ImportPreview(source: source, counts: counts, rows: rows, warnings: fresh.warnings, notes: notes,
                             alreadyImported: skipped, summary: summary.isEmpty ? "Nothing new to import" : summary)
    }
}

// MARK: - Building

/// Accumulates a plan while a mapper walks its source. Labels are shared case-insensitively.
struct ImportPlanBuilder {
    private(set) var plan: ImportPlan
    private var labelNames: [String: String] = [:]
    init(source: ImportSource, groupingNoun: String? = nil) {
        plan = ImportPlan(source: source)
        plan.groupingNoun = groupingNoun
    }
    mutating func warn(_ key: ImportSourceKey?, _ title: String, _ message: String) {
        plan.warnings.append(ImportWarning(key: key, itemTitle: title, message: message))
    }
    mutating func note(_ text: String) { if !plan.notes.contains(text) { plan.notes.append(text) } }
    mutating func skipCompleted() { plan.completedSkipped += 1 }
    mutating func add(_ project: ImportProject) { plan.projects.append(project) }
    mutating func add(_ section: ImportSection) { plan.sections.append(section) }
    mutating func add(_ task: ImportTask) { plan.tasks.append(task) }
    /// Registers a label once and returns the spelling to use on tasks.
    @discardableResult
    mutating func label(_ raw: String, mapping: ImportMapping?) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let folded = name.lowercased()
        if let existing = labelNames[folded] { return existing }
        labelNames[folded] = name
        plan.labels.append(ImportLabel(key: ImportSourceKey(plan.source, .label, folded), name: name, mapping: mapping))
        return name
    }
    func build() -> ImportPlan { plan }
}

enum ImportText {
    /// A stable id for items without one. `Hasher` is seeded per launch, so this is FNV-1a.
    static func stableID(_ parts: [String]) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in parts.joined(separator: "\u{1F}").utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return String(hash, radix: 16)
    }
    static func unique(_ values: [String]) -> [String] { var seen = Set<String>(); return values.filter { seen.insert($0).inserted } }
    static func trimmed(_ value: String?) -> String { (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    /// Appends a paragraph to notes without disturbing what is already there.
    static func appending(_ line: String, to notes: String) -> String {
        let line = trimmed(line)
        guard !line.isEmpty else { return notes }
        return notes.isEmpty ? line : notes + "\n\n" + line
    }
    static func validDay(_ value: String?) -> String? {
        guard let value, value.count >= 10, Dates.parse(value) != nil else { return nil }
        return String(value.prefix(10))
    }
    static func validTime(_ value: String?) -> String? {
        guard let value, value.count >= 5 else { return nil }
        let parts = value.prefix(5).split(separator: ":")
        guard parts.count == 2, parts[0].count == 2, parts[1].count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0...23).contains(h), (0...59).contains(m) else { return nil }
        return String(value.prefix(5))
    }
    static func days(from start: String, to end: String) -> Int? {
        guard let a = Dates.parse(start), let b = Dates.parse(end) else { return nil }
        return Calendar(identifier: .gregorian).dateComponents([.day], from: a, to: b).day
    }
    static func color(_ hex: String?) -> String? {
        var text = trimmed(hex)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6 || text.count == 8, text.allSatisfy(\.isHexDigit) else { return nil }
        return "#" + text.prefix(6).uppercased()
    }
}

// MARK: - Recurrence shared by the three sources

struct ImportWeekday: Equatable, Sendable {
    /// 0 = Sunday ... 6 = Saturday, as `Recurrence.weekdays`.
    var weekday: Int
    /// 1...5 or -1 for "the first ... the last"; nil for every such weekday.
    var ordinal: Int?
    init(_ weekday: Int, ordinal: Int? = nil) { self.weekday = weekday; self.ordinal = ordinal }
}

/// A repeat rule in source-neutral terms. `pattern()` either returns an exact Taskfold rule or says why not.
struct ImportRecurrenceRule: Equatable, Sendable {
    enum Frequency: String, Sendable { case daily, weekly, monthly, yearly }
    var frequency: Frequency
    var interval = 1
    var weekdays: [ImportWeekday] = []
    var monthDays: [Int] = []
    var months: [Int] = []
    var setPosition: Int?
    var endDay: String?
    var count: Int?
    var fromCompletion = false
    /// The task's own due day, used when the rule leaves the day of the month or year open.
    var anchorDay: String?

    enum Result: Equatable, Sendable {
        case exact(JSON)
        case lossy(reason: String)
    }

    func pattern() -> Result {
        guard (1...10000).contains(interval) else { return .lossy(reason: "the interval is out of range") }
        var p: [String: JSON] = ["interval": .number(Double(interval))]
        let sunday0 = weekdays.map(\.weekday)
        guard sunday0.allSatisfy({ (0...6).contains($0) }) else { return .lossy(reason: "it names a day Taskfold doesn't know") }
        let anchor = anchorDay.flatMap { Dates.parse($0) }
        let parts = anchor.map { Calendar(identifier: .gregorian).dateComponents([.month, .day], from: $0) }
        switch frequency {
        case .daily:
            // "Every weekday" is the one daily rule with weekdays that has an exact weekly form.
            if weekdays.isEmpty, monthDays.isEmpty, months.isEmpty, setPosition == nil { p["type"] = .string("daily") }
            else if interval == 1, Set(sunday0) == [1, 2, 3, 4, 5], weekdays.allSatisfy({ $0.ordinal == nil }), monthDays.isEmpty, months.isEmpty, setPosition == nil {
                p["type"] = .string("weekly"); p["daysOfWeek"] = .array([1, 2, 3, 4, 5].map { .number(Double($0)) })
            } else { return .lossy(reason: "it repeats daily on only some days") }
        case .weekly:
            guard monthDays.isEmpty, months.isEmpty, setPosition == nil, weekdays.allSatisfy({ $0.ordinal == nil }) else { return .lossy(reason: "it combines weeks with positions or month days") }
            p["type"] = .string("weekly")
            let days = Array(Set(sunday0)).sorted()
            if !days.isEmpty { p["daysOfWeek"] = .array(days.map { .number(Double($0)) }) }
        case .monthly:
            guard months.isEmpty else { return .lossy(reason: "it names months inside a monthly rule") }
            p["type"] = .string("monthly")
            if !monthDays.isEmpty {
                guard weekdays.isEmpty, setPosition == nil else { return .lossy(reason: "it mixes month days with weekdays") }
                guard monthDays.allSatisfy({ (1...31).contains($0) }) else { return .lossy(reason: "it repeats on the last days of the month") }
                let days = Array(Set(monthDays)).sorted()
                if days.count == 1 { p["dayOfMonth"] = .number(Double(days[0])) } else { p["daysOfMonth"] = .array(days.map { .number(Double($0)) }) }
            } else if !weekdays.isEmpty {
                guard weekdays.count == 1, let day = weekdays.first else { return .lossy(reason: "it repeats on several weekdays of the month") }
                let ordinal = day.ordinal ?? setPosition
                guard let ordinal, [-1, 1, 2, 3, 4, 5].contains(ordinal) else { return .lossy(reason: "it repeats on every such weekday of the month") }
                p["weekday"] = .number(Double(day.weekday)); p["weekdayOrdinal"] = .number(Double(ordinal))
            } else if setPosition != nil {
                return .lossy(reason: "it uses a position rule")
            } else if let day = parts?.day { p["dayOfMonth"] = .number(Double(day)) }
        case .yearly:
            guard weekdays.isEmpty, setPosition == nil else { return .lossy(reason: "it repeats yearly on a weekday") }
            guard months.count <= 1, monthDays.count <= 1 else { return .lossy(reason: "it repeats on several months or days of the year") }
            p["type"] = .string("yearly")
            guard let month = months.first ?? parts?.month, let day = monthDays.first ?? parts?.day, (1...12).contains(month), (1...31).contains(day) else { return .lossy(reason: "the day of the year is unknown") }
            p["monthOfYear"] = .number(Double(month)); p["dayOfMonth"] = .number(Double(day))
        }
        if let endDay { guard let day = ImportText.validDay(endDay) else { return .lossy(reason: "its end date can't be read") }; p["endDate"] = .string(day) }
        if let count { guard count >= 1 else { return .lossy(reason: "its count is invalid") }; p["count"] = .number(Double(count)) }
        if fromCompletion { p["fromCompletion"] = .bool(true) }
        guard Recurrence.valid(Record(p)) else { return .lossy(reason: "Taskfold can't express it") }
        return .exact(.object(p))
    }
}

extension ImportPlanBuilder {
    /// Applies `rule` to `task`: an exact rule becomes the recurrence; anything else leaves the task one-off, puts the
    /// rule text in the notes and adds one "needs a look" sentence. Never drops a rule silently.
    mutating func applyRecurrence(_ rule: ImportRecurrenceRule?, text: String, to task: inout ImportTask) {
        guard var rule else {
            if !ImportText.trimmed(text).isEmpty { recordLossy(&task, text: text, reason: "its repeat rule can't be read") }
            return
        }
        if rule.anchorDay == nil { rule.anchorDay = task.dueDate }
        switch rule.pattern() {
        case .exact(let pattern): task.recurrence = pattern; task.mappings.append(ImportMapping("Repeating", "Recurrence"))
        case .lossy(let reason): recordLossy(&task, text: text, reason: reason)
        }
    }
    private mutating func recordLossy(_ task: inout ImportTask, text: String, reason: String) {
        let rule = ImportText.trimmed(text)
        task.notes = ImportText.appending("Repeats: " + (rule.isEmpty ? "(rule not readable)" : rule), to: task.notes)
        warn(task.key, task.title, "Taskfold can't repeat this exactly (\(reason)), so it is a single task and the rule is in its notes.")
    }
}
