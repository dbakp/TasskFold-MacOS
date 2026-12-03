import Foundation

// Taskfold for AI agents (MCP), shared Core logic (Phase 11.5).
//
// Pure value types and functions only: no UI, no socket, no Keychain, no Workspace calls.
// The platform layer owns the per-connection secret (Keychain, referenced by
// `AgentConnection.secretReference`), the helper executable and the mutations themselves.
// This file decides what a connection may do, what a guard says, what the activity log
// shows, and how a change is undone.

// MARK: - Connection

enum AgentKind: String, Codable, CaseIterable, Sendable {
    case claudeDesktop, claudeCode, other

    var title: String {
        switch self {
        case .claudeDesktop: return "Claude Desktop"
        case .claudeCode: return "Claude Code"
        case .other: return "Other MCP app"
        }
    }
}

/// Which projects a connection may see and touch. `AgentProjectLimit.inboxID` stands for the Inbox.
enum AgentProjectLimit: Codable, Equatable, Sendable {
    case all
    case only(Set<String>)

    static let inboxID = "inbox"

    func allows(projectID: String?) -> Bool {
        switch self {
        case .all: return true
        case .only(let ids): return ids.contains(projectID ?? Self.inboxID)
        }
    }
}

struct AgentConnection: Codable, Equatable, Identifiable, Sendable {
    /// Scopes an agent can ever hold. Delete is never offered to agents.
    static let grantableScopes: [AutomationScope] = AutomationScope.allCases.filter { $0 != .delete }
    /// New connections start with Read and Add; Change and Complete are opt-in.
    static let defaultScopes: Set<AutomationScope> = [.read, .create]
    static let autoPauseDays = 30

    /// Pairing code such as "7Q4-K2M". Not a secret: the secret lives in the Keychain.
    let id: String
    var displayName: String
    var kind: AgentKind
    var scopes: Set<AutomationScope> { didSet { scopes.subtract([.delete]) } }
    var projectLimit: AgentProjectLimit
    var includeNotes: Bool
    var includeShared: Bool
    let createdAt: Date
    var lastUsedAt: Date?
    var paused: Bool

    /// Name of the Keychain item the platform layer keeps this connection's secret under.
    var secretReference: String { "taskfold.agent." + id }

    /// "Claude" for a Claude connection, otherwise the first word of the name (12 characters at most).
    var shortName: String {
        if kind == .claudeDesktop || kind == .claudeCode { return "Claude" }
        let word = displayName.split(separator: " ").first.map(String.init) ?? kind.title
        return String(word.prefix(12))
    }

    init(id: String, displayName: String, kind: AgentKind, scopes: Set<AutomationScope> = AgentConnection.defaultScopes,
         projectLimit: AgentProjectLimit = .all, includeNotes: Bool = false, includeShared: Bool = false,
         createdAt: Date, lastUsedAt: Date? = nil, paused: Bool = false) {
        self.id = id
        self.displayName = Self.cleanName(displayName, kind: kind)
        self.kind = kind
        self.scopes = scopes.subtracting([.delete])
        self.projectLimit = projectLimit
        self.includeNotes = includeNotes
        self.includeShared = includeShared
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.paused = paused
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), displayName: try c.decode(String.self, forKey: .displayName),
                  kind: try c.decode(AgentKind.self, forKey: .kind), scopes: try c.decode(Set<AutomationScope>.self, forKey: .scopes),
                  projectLimit: try c.decode(AgentProjectLimit.self, forKey: .projectLimit),
                  includeNotes: try c.decodeIfPresent(Bool.self, forKey: .includeNotes) ?? false,
                  includeShared: try c.decodeIfPresent(Bool.self, forKey: .includeShared) ?? false,
                  createdAt: try c.decode(Date.self, forKey: .createdAt), lastUsedAt: try c.decodeIfPresent(Date.self, forKey: .lastUsedAt),
                  paused: try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false)
    }

    private enum CodingKeys: String, CodingKey { case id, displayName, kind, scopes, projectLimit, includeNotes, includeShared, createdAt, lastUsedAt, paused }

    private static func cleanName(_ name: String, kind: AgentKind) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? kind.title : String(trimmed.prefix(80))
    }

    /// A new connection with a generated pairing code and the default scopes.
    static func new(name: String, kind: AgentKind, now: Date, using generator: inout some RandomNumberGenerator) -> AgentConnection {
        AgentConnection(id: makePairingCode(using: &generator), displayName: name, kind: kind, createdAt: now)
    }

    // MARK: Pairing code

    /// No 0, O, 1, I or L, so a code read aloud or copied by eye stays unambiguous.
    static let pairingAlphabet = Array("23456789ABCDEFGHJKMNPQRSTUVWXYZ")

    static func makePairingCode(using generator: inout some RandomNumberGenerator) -> String {
        func chunk(_ g: inout some RandomNumberGenerator) -> String {
            String((0..<3).map { _ in pairingAlphabet.randomElement(using: &g)! })
        }
        return chunk(&generator) + "-" + chunk(&generator)
    }

    /// "7q4k2m" and " 7q4-k2m " both become "7Q4-K2M"; nil when the text is not a code.
    static func normalizedPairingCode(_ text: String) -> String? {
        let letters = text.uppercased().filter { $0 != "-" && !$0.isWhitespace }
        guard letters.count == 6, letters.allSatisfy({ pairingAlphabet.contains($0) }) else { return nil }
        return String(letters.prefix(3)) + "-" + String(letters.suffix(3))
    }

    // MARK: Pausing

    /// Pauses itself after 30 unused days (a connection never used counts from creation).
    func shouldAutoPause(now: Date) -> Bool {
        guard !paused else { return false }
        return now.timeIntervalSince(lastUsedAt ?? createdAt) >= Double(Self.autoPauseDays) * 86_400
    }

    mutating func applyAutoPause(now: Date) {
        if shouldAutoPause(now: now) { paused = true }
    }

    mutating func resume(now: Date) {
        paused = false
        lastUsedAt = now
    }

    mutating func markUsed(at now: Date) { lastUsedAt = now }
}

// MARK: - Settings

struct AgentSettings: Codable, Equatable, Sendable {
    /// "Let AI agents use Taskfold on this Mac". Off means every call is denied.
    var mainSwitch: Bool = false
    /// "Ask me before an agent changes more than [10] tasks".
    var bulkThreshold: Int = 10
    /// "Show ‘added by’ on tasks for [24 hours]".
    var attributionHours: Int = 24
    /// "Activity log · Keep [30] days".
    var retentionDays: Int = 30
}

// MARK: - Tools and authorisation

enum AgentTool: String, CaseIterable, Codable, Sendable {
    case listTasks = "list_tasks", getTask = "get_task", listProjects = "list_projects", addTasks = "add_tasks"
    case updateTask = "update_task", completeTask = "complete_task", reopenTask = "reopen_task"
    case getDay = "get_day", proposeSchedule = "propose_schedule"

    var requiredScope: AutomationScope {
        switch self {
        case .listTasks, .getTask, .listProjects, .getDay, .proposeSchedule: return .read
        case .addTasks: return .create
        case .updateTask: return .update
        case .completeTask, .reopenTask: return .complete
        }
    }

    var isWrite: Bool { requiredScope != .read }
    static let maxAddPerCall = 25
}

/// A project (and optionally a task) a call touches. `projectID` nil means the Inbox.
struct AgentTarget: Equatable, Sendable {
    var projectID: String?
    var isShared: Bool
    var taskID: String?
    init(projectID: String? = nil, isShared: Bool = false, taskID: String? = nil) {
        self.projectID = projectID; self.isShared = isShared; self.taskID = taskID
    }
}

enum AgentDenial: Equatable, Sendable {
    case mainSwitchOff
    case paused
    case scopeMissing(AutomationScope)
    case deleteUnavailable
    case projectOutsideLimit
    case sharedProjectExcluded
    case nothingToAdd
    case tooManyToAdd(max: Int)

    /// Text the helper returns to the agent as the MCP error.
    var message: String {
        switch self {
        case .mainSwitchOff: return "AI agents are turned off in Taskfold Settings ▸ Agents."
        case .paused: return "This connection is paused in Taskfold Settings ▸ Agents."
        case .scopeMissing(let scope): return "This connection isn’t allowed to \(scope.agentVerb). Change it in Taskfold Settings ▸ Agents."
        case .deleteUnavailable: return "Not available to agents."
        case .projectOutsideLimit: return "That project is outside this connection’s project limit."
        case .sharedProjectExcluded: return "Shared projects are excluded for this connection."
        case .nothingToAdd: return "Nothing to add."
        case .tooManyToAdd(let max): return "Add at most \(max) tasks per call."
        }
    }
}

extension AutomationScope {
    fileprivate var agentVerb: String {
        switch self {
        case .read: return "read tasks"
        case .create: return "add tasks"
        case .update: return "change tasks"
        case .complete: return "complete or reopen tasks"
        case .delete: return "delete tasks"
        }
    }
}

enum AgentDecision: Equatable, Sendable {
    case allowed
    case denied(AgentDenial)
    var isAllowed: Bool { self == .allowed }
}

/// A task as an agent may see it. The platform layer builds these from the store.
struct AgentTaskSnapshot: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var title: String
    var notes: String?
    /// nil means the Inbox.
    var projectID: String?
    var isShared: Bool
    var due: Date?
    var priority: Int?
    var isDone: Bool

    init(id: String, title: String, notes: String? = nil, projectID: String? = nil, isShared: Bool = false,
         due: Date? = nil, priority: Int? = nil, isDone: Bool = false) {
        self.id = id; self.title = title; self.notes = notes; self.projectID = projectID; self.isShared = isShared
        self.due = due; self.priority = priority; self.isDone = isDone
    }

    var target: AgentTarget { AgentTarget(projectID: projectID, isShared: isShared, taskID: id) }

    /// The fields an undo can restore, as text so before and after compare exactly.
    var fieldValues: [String: String] {
        [AgentField.title.rawValue: title, AgentField.notes.rawValue: notes ?? "",
         AgentField.due.rawValue: due.map { AgentField.format($0) } ?? "", AgentField.priority.rawValue: priority.map(String.init) ?? "",
         AgentField.project.rawValue: projectID ?? AgentProjectLimit.inboxID, AgentField.done.rawValue: isDone ? "1" : "0"]
    }
}

struct AgentProjectInfo: Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var isShared: Bool
    init(id: String, name: String, isShared: Bool = false) { self.id = id; self.name = name; self.isShared = isShared }
}

enum AgentAccess {
    /// Whether `connection` may run `tool` against `targets`.
    /// For `add_tasks`, `targets` are the destination projects and `itemCount` is the number of tasks to add.
    static func check(_ connection: AgentConnection, tool: AgentTool, targets: [AgentTarget] = [], itemCount: Int? = nil,
                      settings: AgentSettings) -> AgentDecision {
        guard settings.mainSwitch else { return .denied(.mainSwitchOff) }
        guard !connection.paused else { return .denied(.paused) }
        guard connection.scopes.contains(tool.requiredScope), tool.requiredScope != .delete else {
            return .denied(.scopeMissing(tool.requiredScope))
        }
        if tool == .addTasks {
            let count = itemCount ?? max(targets.count, 1)
            if count < 1 { return .denied(.nothingToAdd) }
            if count > AgentTool.maxAddPerCall { return .denied(.tooManyToAdd(max: AgentTool.maxAddPerCall)) }
        }
        for target in targets {
            if target.isShared && !connection.includeShared { return .denied(.sharedProjectExcluded) }
            if !connection.projectLimit.allows(projectID: target.projectID) { return .denied(.projectOutsideLimit) }
        }
        return .allowed
    }

    /// Tasks a connection may read: out-of-limit and shared tasks (unless allowed) are removed, notes are stripped unless allowed.
    static func redact(_ tasks: [AgentTaskSnapshot], for connection: AgentConnection) -> [AgentTaskSnapshot] {
        tasks.compactMap { redact($0, for: connection) }
    }

    static func redact(_ task: AgentTaskSnapshot, for connection: AgentConnection) -> AgentTaskSnapshot? {
        if task.isShared && !connection.includeShared { return nil }
        guard connection.projectLimit.allows(projectID: task.projectID) else { return nil }
        var copy = task
        if !connection.includeNotes { copy.notes = nil }
        return copy
    }

    static func visibleProjects(_ projects: [AgentProjectInfo], for connection: AgentConnection) -> [AgentProjectInfo] {
        projects.filter { ($0.isShared ? connection.includeShared : true) && connection.projectLimit.allows(projectID: $0.id) }
    }
}

// MARK: - Guards

enum AgentGate: Equatable, Sendable {
    case proceed
    case needsConfirmation(count: Int)
}

enum AgentGuards {
    /// A request that would change more than `threshold` tasks pauses on an in-app prompt.
    static func bulkGate(changing count: Int, threshold: Int = 10) -> AgentGate {
        count > max(threshold, 1) ? .needsConfirmation(count: count) : .proceed
    }
}

/// Token bucket: 60 writes a minute per connection, refilled continuously, so a burst of 60 is fine and the 61st waits.
struct AgentRateLimiter: Equatable, Sendable {
    enum Result: Equatable, Sendable {
        case allowed
        case limited(retryAfter: TimeInterval)
    }

    let capacity: Double
    let writesPerMinute: Double
    private(set) var tokens: Double
    private(set) var updatedAt: Date?

    init(writesPerMinute: Int = 60) {
        let rate = Double(max(writesPerMinute, 1))
        self.capacity = rate; self.writesPerMinute = rate; self.tokens = rate
    }

    /// Spends `count` writes at `now`, all or nothing.
    mutating func consume(_ count: Int = 1, at now: Date) -> Result {
        refill(at: now)
        let need = Double(max(count, 0))
        guard need <= capacity else { return .limited(retryAfter: .infinity) }
        if tokens + 1e-9 >= need {
            tokens = max(tokens - need, 0)
            return .allowed
        }
        return .limited(retryAfter: ((need - tokens) / (writesPerMinute / 60)).rounded(.up))
    }

    private mutating func refill(at now: Date) {
        if let last = updatedAt {
            let elapsed = max(now.timeIntervalSince(last), 0)
            tokens = min(capacity, tokens + elapsed * writesPerMinute / 60)
        }
        updatedAt = max(now, updatedAt ?? now)
    }
}

/// One limiter per connection id.
struct AgentRateLimits: Sendable {
    private var limiters: [String: AgentRateLimiter] = [:]
    var writesPerMinute = 60
    init() {}
    mutating func consume(_ count: Int = 1, connectionID: String, at now: Date) -> AgentRateLimiter.Result {
        var limiter = limiters[connectionID] ?? AgentRateLimiter(writesPerMinute: writesPerMinute)
        let result = limiter.consume(count, at: now)
        limiters[connectionID] = limiter
        return result
    }
}

// MARK: - Activity log

/// Task fields an agent can change and Undo can restore.
enum AgentField: String, Codable, CaseIterable, Sendable {
    case title, notes, due, priority, project, done

    /// Dates are compared as whole seconds in UTC.
    static func format(_ date: Date) -> String { String(Int(date.timeIntervalSince1970.rounded())) }
}

enum AgentActivityKind: String, Codable, Sendable {
    case read, added, changed, completed, reopened
    var isChange: Bool { self != .read }
}

struct AgentActivityEntry: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var connectionID: String
    /// Short name at the time of the call ("Claude"), kept so the log reads right after a connection is removed.
    var connectionName: String
    var time: Date
    var kind: AgentActivityKind
    var taskID: String?
    var taskTitle: String?
    /// Changed fields before and after (see `AgentTaskSnapshot.fieldValues`). Empty for reads.
    var before: [String: String]
    var after: [String: String]
    /// For reads: "Read 42 tasks in Today, Work and Writing".
    var summary: String?
    var undoneAt: Date?

    init(id: UUID = UUID(), connectionID: String, connectionName: String, time: Date, kind: AgentActivityKind,
         taskID: String? = nil, taskTitle: String? = nil, before: [String: String] = [:], after: [String: String] = [:],
         summary: String? = nil, undoneAt: Date? = nil) {
        self.id = id; self.connectionID = connectionID; self.connectionName = connectionName; self.time = time; self.kind = kind
        self.taskID = taskID; self.taskTitle = taskTitle; self.before = before; self.after = after; self.summary = summary; self.undoneAt = undoneAt
    }

    static func read(_ connection: AgentConnection, time: Date, taskCount: Int, places: [String]) -> AgentActivityEntry {
        AgentActivityEntry(connectionID: connection.id, connectionName: connection.shortName, time: time, kind: .read,
                           summary: AgentActivityLog.readSummary(count: taskCount, places: places))
    }

    static func added(_ connection: AgentConnection, time: Date, task: AgentTaskSnapshot) -> AgentActivityEntry {
        AgentActivityEntry(connectionID: connection.id, connectionName: connection.shortName, time: time, kind: .added,
                           taskID: task.id, taskTitle: task.title, after: task.fieldValues)
    }

    /// Records only the fields that actually differ.
    static func changed(_ connection: AgentConnection, time: Date, before: AgentTaskSnapshot, after: AgentTaskSnapshot) -> AgentActivityEntry {
        let old = before.fieldValues, new = after.fieldValues
        let diff = new.keys.filter { $0 != AgentField.done.rawValue && old[$0] != new[$0] }
        return AgentActivityEntry(connectionID: connection.id, connectionName: connection.shortName, time: time, kind: .changed,
                                  taskID: after.id, taskTitle: after.title,
                                  before: old.filter { diff.contains($0.key) }, after: new.filter { diff.contains($0.key) })
    }

    static func completed(_ connection: AgentConnection, time: Date, task: AgentTaskSnapshot) -> AgentActivityEntry {
        AgentActivityEntry(connectionID: connection.id, connectionName: connection.shortName, time: time, kind: .completed,
                           taskID: task.id, taskTitle: task.title, before: [AgentField.done.rawValue: "0"], after: [AgentField.done.rawValue: "1"])
    }

    static func reopened(_ connection: AgentConnection, time: Date, task: AgentTaskSnapshot) -> AgentActivityEntry {
        AgentActivityEntry(connectionID: connection.id, connectionName: connection.shortName, time: time, kind: .reopened,
                           taskID: task.id, taskTitle: task.title, before: [AgentField.done.rawValue: "1"], after: [AgentField.done.rawValue: "0"])
    }
}

/// A burst of calls from one connection with gaps under two minutes.
struct AgentSession: Equatable, Identifiable, Sendable {
    var connectionID: String
    /// Oldest first.
    var entries: [AgentActivityEntry]
    var id: String { connectionID + "@" + String(Int(start.timeIntervalSince1970)) }
    var start: Date { entries.first?.time ?? .distantPast }
    var end: Date { entries.last?.time ?? .distantPast }
    var connectionName: String { entries.last?.connectionName ?? "" }
    var changes: [AgentActivityEntry] { entries.filter { $0.kind.isChange } }
    var changeCount: Int { changes.count }
    /// One quiet line per session, e.g. "Read 42 tasks in Today, Work and Writing".
    var readSummaries: [String] { entries.compactMap { $0.kind == .read ? $0.summary : nil } }
}

struct AgentActivityLog: Codable, Equatable, Sendable {
    static let sessionGap: TimeInterval = 120

    var entries: [AgentActivityEntry] = []

    init(entries: [AgentActivityEntry] = []) { self.entries = entries }

    mutating func append(_ entry: AgentActivityEntry) { entries.append(entry) }

    /// Drops entries older than `days` (an entry exactly `days` old is kept).
    func pruned(now: Date, days: Int = 30) -> AgentActivityLog {
        let cutoff = now.addingTimeInterval(-Double(max(days, 0)) * 86_400)
        return AgentActivityLog(entries: entries.filter { $0.time >= cutoff })
    }

    /// Sessions per connection, newest first. A gap of two minutes or more starts a new session.
    func sessions(gap: TimeInterval = AgentActivityLog.sessionGap) -> [AgentSession] {
        var result: [AgentSession] = []
        for (connectionID, group) in Dictionary(grouping: entries, by: \.connectionID) {
            var current: [AgentActivityEntry] = []
            for entry in group.sorted(by: { $0.time < $1.time }) {
                if let last = current.last, entry.time.timeIntervalSince(last.time) >= gap {
                    result.append(AgentSession(connectionID: connectionID, entries: current)); current = []
                }
                current.append(entry)
            }
            if !current.isEmpty { result.append(AgentSession(connectionID: connectionID, entries: current)) }
        }
        return result.sorted { ($0.end, $0.id) > ($1.end, $1.id) }
    }

    /// "Read 42 tasks in Today, Work and Writing".
    static func readSummary(count: Int, places: [String]) -> String {
        let noun = count == 1 ? "task" : "tasks"
        let names = places.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let list: String
        switch names.count {
        case 0: return "Read \(count) \(noun)"
        case 1: list = names[0]
        default: list = names.dropLast().joined(separator: ", ") + " and " + names.last!
        }
        return "Read \(count) \(noun) in \(list)"
    }
}

// MARK: - Undo

/// The compensating mutation for a log entry. The platform layer applies it through the normal mutation path.
enum AgentUndoAction: Equatable, Sendable {
    /// The one delete agents ever cause: removing a task the agent itself created.
    case deleteCreatedTask(taskID: String)
    case restoreFields(taskID: String, values: [String: String])
    case reopen(taskID: String)
    case complete(taskID: String)
}

enum AgentUndoPlan: Equatable, Sendable {
    case available(AgentUndoAction)
    /// The task was changed after the agent's change (by anyone), so Undo is disabled and the row says "Changed since".
    case changedSince
    case taskGone
    case alreadyUndone
    case notUndoable
}

enum AgentUndo {
    /// `current` is the task as it is now (nil when it no longer exists).
    static func plan(for entry: AgentActivityEntry, current: AgentTaskSnapshot?) -> AgentUndoPlan {
        guard entry.kind != .read, let taskID = entry.taskID else { return .notUndoable }
        if entry.undoneAt != nil { return .alreadyUndone }
        guard let current else { return .taskGone }
        if changedSince(entry, current: current) { return .changedSince }
        switch entry.kind {
        case .added: return .available(.deleteCreatedTask(taskID: taskID))
        case .changed: return .available(.restoreFields(taskID: taskID, values: entry.before))
        case .completed: return .available(.reopen(taskID: taskID))
        case .reopened: return .available(.complete(taskID: taskID))
        case .read: return .notUndoable
        }
    }

    /// True when any field the entry wrote no longer holds the value the agent left.
    static func changedSince(_ entry: AgentActivityEntry, current: AgentTaskSnapshot) -> Bool {
        let now = current.fieldValues
        return entry.after.contains { now[$0.key] != $0.value }
    }

    /// "Undo All" for a session: newest first, so later changes unwind before earlier ones.
    static func planAll(for session: AgentSession, current: [String: AgentTaskSnapshot]) -> [(entry: AgentActivityEntry, plan: AgentUndoPlan)] {
        session.changes.reversed().map { ($0, plan(for: $0, current: $0.taskID.flatMap { current[$0] })) }
    }
}

// MARK: - Attribution

struct AgentAttribution: Equatable, Sendable {
    var connectionID: String
    var shortName: String
    var kind: AgentActivityKind
    var time: Date
}

extension AgentActivityLog {
    /// Tasks that show "added/changed by ‹short name›" in a row: the latest agent write within the window (24 h by default).
    func attributions(now: Date, windowHours: Int = 24) -> [String: AgentAttribution] {
        let window = Double(max(windowHours, 0)) * 3_600
        var result: [String: AgentAttribution] = [:]
        for entry in entries.sorted(by: { $0.time < $1.time }) where entry.kind.isChange && entry.undoneAt == nil {
            guard let taskID = entry.taskID, now.timeIntervalSince(entry.time) <= window else { continue }
            result[taskID] = AgentAttribution(connectionID: entry.connectionID, shortName: entry.connectionName, kind: entry.kind, time: entry.time)
        }
        return result
    }

    /// "Added by Claude Desktop · 10:41" in the details popover: permanent while the entry exists.
    func addedBy(taskID: String) -> AgentActivityEntry? {
        entries.last { $0.kind == .added && $0.taskID == taskID }
    }
}
