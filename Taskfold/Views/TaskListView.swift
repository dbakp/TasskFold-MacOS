import SwiftUI
import AppKit

/// The content column: a system List with native multi-selection, keyboard navigation, context menus, and
/// day sections that accept drags. Everything the iOS TaskScreen did with sheets happens in the inspector.
/// Empty states ease in with a fade and a slight scale (0.96 to 1); Reduce Motion keeps only the fade.
struct EmptyStateAppear: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || reduceMotion ? 1 : Transitions.Scale.large)
            .onAppear { withAnimation(Motion.respecting(reduceMotion, Transitions.Ease.smoothOut(Transitions.Duration.medium))) { shown = true } }
    }
}

/// Reads whether one row is selected. With the read here rather than in the row, a click re-renders only the
/// rows whose selected state changed; every other row's content is reused.
struct RowSelectionReader<Content: View>: View {
    @Environment(Workspace.self) private var workspace
    let id: String
    @ViewBuilder let content: (Bool) -> Content
    var body: some View { content(workspace.selection.contains(id)) }
}

/// A list row whose content is built only when SwiftUI evaluates the row itself, not when it builds the list's
/// row values (which it does for every row of the list, shown or not). Row traits (tag, insets) stay outside.
struct LazyListRow<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

/// Runs an action when the selection changes without making the enclosing list body depend on the selection.
struct SelectionChangeWatcher: View {
    @Environment(Workspace.self) private var workspace
    let action: () -> Void
    var body: some View { Color.clear.onChange(of: workspace.selection) { _, _ in action() } }
}

/// Holds a list's AppKit row context across body passes.
final class AppKitContextBox { var context: AppKitRowContext? }

/// The ids shown on the previous render, so a lingering row can be put back where it was.
final class RowOrderMemory {
    var ids: [String] = []
    /// The order before the last change. A check made from AppKit (the AppKit rows) can draw once between the commit
    /// and the start of the linger, which drops the row from `ids`; the row is then found here.
    var previous: [String] = []
    func update(_ new: [String]) { guard new != ids else { return }; previous = ids; ids = new }
    func order(containing id: String) -> [String]? { ids.contains(id) ? ids : previous.contains(id) ? previous : nil }
}

/// Rows, groups and ids derived from the store, kept only while one body evaluation runs. The body reads each of
/// them several times (and several derive from the others); outside a body pass every read computes afresh.
final class ListDerivedCache {
    private var values: [String: Any] = [:]
    private var depth = 0
    func begin() { if depth == 0 { values.removeAll(keepingCapacity: true) }; depth += 1 }
    func end() { depth -= 1; if depth == 0 { values.removeAll(keepingCapacity: true) } }
    func value<T>(_ key: String, _ make: () -> T) -> T {
        guard depth > 0 else { return make() }
        if let cached = values[key] as? T { return cached }
        let made = make(); values[key] = made; return made
    }
}

struct TaskListView: View {
    @Environment(Store.self) private var store
    @State private var ringBusy = CalendarBusyStore.shared
    @State private var hoursSettings = false
    /// Today's folding rows fly to their own ring segment (round 3).
    @State private var flight = FoldFlight()
    @Environment(\.openPinnedNotes) private var openPinnedNotes
    @Environment(\.openFocusSession) private var openFocusSession
    @Environment(\.openProjectPulse) private var openProjectPulse
    @Environment(\.startInboxReview) private var startInboxReview
    @Environment(Workspace.self) private var workspace
    @Environment(TaskPrintCommand.self) private var printCommand
    @Environment(ListToolbarCommands.self) private var toolbarCommands
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let scope: TaskScope
    let preferenceKey: String
    /// The starter project keeps finished tasks in place, so the list keeps teaching.
    private var showCompleted: Bool { get { isStarterProject || store.viewValue(scope, field: "include_completed", fallback: .bool(false)).flag } nonmutating set { store.setViewValue(scope, field: "include_completed", value: .bool(newValue)) } }
    private var priorityFilter: Int { get { store.viewValue(scope, field: "priority_filter", fallback: .number(0)).integer } nonmutating set { store.setViewValue(scope, field: "priority_filter", value: .number(Double(newValue))) } }
    private var sortBy: String { get { store.viewValue(scope, field: "sort_by", fallback: .string("manual")).text } nonmutating set { store.setViewValue(scope, field: "sort_by", value: .string(newValue)) } }
    /// Device-local, so the shared view-preference rows keep their schema.
    @AppStorage("showBlockedTasks.today") private var showBlockedToday = false
    @AppStorage("showBlockedTasks.upcoming") private var showBlockedUpcoming = false
    private var showBlockedBinding: Binding<Bool>? {
        switch scope { case .today: return $showBlockedToday; case .upcoming: return $showBlockedUpcoming; default: return nil }
    }
    private var overdueCollapsed: Bool { get { store.viewValue(scope, field: "overdue_collapsed", fallback: .bool(false)).flag } nonmutating set { store.setViewValue(scope, field: "overdue_collapsed", value: .bool(newValue)) } }
    private var quickAdd: String {
        get { workspace.quickAdd }
        nonmutating set { workspace.quickAdd = newValue }
    }
    @AppStorage("mac.collapsedProjectSections") private var collapsedSections = ""
    private var storedLayout: String { get { store.viewValue(scope, field: "layout", fallback: .string("list")).text } nonmutating set { store.setViewValue(scope, field: "layout", value: .string(newValue)) } }
    /// What the scope shows now. A stored value the scope cannot show reads as List and is not rewritten.
    private var layoutMode: TaskLayout { TaskLayout.resolved(storedLayout, for: scope) }
    private var boardLayout: Bool { layoutMode == .board && !isSavedFilterScope }
    private var calendarLayout: Bool { layoutMode == .calendar }
    @State private var calendarMonth = Date()
    @State private var calendarDay = Dates.day(Date())
    @State private var captureDateOverride: Date?
    @State private var captureProjectOverride: String?
    @State private var multiLinePresented = false
    @State private var printReview: PrintReviewRequest?
    @State private var printOwner = UUID()
    @State private var printFailure: String?
    @State private var captureSection = ""
    @State private var nativeList = ListNativeHandle()
    @State private var rowSwipe = MacRowSwipeController()
    @State private var orderMemory = RowOrderMemory()
    @State private var derived = ListDerivedCache()
    @AppStorage("mac.rowGesture.leading") private var leadingGesture = "complete"
    @AppStorage("mac.rowGesture.trailing") private var trailingGesture = "tomorrow"
    @AppStorage("mac.rowGesture.fullSwipe") private var fullSwipe = false
    @Environment(\.layoutDirection) private var gestureLayoutDirection
    @State private var bulkDatePicker = false
    @State private var bulkDate = Date()
    @State private var projectEditor: Record?
    @State private var workflowCapture: WorkflowCaptureRequest?
    @State private var collaborationProject: Record?
    @State private var sectionsEditor = false
    @State private var filterEditor: Record?
    @State private var referenceChoices: [String: String] = [:]
    @State private var quickAddVisible = false
    @State private var declinedGroups = Set<String>()
    @State private var momentum = MomentumModel()
    @Environment(\.openInsights) private var openInsights
    @FocusState private var taskListFocused: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Compact or roomy rows; the AppKit rows key their heights on it.
    @AppStorage("mac.taskDensity") private var density = DS.Size.densityDefault
    /// AppKit-drawn rows (see `AppKitTaskList`) draw the list unless this holds another value ("list" for the SwiftUI List).
    @AppStorage(TaskListEngine.key) private var listEngine = TaskListEngine.appkit
    private var appkitEngine: Bool { listEngine == TaskListEngine.appkit }
    @State private var appkitFocusRequest = 0
    @State private var appkitBox = AppKitContextBox()

    init(scope: TaskScope, preferenceKey: String? = nil) {
        self.scope = scope
        self.preferenceKey = preferenceKey ?? scope.preferenceKey
    }

    private var dated: Bool { scope == .today || scope == .upcoming }
    private var projectID: String { if case .project(let id) = scope { return id }; return "" }
    private var overdueKey: String { "overdue:" + preferenceKey }
    /// Child rows: in a project or Inbox list that nests, a row whose parent is also in the list shows under that parent only.
    private var nestedChildIDs: Set<String> { derived.value("nestedChildIDs") { computedNestedChildIDs } }
    private var computedNestedChildIDs: Set<String> {
        guard workspace.nestedRowsList else { return [] }
        let present = Set(filtered.map { TaskTree.key($0.id) })
        return Set(filtered.filter { TaskTree.parentKey(of: $0).map(present.contains) == true && store.parent(of: $0.id) != nil }.map(\.id))
    }
    private func nestingRoots(_ rows: [Record]) -> [Record] {
        let hidden = nestedChildIDs
        return hidden.isEmpty ? rows : rows.filter { !hidden.contains($0.id) }
    }
    private var overdueTasks: [Record] { derived.value("overdueTasks") { computedOverdueTasks } }
    private var computedOverdueTasks: [Record] {
        if case .saved = scope { return [] }
        let today = Dates.day(Date()); var planningRead = TaskPlannedDayRead()
        let nestedChildren = nestedChildIDs
        return ordered(filtered.filter { task in
            guard !task.completed, !nestedChildren.contains(task.id) else { return false }
            let day = planningRead.day(task)
            return !day.isEmpty && day < today
        }, day: overdueKey)
    }
    private var regularTasks: [Record] { derived.value("regularTasks") { computedRegularTasks } }
    private var computedRegularTasks: [Record] {
        let overdueIDs = Set(overdueTasks.map(\.id))
        return filtered.filter { !overdueIDs.contains($0.id) }
    }
    private var layout: Animation? { Motion.respecting(reduceMotion, Motion.layout) }
    private var title: String {
        switch scope {
        case .project(let id): return store.record("projects", id: id)?.name ?? "Project"
        case .label(let id): return store.record("labels", id: id)?.name ?? "Label"
        case .saved(let id): return store.record("saved_views", id: id)?.name ?? "Unavailable filter"
        default: return scope.title
        }
    }
    /// "priority" was a sort option before bands became the default order; treat a stored value as default.
    private var manualOrder: Bool { sortBy == "manual" || sortBy == "priority" }
    /// Rows that were just checked keep their place for a beat. Their pre-completion record is put back where it
    /// was (the order seen on the previous render) while the store already holds the completed or advanced record.
    private var filtered: [Record] { derived.value("filtered") { computedFiltered } }
    private var computedFiltered: [Record] {
        let base = unlingeredRows
        let pending = workspace.activeLingering(scopeKey: preferenceKey)
        guard !pending.isEmpty else { return base }
        var rows = base.filter { row in !pending.contains { $0.before.id == row.id } }
        for entry in pending.sorted(by: { (orderMemory.ids.firstIndex(of: $0.before.id) ?? .max) < (orderMemory.ids.firstIndex(of: $1.before.id) ?? .max) }) {
            guard let order = orderMemory.order(containing: entry.before.id), let position = order.firstIndex(of: entry.before.id) else { continue }
            let predecessor = order[..<position].last { id in rows.contains { $0.id == id } }
            let index = predecessor.flatMap { id in rows.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
            rows.insert(entry.before, at: min(index, rows.count))
        }
        return rows
    }
    private var unlingeredRows: [Record] {
        if workspace.section == .assigned {
            return workspace.assignedTasks.filter {
                (showCompleted || !$0.completed) && (priorityFilter == 0 || $0.priority == priorityFilter) &&
                (workspace.search.isEmpty || ($0.title + " " + $0.string("description")).localizedStandardContains(workspace.search))
            }
        }
        return store.matching(taskQuery)
    }
    private var taskQuery: TaskQuery {
        TaskQuery(scope: scope, text: workspace.search, includeCompleted: showCompleted, priority: priorityFilter, sort: manualOrder ? "manual" : sortBy, labelName: title, showBlocked: showBlockedBinding?.wrappedValue ?? false)
    }
    private func ordered(_ tasks: [Record], day: String) -> [Record] { manualOrder ? workspace.arranged(tasks, key: day) : tasks }
    /// Non-dated lists rank inside device-local groups: one per project section, one per scope.
    private func groupKey(section: String?) -> String {
        if !projectID.isEmpty { return Workspace.Placement.group(project: projectID, section: section ?? "") }
        return Workspace.Placement.scope(scope)
    }
    private var dayGroups: [(String, [Record])] { derived.value("dayGroups") { computedDayGroups } }
    private var computedDayGroups: [(String, [Record])] {
        let now = Date(), calendar = Calendar.current, today = Dates.day(now)
        // The store's cached groups hold only current records; while a just-checked row lingers (its fold, and on Today
        // its flight to the ring) the groups are read from `filtered`, which puts the row back where it was.
        let lingering = !workspace.activeLingering(scopeKey: preferenceKey).isEmpty
        let read = workspace.section == .assigned || lingering ? TaskDayGroupsRead(tasks: filtered, today: today, calendar: calendar) : store.taskDayGroups(taskQuery, today: today, calendar: calendar)
        if scope == .today {
            // This Evening takes its tasks out of Overdue and Today without touching their dates.
            let evening = store.eveningPartition(read.overdue + (read.rowsByDay[today] ?? [])).evening
            let eveningIDs = Set(evening.map(\.id))
            let overdue = ordered(read.overdue.filter { !eveningIDs.contains($0.id) }, day: overdueKey)
            return [("Overdue", overdue), (today, ordered((read.rowsByDay[today] ?? []).filter { !eveningIDs.contains($0.id) }, day: today)), (Workspace.Placement.evening, evening)]
        }
        let overdue = ordered(read.overdue, day: overdueKey)
        let horizon = (0..<14).compactMap { calendar.date(byAdding: .day, value: $0, to: now).map(Dates.day) }
        return [("Overdue", overdue)] + read.upcomingDays(adding: horizon).map { day in (day, ordered(read.rowsByDay[day] ?? [], day: day)) }
    }
    /// `counted` holds every row of the group when `tasks` shows roots only (child rows nest under their parent), so counts include subtasks.
    private struct Group { var title: String; var key: String; var tasks: [Record]; var counted: [Record]? = nil }
    private var groups: [Group] { derived.value("groups") { computedGroups } }
    private var computedGroups: [Group] {
        if case .saved = scope {
            return store.filterGroups(scope, tasks: filtered, includeCompleted: showCompleted).map { Group(title: $0.name, key: "scope:" + scope.preferenceKey + ":group:" + $0.id, tasks: ordered($0.tasks, day: "scope:" + scope.preferenceKey + ":group:" + $0.id)) }
        }
        if !projectID.isEmpty {
            let read = ProjectSectionTaskRead(project: projectID, sections: store.rows("sections"), tasks: regularTasks)
            let loose = Group(title: "Tasks", key: groupKey(section: nil), tasks: ordered(nestingRoots(read.tasks(in: "")), day: groupKey(section: nil)), counted: read.tasks(in: ""))
            return [loose] + read.sections.map { section in
                let key = groupKey(section: section.id)
                return Group(title: section.name, key: key, tasks: ordered(nestingRoots(read.tasks(in: section.id)), day: key), counted: read.tasks(in: section.id))
            }
        }
        let key = groupKey(section: nil)
        return [Group(title: "", key: key, tasks: ordered(nestingRoots(regularTasks), day: key), counted: regularTasks)]
    }
    private func collapsed(_ key: String) -> Bool { collapsedSections.split(separator: "\n").contains(Substring(key)) }
    private func collapseBinding(_ key: String) -> Binding<Bool> {
        Binding(get: { collapsed(key) }, set: { value in
            var keys = Set(collapsedSections.split(separator: "\n").map(String.init))
            if value { keys.insert(key) } else { keys.remove(key) }
            collapsedSections = keys.sorted().joined(separator: "\n")
        })
    }
    private var boardColumns: [ProjectColumn] {
        switch scope {
        case .project: return projectBoardColumns
        case .upcoming:
            return UpcomingColumns.build(tasks: boardRows).map { column in
                let key: String, add: String
                switch column.kind {
                case .overdue: key = overdueKey; add = ""
                case .day(let day): key = day; add = day
                default: key = column.id; add = ""
                }
                return ProjectColumn(id: key, sectionID: add, title: column.title, subtitle: column.subtitle, tasks: ordered(column.tasks, day: key),
                                     groupsOverdue: false, receivesDrops: column.kind != .overdue)
            }
        case .today, .label:
            return ProjectColumns.build(tasks: boardRows, projects: store.allProjects).map { column in
                var project = ""; if case .project(let id) = column.kind { project = id }
                return ProjectColumn(id: column.id, sectionID: project, title: column.title, tasks: ordered(column.tasks, day: column.id))
            }
        default:
            return groups.map { group in ProjectColumn(id: group.key, sectionID: "", title: group.title.isEmpty ? title : group.title, tasks: group.tasks) }
        }
    }
    private var projectBoardColumns: [ProjectColumn] {
        // Board columns include overdue work; list groups intentionally omit it.
        let rowsBySection = Dictionary(grouping: boardRows, by: { $0.string("section_id") })
        return groups.map { group in
            let section = group.key.split(separator: ":").last.map(String.init) ?? "none"
            return ProjectColumn(id: group.key, sectionID: section == "none" ? "" : section, title: group.title.isEmpty ? "Tasks" : group.title,
                                 tasks: ordered(rowsBySection[section == "none" ? "" : section] ?? [], day: group.key))
        }
    }
    /// The board is on screen: the layout is Board and there is something to put in columns (an empty dated board falls back to the list).
    private var showsBoard: Bool { boardLayout && (!projectID.isEmpty || !boardColumns.isEmpty) }
    /// The horizontal inset of full-width content (a board's first column, the month grid); nil in list layout, where the
    /// title sits over the reading column. The title header takes the same inset so it leads the content it labels.
    private var wideContentInset: CGFloat? {
        guard store.filterError(scope) == nil else { return nil }
        if calendarLayout { return MonthCalendarView.horizontalInset }
        if case .saved = scope { return layoutMode == .board ? SavedFilterBoard.horizontalInset : nil }
        return showsBoard ? ProjectBoard.horizontalInset : nil
    }
    private var boardIdentifier: String {
        switch scope {
        case .project: return "projectBoard"
        case .upcoming: return "upcomingBoard"
        case .today: return "todayBoard"
        case .label: return "labelBoard"
        default: return "inboxBoard"
        }
    }
    private var boardMoveTitle: String {
        switch scope { case .upcoming: return "Move to Day"; case .today, .label: return "Move to Project"; default: return "Move to Section" }
    }
    /// Shared tasks never drag-reschedule: their changes go through the shared-task review in the context menu.
    private func canDragReschedule(_ task: Record) -> Bool { !store.hasSharedTaskSelection([task.id]) }
    /// Someday tasks are muted in lists that keep them (projects, labels, All, filters) and hidden from boards.
    private var somedayListed: Set<String> { Planning.listedSomeday(rows: store.rows(Planning.table), account: store.userID) }
    private var mutedSomeday: Set<String> {
        switch scope { case .project, .label, .all, .saved: return somedayListed; default: return [] }
    }
    private var boardRows: [Record] { let hidden = somedayListed; return hidden.isEmpty ? filtered : filtered.filter { !Planning.hides($0, listed: hidden) } }
    private var calendarTasks: [Record] { filtered.filter { TaskKind.mayComplete($0) } }
    private var captureProjectID: String { captureProjectOverride ?? projectID }
    private func beginBoardAdd(_ column: ProjectColumn) {
        captureSection = ""; captureDateOverride = nil; captureProjectOverride = nil
        switch scope {
        case .project: captureSection = column.sectionID
        case .upcoming: captureDateOverride = Dates.parse(column.sectionID)
        case .today, .label: captureProjectOverride = column.sectionID
        default: break
        }
        quickAddVisible = true
    }
    private func beginCalendarAdd(_ day: String) {
        captureSection = ""; captureProjectOverride = nil; captureDateOverride = Dates.parse(day)
        quickAddVisible = true
    }
    private var displayedTaskIDs: [String] { derived.value("displayedTaskIDs") { computedDisplayedTaskIDs } }
    private var computedDisplayedTaskIDs: [String] {
        if calendarLayout { return calendarTasks.map(\.id) }
        if boardLayout && (!projectID.isEmpty || !boardColumns.isEmpty) { return boardColumns.filter { !collapsed($0.id) }.flatMap { workspace.visibleTasks($0.tasks).map(\.id) } }
        if dated { return dayGroups.filter { ($0.0 != "Overdue" || !overdueCollapsed) && ($0.0 != Workspace.Placement.evening || !collapsed($0.0)) }.flatMap { workspace.visibleTasks($0.1).map(\.id) } }
        return (overdueCollapsed ? [] : workspace.visibleTasks(overdueTasks).map(\.id)) + groups.filter { !collapsed($0.key) }.flatMap { workspace.visibleTasks($0.tasks).map(\.id) }
    }
    private var order: [(day: String, ids: [String])] {
        if dated { return dayGroups.map { (day: $0.0 == "Overdue" ? overdueKey : $0.0, ids: $0.1.map(\.id)) } }
        return [(day: overdueKey, ids: overdueTasks.map(\.id))] + groups.map { (day: $0.key, ids: $0.tasks.map(\.id)) }
    }
    /// The ring for each Upcoming day (round 6): the same `DayPlan.ring(for:)` as Today, tasks sorted into days in one pass.
    /// Calendar events are loaded for today only, so other days show working hours less nothing.
    private var upcomingRings: [String: TodayRing] {
        guard scope == .upcoming else { return [:] }
        let calendar = Calendar.current
        let days = dayGroups.compactMap { Dates.parse($0.0, calendar: calendar) }
        return DayPlan.rings(for: days, tasks: store.tasks, events: ringBusy.events, hours: store.workingHours, calendar: calendar)
    }
    /// This project's estimated work due this week, above its list. Nil hides the block.
    private var projectWeek: ProjectWeekRing? {
        guard case .project(let id) = scope, workspace.search.isEmpty else { return nil }
        return DayPlan.projectWeekRing(store.tasks, project: id, on: Date(), calendar: store.habitCalendar)
    }
    private var remaining: Int { derived.value("remaining") { computedRemaining } }
    private var computedRemaining: Int { filtered.filter { TaskKind.mayComplete($0) && !$0.completed && !workspace.completing.contains($0.id) }.count }

    var body: some View {
        // The list's rows, groups and ids are read many times while the body is built; compute each once per pass.
        derived.begin(); defer { derived.end() }
        return listBody
    }
    @ViewBuilder private var listBody: some View {
        @Bindable var workspace = workspace
        VStack(spacing: 0) {
            // One title line in the content (design review mac-r1); the toolbar no longer repeats it.
            // List: over the reading column, flush with the day headers below (mac-r2 L-7). Board and Calendar: on the leading
            // edge of the content under it, at that content's own inset (design review phase 12), so the title starts where the first column does.
            let inset = wideContentInset
            titleHeader
                .padding(.leading, inset ?? 0).padding(.trailing, inset ?? DS.Space.xxl).padding(.top, DS.Space.l).padding(.bottom, DS.Space.xs)
                .frame(maxWidth: inset == nil ? ReadingColumn.width : .infinity).frame(maxWidth: .infinity)
                .zIndex(1) // the ring's drop tooltip draws over the list
                .sheet(isPresented: $hoursSettings) { PlannerSettingsView(busy: ringBusy) }
            if let failure = store.filterError(scope) {
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.Space.l) {
                        Label("Filter unavailable", systemImage: "exclamationmark.triangle").font(DS.Font.screenTitle).accessibilityAddTraits(.isHeader)
                        Text(failure).fixedSize(horizontal: false, vertical: true)
                        Text("Your saved filter is preserved. Its results cannot be shown in this version of Taskfold.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if case .saved(let id) = scope, let view = store.record("saved_views", id: id) { Button("Edit Filter…") { filterEditor = view } }
                    }.padding(DS.Space.xxl).frame(maxWidth: ReadingColumn.width, alignment: .leading).frame(maxWidth: .infinity, alignment: .center)
                }.accessibilityIdentifier("savedFilterError")
            } else if case .saved = scope, layoutMode == .board { SavedFilterBoard(scope: scope, tasks: boardRows, open: { workspace.open($0.id, focus: false) }, toggle: { workspace.toggle([$0.id]) }) }
            else if calendarLayout {
                MonthCalendarView(tasks: calendarTasks, month: $calendarMonth, selectedDay: $calendarDay, identifier: scope == .upcoming ? "upcomingCalendar" : "projectCalendar",
                                  canDrag: canDragReschedule, add: beginCalendarAdd)
            }
            else if showsBoard {
                ProjectBoard(columns: boardColumns, identifier: boardIdentifier, moveMenuTitle: boardMoveTitle, compactDate: dated, showsProject: scope == .upcoming,
                             canDrag: projectID.isEmpty ? canDragReschedule : { _ in true }, add: beginBoardAdd)
            } else if appkitEngine {
                appkitTableView
            } else {
            List(selection: Binding(get: { workspace.section.scope == scope ? workspace.selection : [] }, set: { selection in
                guard workspace.section.scope == scope else { return }
                workspace.selection = selection
                workspace.details.listSelectionChanged(selection)  // a click opens the task's details
                // A click on a row selects it, but key focus could stay in the sidebar, so Space and Return went
                // nowhere. Selecting in the list makes the list the first responder (mac-r2 L-1).
                if !selection.isEmpty && !taskListFocused { taskListFocused = true }
            })) {
                if workspace.scope.usesProductiveWork && store.productiveReading.incomplete {
                    Label("Some grouped tasks need review. Open their heading in All Tasks.", systemImage: "exclamationmark.circle")
                        .font(DS.Font.taskNote).foregroundStyle(DS.Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("datedGroupedWorkReview").selectionDisabled()
                }
                if !store.online || store.notice != nil { statusRow }
                if store.syncing && store.tasks.isEmpty && store.lastSync == nil && !store.localMode { SkeletonRows().padding(.vertical, DS.Space.m).selectionDisabled().listRowSeparator(.hidden).transition(.skeletonReveal) }
                if filtered.isEmpty && !dated || datedEmpty { emptyState }
                if dated {
                    let rings = upcomingRings
                    let groups = datedEmpty ? [] : dayGroups
                    let runs = quietRuns(groups)
                    ForEach(groups, id: \.0) { group in
                        if group.0 == "Overdue" { if !group.1.isEmpty { overdueSection(group.1) } }
                        else if group.0 == Workspace.Placement.evening { if !group.1.isEmpty || workspace.drag.active { eveningSection(group.1) } }
                        else if let run = runs[group.0] { if let line = run { quietRunSection(line, first: group.0) } }
                        else { daySection(group.0, group.1, ring: rings[group.0]) }
                    }
                } else {
                    if !overdueTasks.isEmpty { overdueSection(overdueTasks) }
                    ForEach(bareEmptyProject ? [] : groups, id: \.key) { group in
                        if scope != .completed || !group.tasks.isEmpty || !group.title.isEmpty {
                            Section {
                                if projectID.isEmpty || !collapsed(group.key) {
                                if group.tasks.isEmpty && group.key.contains(":group:query:") { Text("No matching tasks").foregroundStyle(DS.Palette.textSecondary) }
                                ForEach(workspace.visibleTasks(group.tasks)) { task in row(task).modifier(DayDragRow(task: task, day: group.key, orderProvider: { order })).tag(task.id).listRowSeparator(.hidden).listRowInsets(Self.rowInsets) }
                                    .onMove { DayDropHandling(workspace: workspace, day: group.key, tasks: group.tasks).move(from: $0, to: $1) }
                                    .onInsert(of: [.taskfoldTask]) { DayDropHandling(workspace: workspace, day: group.key, tasks: group.tasks).insert(at: $0, providers: $1) }
                                if scope != .completed && manualOrder  {
                                    DayEndRow(day: group.key, isEmpty: group.tasks.isEmpty, emptyText: "No tasks", releaseText: "Release to move here").selectionDisabled().listRowSeparator(.hidden)
                                }
                                if showsInlineAdd { InlineNewTaskRow { beginInlineAdd(groupKey: group.key) }.selectionDisabled().listRowSeparator(.hidden) }
                                }
                            } header: { groupHeader(group) }
                        }
                    }
                }
            }
            .background(MacSwipeEventHost(controller: rowSwipe))
            .background(ListScrollMemory(key: preferenceKey, workspace: workspace, taskIDs: displayedTaskIDs, handle: nativeList))
            .focused($taskListFocused)
            .environment(\.taskListFocused, taskListFocused)
            .environment(\.taskRowScope, scope)
            .environment(\.somedayMuted, mutedSomeday)
            .accessibilityIdentifier("taskList")
            .listStyle(.plain)
            .listSectionSeparator(.hidden)
            .listRowSeparator(.hidden)
            // Rows set their own 32 pt minimum; the drop strip after each group is 10 pt tall at rest. SwiftUI also
            // gives the table this value as its row-height estimate: at 1 pt it realized and measured every row of the
            // list to fill one screen, at 10 pt about 70. QuietNativeSelection replaces the estimate (not the minimum)
            // with a typical row's 36 pt, so a switch realizes and measures about 20 rows; measured heights are unchanged.
            .environment(\.defaultMinListRowHeight, 10)
            .scrollContentBackground(.hidden)
            .background(QuietNativeSelection(estimatedRowHeight: 36))
            .frame(maxWidth: DS.Size.contentMaxWidth).frame(maxWidth: .infinity)
            .contextMenu(forSelectionType: String.self) { ids in contextMenu(ids) } primaryAction: { ids in
                // Double-click or Return: one task opens its popover, several the batch editor.
                if let id = ids.first, ids.count == 1 { workspace.open(id) } else if ids.count > 1 { workspace.selection = ids; workspace.details.showBatch() }
            }
            .onDeleteCommand { workspace.delete(workspace.selection) }
            .animation(layout, value: filtered.map(\.id))
            }
        }
        .background(DS.Palette.surface)
        .safeAreaInset(edge: .trailing, spacing: 0) {
            if scope == .today && workspace.planTrayShown && workspace.search.isEmpty {
                PlanTray(hue: hue).transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(Motion.respecting(reduceMotion, Transitions.Ease.smoothOut), value: workspace.planTrayShown)
        .modifier(TodayFoldFlight(enabled: scope == .today, flight: flight))
        .safeAreaInset(edge: .bottom) { if let confirmation = workspace.confirmation { ConfirmationBar(confirmation: confirmation) } }
        .animation(Transitions.Ease.smoothOut, value: workspace.confirmation)
        .task(id: MomentumModel.trigger(store)) { if scope == .today { momentum.refresh(store: store) } }
        .onAppear { if workspace.section.scope == scope { workspace.navigationSubtitle = subtitle } }
        .onChange(of: subtitle) { _, value in if workspace.section.scope == scope { workspace.navigationSubtitle = value } }
        .animation(Transitions.Ease.smoothOut, value: subtitle)
        // The toolbar items live outside this view (ListToolbar), so a section switch keeps them instead of rebuilding
        // them; the list on screen receives their commands because it owns the sheets they open.
        .onAppear {
            printCommand.install(owner: printOwner, enabled: canPrint, action: { preparePrint() })
            toolbarCommands.install(owner: printOwner) { perform($0) }
            workspace.visibleTaskOrder = { displayedTaskIDs }; workspace.visibleTaskOrderOwner = printOwner
        }
        .onChange(of: canPrint) { _, enabled in printCommand.update(owner: printOwner, enabled: enabled) }
        .onDisappear {
            printCommand.remove(owner: printOwner); toolbarCommands.remove(owner: printOwner)
            if workspace.visibleTaskOrderOwner == printOwner { workspace.visibleTaskOrder = nil; workspace.visibleTaskOrderOwner = nil }
        }
        .sheet(item: $printReview) { PrintReviewView(request: $0) }
        .alert("Could not prepare document", isPresented: Binding(get: { printFailure != nil }, set: { if !$0 { printFailure = nil } })) { Button("OK") { printFailure = nil } } message: { Text(printFailure ?? "") }
        .onChange(of: store.workspaceGeneration) { _, _ in printReview = nil; printFailure = nil; rowSwipe.cancel() }
        .onAppear {
            configureRowSwipes()
            // Move focus into the destination like Calendar does; leaving it in the sidebar keeps the sidebar's
            // active accent selection lit on some pages and grey on others (mac-r2 L-4).
            if workspace.section.scope == scope { taskListFocused = true; appkitFocusRequest += 1 }
        }
        .onChange(of: filtered.map(\.id), initial: true) { _, ids in orderMemory.update(ids) }
        .onChange(of: leadingGesture) { _, _ in configureRowSwipes() }
        .onChange(of: trailingGesture) { _, _ in configureRowSwipes() }
        .onChange(of: fullSwipe) { _, _ in configureRowSwipes() }
        .onChange(of: gestureLayoutDirection) { _, _ in configureRowSwipes() }
        .onChange(of: reduceMotion) { _, _ in configureRowSwipes() }
        .onChange(of: workspace.section.key) { _, _ in configureRowSwipes() }
        .onChange(of: preferenceKey) { _, _ in configureRowSwipes() }
        .onChange(of: workspace.search) { _, _ in rowSwipe.cancel() }
        .background(SelectionChangeWatcher { rowSwipe.cancel() })
        .onChange(of: workspace.drag.active) { _, _ in rowSwipe.cancel() }
        .sheet(isPresented: $multiLinePresented) { MultiLineCaptureView(text: workspace.quickAdd, project: captureDraft.string("project_id"), section: captureDraft.string("section_id"), defaults: captureDraft.fields, onSaved: { workspace.quickAdd = "" }) }
        .quickAddPresentation(isPresented: $quickAddVisible) {
            TaskCapturePanel(text: $workspace.quickAdd, declined: $declinedGroups, choices: $referenceChoices, prompt: quickAddPrompt,
                context: workspace.quickEntryContext(project: captureDraft.string("project_id")), task: captureDraft, submit: submitQuickAdd,
                onClose: { quickAddVisible = false }, showsMicrophone: true)
        }
        .sheet(item: $projectEditor) { NamedEditor(table: "projects", record: $0) }
        .sheet(item: $workflowCapture) { WorkflowCaptureSheet(request: $0) }
        .sheet(item: $filterEditor) { SavedViewEditor(record: $0) }
        .sheet(item: $collaborationProject) { CollaboratorsView(project: $0) }
        .sheet(isPresented: $sectionsEditor) { SectionsEditor(projectID: projectID) }
        .onChange(of: workspace.newSectionRequest) { _, _ in if !projectID.isEmpty, workspace.section.scope == scope { sectionsEditor = true } }
        .sheet(isPresented: $bulkDatePicker) { DatePickSheet(date: $bulkDate, count: workspace.selection.count) { workspace.reschedule(workspace.selection, to: Dates.day(bulkDate), label: bulkDate.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())) } }
        .onChange(of: workspace.quickAddFocusRequest, initial: true) { _, _ in
            if workspace.section.key == preferenceKey, workspace.consumeQuickAddRequest(destination: preferenceKey) { revealQuickAdd() }
        }
        .onDisappear { quickAddVisible = false; rowSwipe.cancel(); rowSwipe.isAvailable = { false } }
        .onChange(of: quickAddVisible) { _, shown in
            if !shown {
                captureDateOverride = nil; captureProjectOverride = nil
                // A sheet handed focus back to the list on its own; the overlay has to.
                if workspace.section.scope == scope { taskListFocused = true; appkitFocusRequest += 1 }
            }
        }
        .onChange(of: displayedTaskIDs) { _, ids in
            // Assign only when something actually left the list; re-setting selection during a table update is reentrant.
            guard workspace.section.scope == scope else { return }
            let kept = workspace.selection.intersection(ids)
            if kept != workspace.selection {
                Task { @MainActor in
                    // A departed list must not clear the destination's restored selection.
                    guard workspace.section.scope == scope else { return }
                    workspace.selection.formIntersection(ids)
                }
            }
        }
    }

    private func hue(_ project: String) -> ProjectHue { DS.Palette.project(project.isEmpty ? nil : store.record("projects", id: project)) }
    private var isStarterProject: Bool { if case .project(let id) = scope { return store.isStarterProject(id) }; return false }
    private var contentTitle: String { workspace.section == .assigned ? "Assigned to me" : scope == .all ? "All tasks" : title }
    /// Under the title: Today's date, Upcoming's horizon, otherwise the count.
    private var contentSubtitle: String {
        if store.filterError(scope) != nil { return "Filter unavailable" }
        if scope == .today { let now = Date(); return now.formatted(.dateTime.weekday(.wide)) + " " + now.formatted(.dateTime.day().month(.wide)) }
        let count = remaining == 1 ? "1 task" : "\(remaining) tasks"
        if isStarterProject { return "\(Onboarding.Key.allCases.count) tasks · about two minutes" }
        if scope == .upcoming { return "Next 14 days · " + count }
        if scope == .completed { return "\(filtered.count) completed" }
        return count
    }
    @ViewBuilder private var titleHeader: some View {
        switch scope {
        case .today:
            if workspace.search.isEmpty {
                // The day ring leads the title line (day-ring frame A); Plan opens the tray beside the list (frame C).
                VStack(alignment: .leading, spacing: DS.Space.l) {
                    TodayHero(title: contentTitle, subtitle: contentSubtitle,
                              ring: TodayRingMemo.ring(store: store, events: BriefingFixture.ringEvents ?? ringBusy.events, on: Date()), hue: hue,
                              // Segments wait for their folding row to land (round 3); with Reduce Motion they fill at once.
                              pending: reduceMotion ? [] : Set(workspace.lingering.keys).subtracting(flight.landed), clearDay: showsClearDay && datedEmpty, flight: flight,
                              // One Shut Down (design review phase 12, item 5): while the wrap-up card below is showing, the header's capsule steps aside.
                              wrapUpShowing: { now in BriefingMemo.outcome(store: store, events: BriefingFixture.events ?? ringBusy.events, calendarConnected: BriefingFixture.connected ?? ringBusy.anyConnected, now: now).wrapUp != nil },
                              shutdown: { workspace.shuttingDown = true }, setHours: { hoursSettings = true })
                    // Your day at a glance (Phase 11.13): the morning card before noon, the wrap-up card after working hours.
                    BriefingCards(events: ringBusy.events, calendarConnected: ringBusy.anyConnected)
                        .padding(.bottom, DS.Space.s)
                }
            } else {
                ListTitleHeader(title: contentTitle, subtitle: contentSubtitle)
            }
        case .project(let id):
            VStack(alignment: .leading, spacing: DS.Space.l) {
            ListTitleHeader(title: contentTitle, subtitle: contentSubtitle, dot: store.record("projects", id: id).map { DS.Palette.project($0) }) {
                if let week = projectWeek, !boardLayout, !calendarLayout, week.plannedMinutes > 0 {
                    HStack(spacing: DS.Space.s) {
                        InlineDayRing(ring: week.ring, hue: hue, size: 22)
                        (Text(week.figure).fontWeight(.semibold).foregroundStyle(DS.Palette.textPrimary) + Text(" " + week.rest).foregroundStyle(DS.Palette.textSecondary))
                            .font(DS.Font.ringFigure).lineLimit(1).fixedSize()
                    }
                    .accessibilityElement(children: .ignore).accessibilityLabel(week.accessibilityLabel).accessibilityIdentifier("projectWeekRing")
                }
            }
            if store.isStarterProject(id) { StarterHeaderCard() }
            }
        default:
            ListTitleHeader(title: contentTitle, subtitle: contentSubtitle)
        }
    }

    /// A date line and a count; no tagline copy.
    private var subtitle: String {
        if store.filterError(scope) != nil { return "Filter unavailable" }
        if scope == .completed { return "\(filtered.count) completed" }
        let headings = filtered.filter { TaskKind($0) == .heading }.count
        let count = (remaining == 1 ? "1 task" : "\(remaining) tasks") + (headings == 0 ? "" : headings == 1 ? " · 1 heading" : " · \(headings) headings")
        if scope == .today { return Date().formatted(.dateTime.weekday(.wide).day().month(.wide)) + " · " + count }
        return count
    }
    private var quickAddPrompt: String { TaskCapturePanel.teachingPrompt }
    /// The "New task" row at the end of a list or section: Quick Add, filled in for that section or day.
    private func beginInlineAdd(day: String? = nil, groupKey: String? = nil) {
        captureSection = ""; captureProjectOverride = nil; captureDateOverride = nil
        if let day { captureDateOverride = day == Workspace.Placement.evening ? Date() : Dates.parse(day) }
        else if let groupKey, !projectID.isEmpty { captureSection = groupKey.split(separator: ":").last.map(String.init).flatMap { $0 == "none" ? nil : $0 } ?? "" }
        quickAddVisible = true
    }
    /// Lists that take a new task in place: not Completed, a filter, Assigned to me, or a search's results.
    private var showsInlineAdd: Bool { scope != .completed && !isSavedFilterScope && workspace.section != .assigned && workspace.search.isEmpty }
    private func revealQuickAdd() { captureSection = ""; captureDateOverride = selectedUpcomingDay; captureProjectOverride = nil; quickAddVisible = true }
    /// Upcoming with one task selected: New Task (⌘N) fills in that task's day, so the keyboard can add to a chosen day
    /// (design review phase 12, item 7). Overdue and undated selections keep the default, tomorrow.
    private var selectedUpcomingDay: Date? {
        guard scope == .upcoming, workspace.section.scope == scope, workspace.selection.count == 1,
              let id = workspace.selection.first, let task = workspace.taskRecord(id), !task.completed else { return nil }
        var read = TaskPlannedDayRead()
        let day = read.day(task)
        guard !day.isEmpty, day >= Dates.day(Date()) else { return nil }
        return Dates.parse(day)
    }

    private var captureDate: Date? { captureDateOverride ?? (scope == .today ? Date() : scope == .upcoming ? Calendar.current.date(byAdding: .day, value: 1, to: Date()) : nil) }
    private var captureDraft: Record {
        var task = workspace.captureTask(project: captureProjectID, date: captureDate, sectionID: captureSection)
        if case .label(let id) = scope, store.record("labels", id: id) != nil {
            task["labels"] = .array(TaskLabels.normalized(task["labels"].list + [.string(id)], labels: store.labels))
        }
        return task
    }
    private func submitQuickAdd() {
        if workspace.quickAdd.contains(where: { $0.isNewline }) { quickAddVisible = false; multiLinePresented = true; return }
        let date = captureDate
        let labelName: String? = { if case .label(let id) = scope { return store.record("labels", id: id)?.name }; return nil }()
        guard let id = workspace.add(quickAdd, project: captureProjectID, date: date, declined: declinedGroups, sectionID: captureSection, referenceChoices: referenceChoices, manual: workspace.quickAddManual) else { return }
        declinedGroups = []; workspace.quickAddManual = [:]
        if let labelName, var task = store.record("tasks", id: id), !task["labels"].list.contains(.string(labelName)) {
            task["labels"] = .array(task["labels"].list + [.string(labelName)]); store.save("tasks", task)
        }
        quickAdd = ""
        referenceChoices = [:]
        // ⌘⏎ adds and keeps the composer open for the next task.
        if NSEvent.modifierFlags.contains(.command) { workspace.confirm("Added", undoable: false); return }
        quickAddVisible = false
        captureDateOverride = nil; captureProjectOverride = nil
        workspace.selection = [id]
    }

    // MARK: Rows and sections

    @ViewBuilder private var statusRow: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: store.online ? (store.localMode ? "exclamationmark.triangle" : "exclamationmark.icloud") : "wifi.slash").foregroundStyle(DS.Palette.dateTomorrow).accessibilityHidden(true)
            Text(!store.online ? "Offline · changes are saved on this Mac and sync later." : store.notice ?? "")
            Spacer()
            if store.notice != nil && store.online { Button("Retry") { Task { await store.sync() } }.buttonStyle(.link) }
        }.font(DS.Font.taskNote).foregroundStyle(DS.Palette.textSecondary).selectionDisabled().listRowSeparator(.hidden)
    }
    private var isSavedFilterScope: Bool { if case .saved = scope { return true }; return false }
    /// A list with no tasks and no sections shows only its empty state, not an empty group beneath it.
    private var bareEmptyProject: Bool { !dated && layoutMode != .board && filtered.isEmpty && groups.count == 1 }
    /// Today and Upcoming show a per-scope empty state once every day group is empty.
    private var datedEmpty: Bool { dated && filtered.isEmpty && dayGroups.allSatisfy { $0.1.isEmpty } }
    private struct EmptyContent { var symbol: String; var tint: Color; var title: String; var line: String?; var addTask = false; var addSection = false }
    private var emptyContent: EmptyContent {
        let quiet = DS.Palette.textTertiary
        if !workspace.search.isEmpty { return EmptyContent(symbol: "magnifyingglass", tint: quiet, title: "No matching tasks", line: "Try a different search or filter.") }
        if isSavedFilterScope { return EmptyContent(symbol: "magnifyingglass", tint: quiet, title: "No matching tasks", line: "Edit the filter or add a task that matches.") }
        switch scope {
        case .today:
            if workspace.completedTodayCount() > 0 { return EmptyContent(symbol: "sparkles", tint: DS.Palette.dateToday, title: "You did it", line: "Everything for today is done.") }
            return EmptyContent(symbol: "sun.max", tint: DS.Palette.dateToday, title: "All clear for today", line: "Enjoy the rest of your day.")
        case .inbox: return EmptyContent(symbol: "tray", tint: DS.Palette.accent, title: "Inbox zero", line: "Everything has a place.")
        case .upcoming: return EmptyContent(symbol: "calendar", tint: DS.Palette.dateThisWeek, title: "Nothing planned", line: "Add a task with a date to see it here.")
        case .project(let id): return EmptyContent(symbol: "folder", tint: Color.project(store.record("projects", id: id)?.string("color") ?? ""), title: "No tasks yet", line: nil, addTask: true, addSection: true)
        case .label(let id): return EmptyContent(symbol: "tag", tint: Color.project(store.record("labels", id: id)?.string("color") ?? ""), title: "Nothing with this label", line: nil)
        case .completed: return EmptyContent(symbol: "checkmark.circle", tint: quiet, title: "Nothing completed yet", line: nil)
        default: return EmptyContent(symbol: "checkmark.seal", tint: quiet, title: "All clear", line: "Press ⌘N to add something new.")
        }
    }
    /// A day with nothing due and nothing completed gets the "A clear day." moment (Phase 11.15) instead of the generic empty state.
    private var showsClearDay: Bool {
        scope == .today && workspace.search.isEmpty && !isSavedFilterScope && workspace.completedTodayCount() == 0
    }
    private var clearDay: CraftMoments.EmptyToday {
        let listed = Planning.listedSomeday(rows: store.rows(Planning.table), account: store.userID)
        let inbox = store.focusScope?.hideOtherBadges == true ? 0 : store.inboxProductiveReading.work.filter { InboxReviewRequest.eligible($0) && !Planning.hides($0, listed: listed) }.count
        return CraftMoments.emptyToday(inboxCount: inbox, somedayCount: store.focusScope?.hideOtherBadges == true ? 0 : store.somedayCount)
    }
    @ViewBuilder private var emptyState: some View {
        if showsClearDay {
            ClearDayView(content: clearDay, openInbox: { workspace.section = .inbox }, pickFromSomeday: { workspace.section = .someday })
                .id("clear-day").selectionDisabled().listRowSeparator(.hidden)
        } else {
            genericEmptyState
        }
    }
    private var genericEmptyState: some View {
        let content = emptyContent
        return ContentUnavailableView {
            Label { Text(content.title) } icon: { Image(systemName: content.symbol).foregroundStyle(content.tint.opacity(0.75)) }
        } description: {
            if let line = content.line { Text(line) }
        } actions: {
            HStack {
                if content.addTask { Button("Add task") { revealQuickAdd() }.accessibilityIdentifier("emptyStateAddTask") }
                if content.addSection { Button("Add section") { sectionsEditor = true }.accessibilityIdentifier("emptyStateAddSection") }
            }
        }
        .modifier(EmptyStateAppear())
        .id(content.title)
        .selectionDisabled().listRowSeparator(.hidden).frame(maxWidth: .infinity, minHeight: 260)
        .accessibilityIdentifier("emptyState")
    }
    private func overdueSection(_ tasks: [Record]) -> some View {
        Section {
            if !overdueCollapsed {
                ForEach(workspace.visibleTasks(tasks)) { task in row(task).modifier(DayDragRow(task: task, day: overdueKey, orderProvider: { order })).tag(task.id).listRowSeparator(.hidden).listRowInsets(Self.rowInsets) }
                    .onMove { DayDropHandling(workspace: workspace, day: overdueKey, tasks: tasks).move(from: $0, to: $1) }
                    .onInsert(of: [.taskfoldTask]) { DayDropHandling(workspace: workspace, day: overdueKey, tasks: tasks).insert(at: $0, providers: $1) }
            }
            Color.clear.frame(height: DS.Space.m).selectionDisabled().listRowSeparator(.hidden).accessibilityHidden(true)
        } header: { overdueHeader(tasks) }
    }
    private func overdueHeader(_ tasks: [Record]) -> some View {
        OverdueHeader(count: tasks.filter(TaskKind.mayComplete).count, collapsed: overdueCollapsed, toggle: { withAnimation(layout) { overdueCollapsed.toggle() } },
                      reschedule: tasks.contains(where: { Planning.eligible($0) && store.smartRescheduleIsEditable($0) }) ? { workspace.openSmartReschedule() } : nil)
    }
    private func eveningSection(_ tasks: [Record]) -> some View {
        let key = Workspace.Placement.evening
        let isCollapsed = collapsed(key) && !workspace.drag.active
        return Section {
            if !isCollapsed {
                ForEach(workspace.visibleTasks(tasks)) { task in row(task).modifier(DayDragRow(task: task, day: key, orderProvider: { order })).tag(task.id).listRowSeparator(.hidden).listRowInsets(Self.rowInsets) }
                    .onMove { DayDropHandling(workspace: workspace, day: key, tasks: tasks).move(from: $0, to: $1) }
                    .onInsert(of: [.taskfoldTask]) { DayDropHandling(workspace: workspace, day: key, tasks: tasks).insert(at: $0, providers: $1) }
                DayEndRow(day: key, isEmpty: tasks.isEmpty, emptyText: "Nothing for this evening", releaseText: "Release to plan for this evening").selectionDisabled().listRowSeparator(.hidden)
                if showsInlineAdd { InlineNewTaskRow { beginInlineAdd(day: key) }.selectionDisabled().listRowSeparator(.hidden) }
            }
        } header: { eveningHeader(tasks) }
    }
    private func eveningHeader(_ tasks: [Record]) -> some View {
        let key = Workspace.Placement.evening
        let count = tasks.filter { TaskKind.mayComplete($0) && !$0.completed && !workspace.completing.contains($0.id) }.count
        let isCollapsed = collapsed(key) && !workspace.drag.active
        return Button { withAnimation(layout) { collapseBinding(key).wrappedValue.toggle() } } label: {
                HStack(spacing: DS.Space.s) {
                    ListGroupHeader(title: "This evening", count: count)
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down").font(DS.Font.badge).foregroundStyle(DS.Palette.textTertiary)
                    Spacer()
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("This Evening, \(count) \(count == 1 ? "task" : "tasks")")
            .accessibilityValue(isCollapsed ? "Collapsed" : "Expanded")
            .accessibilityIdentifier("eveningToggle")
            .modifier(DayHeaderDrop(day: key))
    }
    /// Upcoming only: for each day folded into a quiet run, nil, except the run's first day which carries the summary line.
    private func quietRuns(_ groups: [(String, [Record])]) -> [String: String?] {
        guard scope == .upcoming, !workspace.drag.active else { return [:] }
        let days = groups.filter { $0.0 != "Overdue" && $0.0 != Workspace.Placement.evening }
        let items = UpcomingDayRuns.collapse(days.map { (day: $0.0, isEmpty: $0.1.isEmpty) }, keeping: [Dates.day(Date())])
        var result: [String: String?] = [:]
        for case .quiet(let first, let last, _) in items {
            guard let start = Dates.parse(first), let end = Dates.parse(last) else { continue }
            let style = Date.FormatStyle.dateTime.weekday(.abbreviated).day()
            for day in days.map(\.0) where day >= first && day <= last { result[day] = .some(nil) }
            result[first] = .some(start.formatted(style) + " – " + end.formatted(style) + " · nothing planned")
        }
        return result
    }
    private func quietRunSection(_ line: String, first: String) -> some View {
        Section { quietRunLine(line, first: first) }
    }
    private func quietRunLine(_ line: String, first: String) -> some View {
            Text(line).font(DS.Font.taskMeta).foregroundStyle(.tertiary)
                .padding(.leading, DS.Space.xxxl + DS.Space.xs).frame(minHeight: 24, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("quietDays-\(first)")
                .selectionDisabled().listRowSeparator(.hidden)
    }
    /// Today's own header repeats the title, so it appears (as "Planned") only under an Overdue group.
    private func showsDayHeader(_ day: String) -> Bool {
        guard scope == .today, day == Dates.day(Date()) else { return true }
        return dayGroups.contains { $0.0 == "Overdue" && !$0.1.isEmpty }
    }
    /// Upcoming's day headers end in a "+" (design review phase 12, item 7), so the "New task" row stays only on a day with
    /// nothing in it, where it is the day's one line. Today has no "+" in its header and keeps the row.
    private func showsDayAddRow(_ tasks: [Record]) -> Bool { showsInlineAdd && (scope != .upcoming || workspace.visibleTasks(tasks).isEmpty) }
    /// "Add task to Friday 11 December"; the two named days read "Today, 9 December" and "Tomorrow, 10 December".
    static func dayAddLabel(_ day: String, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date = Dates.parse(day) else { return "Add task" }
        let long = date.formatted(.dateTime.day().month(.wide))
        if day == Dates.day(now) { return "Add task to Today, " + long }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), day == Dates.day(tomorrow) { return "Add task to Tomorrow, " + long }
        return "Add task to " + date.formatted(.dateTime.weekday(.wide)) + " " + long
    }
    private func daySection(_ day: String, _ tasks: [Record], ring: TodayRing? = nil) -> some View {
        let content = SwiftUI.Group {
            ForEach(workspace.visibleTasks(tasks)) { task in row(task).modifier(DayDragRow(task: task, day: day, orderProvider: { order })).tag(task.id).listRowSeparator(.hidden).listRowInsets(Self.rowInsets) }
                .onMove { DayDropHandling(workspace: workspace, day: day, tasks: tasks).move(from: $0, to: $1) }
                .onInsert(of: [.taskfoldTask]) { DayDropHandling(workspace: workspace, day: day, tasks: tasks).insert(at: $0, providers: $1) }
            DayEndRow(day: day, isEmpty: tasks.isEmpty).selectionDisabled().listRowSeparator(.hidden)
            if showsDayAddRow(tasks) { InlineNewTaskRow { beginInlineAdd(day: day) }.selectionDisabled().listRowSeparator(.hidden) }
        }
        return SwiftUI.Group {
            if showsDayHeader(day) { Section { content } header: { dayHeader(day, tasks, ring: ring) } }
            else { Section { content } }
        }
    }
    /// What a day header shows; the AppKit table also keys its measured height on it.
    private func dayHeaderText(_ day: String, _ tasks: [Record], ring: TodayRing?) -> (name: String, detail: String, open: Int) {
        let today = Dates.day(Date())
        let tomorrow = Dates.day(Calendar.current.date(byAdding: .day, value: 1, to: Date())!)
        let date = Dates.parse(day)
        let name = day == today ? (scope == .today ? "Planned" : "Today") : day == tomorrow ? "Tomorrow" : date?.formatted(.dateTime.weekday(.wide)) ?? day
        let detail = date?.formatted(.dateTime.month(.abbreviated).day()) ?? ""
        let open = tasks.filter { TaskKind.mayComplete($0) && !$0.completed && !workspace.completing.contains($0.id) }.count
        return (name, detail, open)
    }
    private func dayHeader(_ day: String, _ tasks: [Record], ring: TodayRing?) -> some View {
        let today = Dates.day(Date())
        let (name, detail, open) = dayHeaderText(day, tasks, ring: ring)
        // "Today 19 Nov", "Saturday 21 Nov · Day off". A 12 pt ring appears only on days with estimates (round 6's dashed circles are gone).
        let dayOff = ring.map { DayPlan.isDayOff($0, hours: store.workingHours) } ?? false
        return HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                if scope == .upcoming, let ring, !ring.segments.isEmpty {
                    InlineDayRing(ring: ring, hue: hue, size: 12).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                }
                ListGroupHeader(title: name, detail: (scope == .today && day == today ? "" : detail) + (dayOff ? " · Day off" : ""), count: scope == .today ? open : nil)
                Spacer()
                if scope == .upcoming, let ring, !dayOff {
                    let figure = DayPlan.dayFigure(ring, hours: store.workingHours)
                    if !figure.text.isEmpty { DayFigureText(figure: figure).font(DS.Font.taskMeta) }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(ring.map { DayPlan.dayRingLabel($0, name: name + " " + detail, hours: store.workingHours) } ?? name + " " + detail)
            .accessibilityIdentifier("day-\(day)")
            // Every Upcoming day ends in a "+", after the figure (design review phase 12, item 7); a button of its own, after the heading.
            if scope == .upcoming && showsInlineAdd {
                DayAddButton(label: Self.dayAddLabel(day), identifier: "day-add-" + day) { beginInlineAdd(day: day) }
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            }
        }
        .modifier(DayHeaderDrop(day: day))
    }
    @ViewBuilder private func groupHeader(_ group: Group) -> some View {
        if !projectID.isEmpty {
            ProjectSectionHeader(key: group.key, title: group.title, count: TaskKind.listCountLabel(group.counted ?? group.tasks), collapsed: collapseBinding(group.key)) {
                captureSection = group.key.split(separator: ":").last.map(String.init).flatMap { $0 == "none" ? nil : $0 } ?? ""
                quickAddVisible = true
            } addSection: { sectionsEditor = true }
        } else if !group.title.isEmpty { ListGroupHeader(title: group.title).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true) }
    }
    // MARK: AppKit table

    /// The insets the List gave non-task lines (drop strips, empty states): its default 4 pt above and below.
    static let appkitLineInsets = EdgeInsets(top: DS.Space.xs, leading: DS.Space.s, bottom: DS.Space.xs, trailing: DS.Space.s)
    /// Section headers: flush with the title, 4 pt above and below, at least 28 pt tall, as the List drew them.
    static let appkitHeaderInsets = EdgeInsets(top: DS.Space.xs, leading: 0, bottom: DS.Space.xs, trailing: 0)

    /// The row context the AppKit cells read; one per list, updated on every pass.
    private var appkitContext: AppKitRowContext {
        let context = appkitBox.context ?? AppKitRowContext(store: store, workspace: workspace, scope: scope, compactDate: dated)
        appkitBox.context = context
        context.scope = scope
        context.compactDate = dated
        context.flight = scope == .today ? flight : nil
        context.somedayMuted = mutedSomeday
        context.swipe = rowSwipe
        context.reduceMotion = reduceMotion
        context.fullNotes = dynamicTypeSize.isAccessibilitySize
        context.gesture = { task in
            guard let intent = rowGestureIntent(task) else { return nil }
            return { command in performRowGesture(command, intent: intent) }
        }
        return context
    }

    private var appkitTableView: some View {
        let hosted = AppKitHostedEnvironment(store: store, workspace: workspace, printCommand: printCommand, flight: scope == .today ? flight : nil, scope: scope)
        return AppKitTaskList(lines: appkitLines, context: appkitContext, hosted: hosted, handle: nativeList, animation: !reduceMotion, focusRequest: appkitFocusRequest,
                              isCurrent: { workspace.section.scope == scope },
                              selectionChanged: { selection in
                                  guard workspace.section.scope == scope else { return }
                                  workspace.selection = selection
                              },
                              open: { workspace.open($0) },
                              delete: { workspace.delete(workspace.selection) },
                              menu: { AnyView(contextMenu($0)) },
                              dragTasks: appkitDragTasks,
                              focusChanged: { _ in })
            .background(MacSwipeEventHost(controller: rowSwipe))
            .background(ListScrollMemory(key: preferenceKey, workspace: workspace, taskIDs: displayedTaskIDs, handle: nativeList))
            .accessibilityIdentifier("taskListContainer")
            .frame(maxWidth: DS.Size.contentMaxWidth).frame(maxWidth: .infinity)
    }

    /// The drag the table begins for a row: the selection when the row is selected, in list order, open tasks only.
    private func appkitDragTasks(_ id: String) -> [Record]? {
        let groups = order
        let flat = groups.flatMap(\.ids)
        let ids = (workspace.selection.contains(id) ? Array(workspace.selection) : [id])
            .sorted { (flat.firstIndex(of: $0) ?? 0) < (flat.firstIndex(of: $1) ?? 0) }
        let tasks = ids.compactMap { store.record("tasks", id: $0) }.filter { !$0.completed }
        guard !tasks.isEmpty else { return nil }
        let priorities = Dictionary(store.tasks.map { ($0.id, $0.priority) }, uniquingKeysWith: { first, _ in first })
        workspace.drag.begin(tasks.map(\.id), order: groups, priorities: priorities)
        return tasks
    }

    /// The List's content as table lines, in the same order. Task lines are drawn by AppKit; the rest keep their views.
    private var appkitLines: [AppKitListLine] {
        var lines: [AppKitListLine] = []
        func line<V: View>(_ id: String, _ kind: AppKitListLine.Kind = .spacer, token: String = "", _ view: @escaping () -> V) {
            let header = kind == .header
            lines.append(AppKitListLine(id: id, kind: kind, token: token, content: {
                AnyView(view().frame(minHeight: header ? 20 : nil).padding(header ? Self.appkitHeaderInsets : Self.appkitLineInsets))
            }))
        }
        func addRow(_ id: String, _ action: @escaping () -> Void) { lines.append(AppKitListLine(id: "add:" + id, kind: .add, add: action)) }
        let signature = (dated ? "c" : "") + (dynamicTypeSize.isAccessibilitySize ? "a" : "") + (density == "compact" ? "" : "r") + (workspace.nestedListReservesDisclosure ? "d" : "")
        func rows(_ tasks: [Record], day: String) {
            for task in workspace.visibleTasks(tasks) {
                lines.append(AppKitListLine(id: day + "\u{1}" + task.id, kind: .task, task: task, day: day, token: signature))
            }
        }
        func overdue(_ tasks: [Record]) {
            let count = tasks.filter(TaskKind.mayComplete).count
            line("header:overdue", .header, token: "\(count)|\(overdueCollapsed)") { overdueHeader(tasks) }
            if !overdueCollapsed { rows(tasks, day: overdueKey) }
            lines.append(AppKitListLine(id: "end:overdue", kind: .spacer, blank: DS.Space.m + DS.Space.s))
        }
        if workspace.scope.usesProductiveWork && store.productiveReading.incomplete {
            line("productiveReview") {
                Label("Some grouped tasks need review. Open their heading in All Tasks.", systemImage: "exclamationmark.circle")
                    .font(DS.Font.taskNote).foregroundStyle(DS.Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("datedGroupedWorkReview")
            }
        }
        if !store.online || store.notice != nil { line("status", token: (store.notice ?? "") + (store.online ? "1" : "0")) { statusRow } }
        if store.syncing && store.tasks.isEmpty && store.lastSync == nil && !store.localMode { line("skeleton") { SkeletonRows().padding(.vertical, DS.Space.m) } }
        if filtered.isEmpty && !dated || datedEmpty { let title = showsClearDay ? "clear-day" : emptyContent.title; line("empty", token: title) { emptyState } }
        if dated {
            let rings = upcomingRings
            let groups = datedEmpty ? [] : dayGroups
            let runs = quietRuns(groups)
            for group in groups {
                if group.0 == "Overdue" {
                    guard !group.1.isEmpty else { continue }
                    overdue(group.1)
                } else if group.0 == Workspace.Placement.evening {
                    guard !group.1.isEmpty || workspace.drag.active else { continue }
                    let key = Workspace.Placement.evening, tasks = group.1
                    let isCollapsed = collapsed(key) && !workspace.drag.active
                    line("header:" + key, .header, token: "\(tasks.count)") { eveningHeader(tasks) }
                    if !isCollapsed {
                        rows(tasks, day: key)
                        line("end:" + key, token: tasks.isEmpty ? "empty" : "") { DayEndRow(day: key, isEmpty: tasks.isEmpty, emptyText: "Nothing for this evening", releaseText: "Release to plan for this evening") }
                        if showsInlineAdd { addRow(key) { beginInlineAdd(day: key) } }
                    }
                } else if let run = runs[group.0] {
                    if let text = run { let first = group.0; line("quiet:" + first, token: text) { quietRunLine(text, first: first) } }
                } else {
                    let day = group.0, tasks = group.1, ring = rings[day]
                    let text = dayHeaderText(day, tasks, ring: ring)
                    let dayOff = ring.map { DayPlan.isDayOff($0, hours: store.workingHours) } ?? false
                    if showsDayHeader(day) {
                        line("header:" + day, .header, token: "\(text.name)|\(text.detail)|\(text.open)|\(dayOff)|\(ring?.segments.isEmpty == false)|\(showsInlineAdd)") { dayHeader(day, tasks, ring: ring) }
                    }
                    rows(tasks, day: day)
                    line("end:" + day, token: tasks.isEmpty ? "empty" : "") { DayEndRow(day: day, isEmpty: tasks.isEmpty) }
                    if showsDayAddRow(tasks) { addRow(day) { beginInlineAdd(day: day) } }
                }
            }
        } else {
            if !overdueTasks.isEmpty { overdue(overdueTasks) }
            for group in (bareEmptyProject ? [] : groups) where scope != .completed || !group.tasks.isEmpty || !group.title.isEmpty {
                if !projectID.isEmpty || !group.title.isEmpty {
                    line("header:" + group.key, .header, token: group.title + "|" + TaskKind.listCountLabel(group.counted ?? group.tasks) + "|\(collapsed(group.key))") { groupHeader(group) }
                }
                guard projectID.isEmpty || !collapsed(group.key) else { continue }
                if group.tasks.isEmpty && group.key.contains(":group:query:") { line("nomatch:" + group.key) { Text("No matching tasks").foregroundStyle(DS.Palette.textSecondary) } }
                rows(group.tasks, day: group.key)
                if scope != .completed && manualOrder {
                    let key = group.key, empty = group.tasks.isEmpty
                    line("end:" + key, token: empty ? "empty" : "") { DayEndRow(day: key, isEmpty: empty, emptyText: "No tasks", releaseText: "Release to move here") }
                }
                if showsInlineAdd { let key = group.key; addRow(key) { beginInlineAdd(groupKey: key) } }
            }
        }
        return lines
    }
    static let rowInsets = EdgeInsets(top: 0, leading: DS.Space.s, bottom: 0, trailing: DS.Space.s)
    /// The selection tag must sit on the outermost row view, after any drag wrapper, or clicks cannot select.
    private func row(_ task: Record) -> some View {
        // SwiftUI builds every row's view value when it diffs the list (all 465 rows of Today on each switch); only the
        // visible rows are ever shown. Wrapping the row keeps that pass cheap: its content is built when the row is.
        LazyListRow { rowContent(task) }
    }
    private func rowContent(_ task: Record) -> some View {
        let intent = rowGestureIntent(task)
        // The reader, not the row content, depends on the selection: a row whose selected state did not change keeps its rendered content.
        return RowSelectionReader(id: task.id) { selected in
            MacSwipeRow(controller: rowSwipe, completed: task.completed, canComplete: TaskKind.mayComplete(task), selected: selected, prepare: {
                guard let intent else { return nil }
                return { command in performRowGesture(command, intent: intent) }
            }) { TaskRowView(task: task, compactDate: dated, selected: selected).equatable().modifier(SomedayMute(task: task)).modifier(FoldAway(active: workspace.lingering[task.id] != nil, towardRing: scope == .today, id: task.id,
                                                                                                                       hue: DS.Palette.project(store.record("projects", id: task.string("project_id"))))) }
        }
        .remoteChangeHighlight(task.id)
        .background(ListScrollRowMarker(id: task.id, handle: nativeList))
        .accessibilityActions { if TaskKind.mayComplete(task) { Button(task.completed ? "Reopen" : "Complete") { if let intent { performRowGesture(.complete, intent: intent) } } } }
        .accessibilityAction(named: "Move to tomorrow") { if let intent { performRowGesture(.tomorrow, intent: intent) } }
        .accessibilityAction(named: store.isInEvening(task) ? "Back to Today" : "Move to This Evening") {
            if store.isInEvening(task) { workspace.removeFromEvening([task.id]) } else if store.canMoveToEvening([task.id]) { workspace.moveToEvening([task.id]) }
        }
        .accessibilityAction(named: "Move to Someday") { if store.canMoveToSomeday([task.id]) { workspace.moveToSomeday([task.id]) } }
        .accessibilityAction(named: "Edit") { if let intent { performRowGesture(.edit, intent: intent) } }
        .accessibilityAction(named: "Delete") { if let intent { performRowGesture(.delete, intent: intent) } }
    }
    private func configureRowSwipes() {
        rowSwipe.reduceMotion = reduceMotion
        rowSwipe.configure(leading: RowGestureAction(rawValue: leadingGesture) ?? .none, trailing: RowGestureAction(rawValue: trailingGesture) ?? .none, fullSwipe: fullSwipe, rightToLeft: gestureLayoutDirection == .rightToLeft)
        rowSwipe.isAvailable = { store.signedIn && workspace.section.key == preferenceKey && workspace.selection.count <= 1 && !workspace.drag.active && !quickAddVisible }
    }
    private func rowGestureIntent(_ task: Record) -> RowGestureIntent? {
        let rootID = task.id
        guard let root = store.activeTask(rootID) else { return nil }
        return RowGestureIntent(task: task, root: root, workspace: WorkspaceBinding(account: store.userID, generation: store.workspaceGeneration))
    }
    private func performRowGesture(_ command: RowGestureCommand, intent: RowGestureIntent) {
        let root = store.activeTask(intent.root.id)
        let current = workspace.hierarchyPresentation ? try? store.selectionRecord(intent.task.id) : workspace.taskRecord(intent.task.id)
        guard store.signedIn, workspace.section.key == preferenceKey, !workspace.drag.active, workspace.selection.count <= 1,
              intent.matches(current, root: root, account: store.userID, generation: store.workspaceGeneration) else { return }
        switch command {
        case .complete: workspace.complete(intent.task)
        case .tomorrow:
            guard !intent.task.completed, let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) else { return }
            if workspace.updateTasks([intent.task.id], fields: TaskPlanner.dayFields(task: intent.task, day: Dates.day(tomorrow)), name: "Reschedule") {
                Feedback.drop(); workspace.confirm("Moved to tomorrow")
            }
        case .edit: workspace.open(intent.task.id)
        case .delete: workspace.delete([intent.task.id])
        }
    }

    private func printableDocument() throws -> PrintDocument {
        if let error = store.filterError(scope) { throw AppFailure(message: error) }
        let sections: [(String, [Record])]
        if !projectID.isEmpty && layoutMode == .board { sections = boardColumns.map { ($0.title, $0.tasks) } }
        else if dated { sections = dayGroups }
        else { sections = (overdueTasks.isEmpty ? [] : [("Overdue", overdueTasks)]) + groups.map { ($0.title, $0.tasks) } }
        let named = sections.map { name, tasks in (name == Workspace.Placement.evening ? "This Evening" : Dates.parse(name)?.formatted(.dateTime.weekday(.wide).day().month(.wide).year()) ?? name, tasks) }
        let detail = Date().formatted(.dateTime.day().month(.wide).year()) + (workspace.search.isEmpty ? "" : " · Search: " + workspace.search) + (priorityFilter == 0 ? "" : " · Priority \(priorityFilter)")
        return try PrintDocument.capture(title: workspace.section == .assigned ? "Assigned to me" : title, subtitle: detail, groups: named, projects: store.allProjects, labels: store.labels, hierarchyRoots: workspace.hierarchyPresentation ? store.tasks : nil, expandOrdinaryChecklists: !workspace.hierarchyFilter, assigneeName: store.assigneeName)
    }
    private var canPrint: Bool { printReview == nil && store.filterError(scope) == nil }
    private func preparePrint() {
        do {
            let document = try printableDocument(), binding = WorkspaceBinding(account: store.userID, generation: store.workspaceGeneration)
            printReview = PrintReviewRequest(document: document, workspace: binding, isCurrent: { (try? printableDocument()) == document })
        } catch { printFailure = error.localizedDescription }
    }
    private func captureWorkflow(_ kind: WorkflowTemplate.Kind, _ source: Record) {
        do { workflowCapture = try WorkflowCaptureRequest(kind: kind, source: source, store: store) }
        catch { store.error = error.localizedDescription }
    }

    // MARK: Menus

    @ViewBuilder private func contextMenu(_ ids: Set<String>) -> some View {
        let targets = ids.isEmpty ? workspace.selection : ids
        let tasks = targets.compactMap { workspace.taskRecord($0) }
        if tasks.isEmpty {
            Button("New Task") { revealQuickAdd() }
        } else {
            if tasks.count == 1, let task = tasks.first { Button("Edit “\(task.title)”") { workspace.open(task.id) } }
            if tasks.count > 1 { Button("Edit \(tasks.count) Tasks…") { workspace.selection = targets; workspace.details.showBatch() }.accessibilityIdentifier("editTasks") }
            Button(tasks.allSatisfy(\.completed) ? "Reopen" : "Complete") { workspace.toggle(targets) }.disabled(!tasks.allSatisfy(TaskKind.mayComplete))
            Divider()
            Menu("Reschedule") {
                Button("Today", systemImage: "sun.max") { workspace.reschedule(targets, to: Dates.day(Date()), label: "today") }
                Button("Tomorrow", systemImage: "sunrise") { workspace.reschedule(targets, to: Dates.day(Calendar.current.date(byAdding: .day, value: 1, to: Date())!), label: "tomorrow") }
                Button("This Weekend", systemImage: "beach.umbrella") { if let day = store.datePhraseDay("this weekend") { workspace.reschedule(targets, to: Dates.day(day), label: "the weekend") } }.disabled(store.datePhrasePreferences == nil)
                Button("Next Week", systemImage: "calendar.badge.clock") { if let day = store.datePhraseDay("next week") { workspace.reschedule(targets, to: Dates.day(day), label: "next week") } }.disabled(store.datePhrasePreferences == nil)
                Button("Pick a Date…", systemImage: "calendar") { workspace.selection = targets; bulkDate = Date(); bulkDatePicker = true }
                Divider()
                Button("Remove Date", systemImage: "calendar.badge.minus") { workspace.reschedule(targets, to: nil, label: "") }
            }
            if store.canMoveToEvening(targets) { Button("This Evening", systemImage: "moon.fill") { workspace.moveToEvening(targets) }.accessibilityIdentifier("moveToEvening") }
            if tasks.allSatisfy({ store.isInEvening($0) }) { Button("Back to Today", systemImage: "sun.max") { workspace.removeFromEvening(targets) }.accessibilityIdentifier("backToToday") }
            if store.canMoveToSomeday(targets) { Button("Move to Someday", systemImage: "moon.zzz") { workspace.moveToSomeday(targets) }.accessibilityIdentifier("moveToSomeday") }
            if tasks.count == 1, let task = tasks.first, store.isHabit(task) || store.canTrackHabit(task) {
                let tracked = store.isHabit(task)
                Button(tracked ? "Stop Tracking Habit" : "Track as Habit", systemImage: "circle.hexagongrid") { workspace.run(tracked ? "Stop Tracking Habit" : "Track as Habit") { _ = store.setHabit(task, tracked: !tracked) } }.accessibilityIdentifier("trackHabit")
            }
            Button("Edit Deadlines…", systemImage: "flag.checkered") { workspace.editDeadlines(targets) }.accessibilityIdentifier("bulkDeadlines")
            Button("Edit Estimates…", systemImage: "hourglass") { workspace.editEstimates(targets) }.accessibilityIdentifier("bulkEstimates")
            if store.hasSharedTaskSelection(targets) {
                Button("Assign Shared Tasks…", systemImage: "person.crop.circle.badge.checkmark") { workspace.assignSharedSelection(targets) }.accessibilityIdentifier("bulkAssignShared")
                Button("Edit Shared Labels…", systemImage: "tag") { workspace.editSharedLabels(targets) }.accessibilityIdentifier("bulkSharedLabels")
            }
            Menu("Move to") {
                Button("Inbox", systemImage: "tray") { workspace.move(targets, toProject: "") }
                ForEach(store.projects) { project in Button(project.name, systemImage: "folder") { workspace.move(targets, toProject: project.id) } }
            }
            Menu("Priority") { ForEach(1...4, id: \.self) { n in Button(n == 4 ? "None" : "Priority \(n)", systemImage: "flag") { workspace.setPriority(targets, n) } } }
            Button("Duplicate", systemImage: "doc.on.doc") { workspace.duplicate(targets) }
            if tasks.count == 1, let task = tasks.first {
                Button("Save as Template…", systemImage: "square.stack.3d.up") { captureWorkflow(.task, task) }
                    .accessibilityIdentifier("captureTaskTemplate")
            }
            if tasks.count == 1, let task = tasks.first {
                Button("Copy Title", systemImage: "doc.on.clipboard") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(task.title + (task.string("description").isEmpty ? "" : "\n" + task.string("description")), forType: .string) }
            }
            Divider()
            Button(tasks.count == 1 ? "Delete" : "Delete \(tasks.count) Tasks", systemImage: "trash", role: .destructive) { workspace.delete(targets) }
        }
    }

    /// A command from the list toolbar's View menu or New task button.
    private func perform(_ command: ListToolbarCommands.Command) {
        switch command {
        case .newTask: revealQuickAdd()
        case .print: preparePrint()
        case .editFilter: if case .saved(let id) = scope { filterEditor = store.record("saved_views", id: id) }
        case .editProject: projectEditor = store.record("projects", id: projectID)
        case .saveProjectTemplate: if let project = store.record("projects", id: projectID) { captureWorkflow(.project, project) }
        case .sections: sectionsEditor = true
        case .collaborators: collaborationProject = store.record("projects", id: projectID)
        }
    }
}

/// Content reads best in a bounded column centered in the window, the way Todoist lays out its lists.
enum ReadingColumn { static let width: CGFloat = DS.Size.contentMaxWidth }

/// A brief confirmation at the foot of the list. It never blocks; it just names what happened and offers Undo.
struct ConfirmationBar: View {
    @Environment(Store.self) private var store
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let confirmation: Confirmation
    @State private var sparkle = false
    var body: some View {
        HStack(spacing: DS.Space.m) {
            if let tint = confirmation.tint {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(tint).id(confirmation.id).transition(.iconSwap).accessibilityHidden(true)
                Text(confirmation.message).fontWeight(.semibold).lineLimit(1).id(confirmation.id).transition(.textSwap)
                Text(confirmation.celebration ?? "").foregroundStyle(DS.Palette.textSecondary).lineLimit(1)
            } else if confirmation.celebration != nil {
                Image(systemName: "sparkles").foregroundStyle(DS.Palette.accent)
                    .scaleEffect(sparkle ? 1 : 0.4).rotationEffect(.degrees(sparkle || reduceMotion ? 0 : -20))
                    .symbolEffect(.bounce, options: .nonRepeating, isActive: sparkle && !reduceMotion)
                    .id(confirmation.id).transition(.iconSwap)
                    .onAppear { if reduceMotion { sparkle = true } else { withAnimation(Motion.settle) { sparkle = true } } }
                    .accessibilityHidden(true)
                Text(confirmation.message).fontWeight(.semibold).lineLimit(1).id(confirmation.id).transition(.textSwap)
                Text(confirmation.celebration ?? "").foregroundStyle(DS.Palette.textSecondary).lineLimit(1)
            } else {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.Palette.accent).id(confirmation.id).transition(.iconSwap)
            Text(confirmation.message).lineLimit(1).id(confirmation.id).transition(.textSwap)
            }
            Spacer()
            if confirmation.undoable, let request = confirmation.historyRequest, store.canApplyHistory(request) {
                Button("Undo") { workspace.undoFromConfirmation(request, confirmationID: confirmation.id) }.buttonStyle(.plain).foregroundStyle(DS.Palette.accent).pointerStyle(.link).accessibilityIdentifier("undoConfirmation")
                Text("⌘Z").foregroundStyle(DS.Palette.textTertiary)
            }
        }
        .font(DS.Font.taskNote)
        .padding(.horizontal, DS.Space.m).padding(.vertical, DS.Space.s)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("confirmationToast")
        .onHover { workspace.confirmationHovering = $0 }
        .onDisappear { workspace.confirmationHovering = false }
        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        .task(id: confirmation.id) {
            guard NSApp.isActive, NSWorkspace.shared.isVoiceOverEnabled else { return }
            // A removed row can announce “no row selected”; keep the action's result audible.
            var announcement = AttributedString(confirmation.message + (confirmation.celebration.map { ", " + $0 } ?? ""))
            announcement.accessibilitySpeechAnnouncementPriority = .high
            AccessibilityNotification.Announcement(announcement).post()
        }
    }
}

/// Graphical date picker for rescheduling several tasks at once.
struct DatePickSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var date: Date
    let count: Int
    var verb = "Reschedule"
    let confirm: () -> Void
    var body: some View {
        VStack(spacing: DS.Space.l) {
            Text("Pick a date").font(.headline)
            DatePicker("Date", selection: $date, displayedComponents: .date).datePickerStyle(.graphical).labelsHidden()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(count == 1 ? "\(verb) Task" : "\(verb) \(count) Tasks") { confirm(); dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
        }
        .padding(DS.Space.xl).frame(width: 320)
    }
}

/// Each app owns this native presentation. Suggestions are explicit draft choices;
/// the normal parser, Save and durable queue remain the authority for task changes.
struct QuickReferenceCompletionModifier: ViewModifier {
    @Binding var text: String
    @Binding var selection: TextSelection?
    @Binding var choices: [String: String]
    @Binding var declined: Set<String>
    let context: QuickEntryContext
    let focused: Bool
    var task = Record()
    var excluded: Set<String> = []
    var onChoose: () -> Void = {}
    var submit: () -> Void = {}
    var submitsFromKeyboard = false
    /// Where the caret is, when the field's owner reads it from the AppKit field editor instead of a SwiftUI `TextSelection`
    /// (Quick Add: a SwiftUI selection binding re-applied a stale caret while typing fast and transposed letters).
    var fieldSelection: (() -> NSRange?)? = nil
    var placeCaret: ((Int) -> Void)? = nil
    @State private var optionListHeight: CGFloat = 44
    @State private var highlighted = 0
    @State private var dismissedText: String?
    private var completion: QuickEntryCompletion {
        var c = context; c.referenceChoices = choices
        var caret: Int?
        if let fieldSelection {
            if let range = fieldSelection() {
                guard range.length == 0, range.location <= text.utf16.count else { return QuickEntryCompletion("") }
                caret = range.location
            }
        } else if let selection {
            guard selection.isInsertion, case .selection(let range) = selection.indices,
                  range.lowerBound <= text.endIndex, let index = range.lowerBound.samePosition(in: text.utf16) else { return QuickEntryCompletion("") }
            caret = text.utf16.distance(from: text.utf16.startIndex, to: index)
        }
        var result = QuickEntryCompletion(text, caretUTF16: caret, context: c, task: task, disabled: declined)
        result.options.removeAll { excluded.contains($0.group) }
        return result
    }
    /// Event-time check (key presses, submit). `body` decides from the menu it already computed, so one render parses once.
    private var visible: Bool { focused && dismissedText != text && completion.range != nil }
    func body(content: Content) -> some View {
        let menu = completion
        let isVisible = focused && dismissedText != text && menu.range != nil
        return VStack(alignment: .leading, spacing: DS.Space.s) {
            content
            if isVisible {
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    HStack {
                        Text(menu.prompt).font(DS.Font.chip).foregroundStyle(DS.Palette.textSecondary)
                        Spacer()
                        Button { keepLiteral() } label: {
                            Image(systemName: "xmark").font(.system(size: 12, weight: .semibold) /* SF Symbol optical size */).frame(width: 44, height: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("Keep suggestion as text").accessibilityIdentifier("dismissReferenceSuggestions")
                    }
                    if menu.options.isEmpty {
                        Text("No matches. Keep typing, or choose from the field controls.").font(DS.Font.taskMeta).foregroundStyle(DS.Palette.textSecondary).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("referenceNoMatches")
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(spacing: DS.Space.xxs) {
                                    ForEach(menu.options) { option in
                                        QuickReferenceOptionRow(option: option, highlighted: menu.options.firstIndex(of: option) == highlighted) { choose(option) }.id(option.id)
                                    }
                                }
                                .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { optionListHeight = $0 }
                            }.frame(height: min(190, max(44, optionListHeight))).scrollIndicators(.visible).accessibilityIdentifier("referenceSuggestionList")
                                .onChange(of: highlighted) { _, value in
                                    if menu.options.indices.contains(value) { proxy.scrollTo(menu.options[value].id, anchor: .center) }
                                }
                        }
                    }
                }.padding(DS.Space.s).background(DS.Palette.accent.opacity(0.04), in: RoundedRectangle(cornerRadius: DS.Radius.l, style: .continuous))
            }
        }
        .onSubmit {
            if isVisible, menu.options.indices.contains(highlighted) { choose(menu.options[highlighted]) }
            else { submit() }
        }
        .onChange(of: text) { old, new in
            if focused, let caret = QuickReferenceCompletion.returnInsertion(before: old, after: new) {
                var c = context; c.referenceChoices = choices
                var previous = QuickEntryCompletion(old, caretUTF16: caret, context: c, task: task, disabled: declined)
                previous.options.removeAll { excluded.contains($0.group) }
                if dismissedText != old, previous.options.indices.contains(highlighted) {
                    choose(previous.options[highlighted], using: previous, input: old)
                } else if submitsFromKeyboard {
                    text = old
                    if let placeCaret { placeCaret(caret) }
                    else if let point = Range(NSRange(location: caret, length: 0), in: text)?.lowerBound { selection = TextSelection(insertionPoint: point) }
                    submit()
                }
            }
            highlighted = 0; dismissedText = nil
        }
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.return) {
            if isVisible, !menu.options.isEmpty { return acceptHighlighted() }
            if focused && submitsFromKeyboard { submit(); return .handled }
            return .ignored
        }
        .onKeyPress(.tab) { acceptHighlighted() }
        .onKeyPress(.escape) {
            guard visible else { return .ignored }; keepLiteral(); return .handled
        }
    }
    private func keepLiteral() { declined.formUnion(completion.literalGroups); dismissedText = text }
    private func move(_ delta: Int) -> KeyPress.Result {
        guard visible, !completion.options.isEmpty else { return .ignored }
        highlighted = (highlighted + delta + completion.options.count) % completion.options.count
        return .handled
    }
    private func acceptHighlighted() -> KeyPress.Result {
        guard visible, completion.options.indices.contains(highlighted) else { return .ignored }
        choose(completion.options[highlighted]); return .handled
    }
    private func choose(_ option: QuickReferenceCompletion.Option, using candidate: QuickEntryCompletion? = nil, input: String? = nil) {
        guard let result = (candidate ?? completion).choosing(option, in: input ?? text) else { return }
        if !option.createsLabel, ["project_id", "section_id", "labels", "assigned_to"].contains(option.group) { choices[option.reference] = option.recordID }
        declined.remove(option.group)
        if option.group == "reminder_specs" {
            let accepted = QuickEntry(result.text, context: context, task: task)
            for token in accepted.tokens where token.text.lowercased() == option.reference && token.group.hasPrefix("reminder_specs:") { declined.remove(token.group) }
        }
        text = result.text
        // Native text storage updates after the binding. Apply the caret on the
        // next main-loop turn so that update cannot restore the old insertion point.
        DispatchQueue.main.async {
            guard text == result.text else { return }
            if let placeCaret { placeCaret(result.caretUTF16); return }
            guard let caret = Range(NSRange(location: result.caretUTF16, length: 0), in: text)?.lowerBound else { return }
            selection = TextSelection(insertionPoint: caret)
        }
        onChoose()
    }
    private func symbol(_ group: String) -> String {
        switch group { case "project_id": return "folder"; case "section_id": return "rectangle.stack"; case "assigned_to": return "person.crop.circle"; case "due_date": return "calendar"; case "due_time": return "clock"; case "recurrence": return "repeat"; case "reminder_specs": return "bell"; default: return "tag" }
    }
}

extension View {
    func referenceCompletions(text: Binding<String>, selection: Binding<TextSelection?>, choices: Binding<[String: String]>, declined: Binding<Set<String>>, context: QuickEntryContext, focused: Bool, task: Record = Record(), excluded: Set<String> = [], onChoose: @escaping () -> Void = {}, submit: @escaping () -> Void = {}, submitsFromKeyboard: Bool = false, fieldSelection: (() -> NSRange?)? = nil, placeCaret: ((Int) -> Void)? = nil) -> some View {
        modifier(QuickReferenceCompletionModifier(text: text, selection: selection, choices: choices, declined: declined, context: context, focused: focused, task: task, excluded: excluded, onChoose: onChoose, submit: submit, submitsFromKeyboard: submitsFromKeyboard, fieldSelection: fieldSelection, placeCaret: placeCaret))
    }
}


private struct QuickReferenceOptionRow: View {
    let option: QuickReferenceCompletion.Option
    let highlighted: Bool
    let choose: () -> Void
    var body: some View {
        Button(action: choose) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: symbol).font(.system(size: DS.Size.iconL, weight: .medium)).foregroundStyle(DS.Palette.accent).frame(width: DS.Space.xxl).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Text(option.name).font(DS.Font.chip).fixedSize(horizontal: false, vertical: true)
                    Text(option.detail).font(DS.Font.taskMeta).foregroundStyle(DS.Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if highlighted { Image(systemName: "return").font(.system(size: DS.Size.iconS, weight: .medium)).foregroundStyle(DS.Palette.textSecondary).frame(width: DS.Space.xl).accessibilityHidden(true) }
            }.padding(.horizontal, DS.Space.m).padding(.vertical, DS.Space.s).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                .background(highlighted ? DS.Palette.accent.opacity(0.09) : Color.clear, in: RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous))
        }.buttonStyle(.plain).accessibilityIdentifier("referenceSuggestion-" + option.id)
            .accessibilityLabel(option.name + ", " + option.detail)
            .accessibilityHint("Use this result in the task")
    }
    private var symbol: String {
        switch option.group { case "project_id": return "folder"; case "section_id": return "rectangle.stack"; case "assigned_to": return "person.crop.circle"; case "due_date": return "calendar"; case "due_time": return "clock"; case "recurrence": return "repeat"; case "reminder_specs": return "bell"; default: return "tag" }
    }
}

/// Today's fold flight (round 3): the strips draw above the list and rows find their ring segment through the environment.
private struct TodayFoldFlight: ViewModifier {
    var enabled: Bool
    var flight: FoldFlight
    func body(content: Content) -> some View {
        content
            .overlay { if enabled { FoldFlightLayer(model: flight) } }
            .environment(\.foldFlight, enabled ? flight : nil)
    }
}

/// "Overdue 1" in crimson, collapsible. "Reschedule" sits on the right of the header, always visible.
private struct OverdueHeader: View {
    var count: Int
    var collapsed: Bool
    var toggle: () -> Void
    var reschedule: (() -> Void)?
    @State private var hovering = false
    var body: some View {
        HStack(spacing: DS.Space.s) {
            Button(action: toggle) {
                HStack(spacing: DS.Space.s) {
                    ListGroupHeader(title: count == 0 ? "Earlier" : "Overdue", count: count, alert: count > 0)
                    if collapsed || hovering { Image(systemName: collapsed ? "chevron.right" : "chevron.down").font(DS.Font.badge).foregroundStyle(DS.Palette.textTertiary) }
                }.contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(count == 0 ? "Earlier dates" : "Overdue, \(count) \(count == 1 ? "task" : "tasks")")
            .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
            .accessibilityIdentifier("overdueToggle")
            Spacer(minLength: 0)
            if let reschedule {
                Button("Reschedule", action: reschedule)
                    .buttonStyle(.plain).font(DS.Font.taskMeta.weight(.medium)).foregroundStyle(DS.Palette.dateOverdue)
                    .pointerStyle(.link)
                    .help("Spread overdue tasks over your next working days")
                    .accessibilityIdentifier("rescheduleSmartly")
            }
        }
        .contentShape(.rect)
        .onHover { hovering = $0 }
    }
}

/// Commands from the list toolbar to the list on screen. The toolbar stays in place across section switches (rebuilding
/// its items cost about 80 ms per switch); the list registers while it is shown, like `TaskPrintCommand`.
@MainActor @Observable final class ListToolbarCommands {
    enum Command { case newTask, print, editFilter, editProject, saveProjectTemplate, sections, collaborators }
    @ObservationIgnored private var owner: UUID?
    @ObservationIgnored private var handler: ((Command) -> Void)?
    func install(owner: UUID, handler: @escaping (Command) -> Void) { self.owner = owner; self.handler = handler }
    func remove(owner: UUID) {
        // An outgoing list can disappear after the incoming list registers.
        guard self.owner == owner else { return }
        self.owner = nil; handler = nil
    }
    func send(_ command: Command) { handler?(command) }
}

/// The "+" that ends every Upcoming day header (design review phase 12, item 7): the 12 pt crimson plus of the "New task" row,
/// always visible, in a 24 pt square hit area that ends on the header's trailing edge, where "Reschedule" ends. The header
/// line keeps its height.
struct DayAddButton: View {
    let label: String
    let identifier: String
    let action: () -> Void
    /// The hit area and hover fill: 24 pt square (the review's figure; one-off control geometry, not spacing).
    static let side: CGFloat = 24
    /// The glyph's box: `plus` at 12 pt semibold draws about 12 pt wide.
    static let glyph: CGFloat = 12
    var body: some View {
        Button(action: action) {
            Image(systemName: "plus").font(.system(size: Self.glyph, weight: .semibold)) // exact optical size, as InlineNewTaskRow
                .frame(width: Self.side, height: Self.side)
        }
        .buttonStyle(DayAddButtonStyle())
        .pointerStyle(.link)
        .help(label).accessibilityLabel(label).accessibilityIdentifier(identifier)
        // Lay out as the glyph alone above, below and before it, so the square adds nothing to the line's height and the
        // figure sits `DS.Space.s` from the glyph. The square's trailing edge is the header's: the list clips there, so an
        // overhang past it could be neither drawn nor clicked.
        .padding(.vertical, -(Self.side - Self.glyph) / 2).padding(.leading, -(Self.side - Self.glyph) / 2)
    }
}

/// Hover: ink at 5% (6% dark). Pressed: ink at 9% (11% dark), the values `AppKitAddCell` uses. The glyph never changes.
private struct DayAddButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Surface(configuration: configuration) }
    private struct Surface: View {
        let configuration: Configuration
        @State private var hovering = false
        var body: some View {
            configuration.label
                .foregroundStyle(Color.brandCrimson)
                .background(RoundedRectangle(cornerRadius: DS.Radius.s, style: .continuous)
                    .fill(configuration.isPressed ? DS.Palette.pressedFill : hovering ? DS.Palette.hoverFill : Color.clear))
                .contentShape(.rect)
                .onHover { hovering = $0 }
        }
    }
}

/// The "New task" line at the end of a list or section in the SwiftUI List (the AppKit table draws its own, `AppKitAddCell`).
struct InlineNewTaskRow: View {
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Space.s) {
                Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.brandCrimson).frame(width: DS.Space.xxxl)
                Text("New task").foregroundStyle(DS.Palette.textSecondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Space.xs).frame(minHeight: DS.Size.rowMinHeight).contentShape(.rect)
            .background(RoundedRectangle(cornerRadius: DS.Radius.s, style: .continuous).fill(hovering ? DS.Palette.hoverFill : Color.clear))
        }
        .buttonStyle(.plain).onHover { hovering = $0 }.pointerStyle(.link)
        .accessibilityLabel("New task").accessibilityIdentifier("addTaskInline")
    }
}

/// The labelled "+ New Task" capsule (design review mac-task-ui, B1): crimson text on a light crimson tint, one primary
/// action. Under `roundWidth` points of window it is a round "+" (never the overflow menu).
struct NewTaskToolbarButton: View {
    /// Below this window width the capsule becomes a round "+".
    static let roundWidth: CGFloat = 700
    let compact: Bool
    var help = "New task (⌘N)"
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            if compact { Image(systemName: "plus").fontWeight(.semibold).accessibilityLabel("New Task") }
            else { Label("New Task", systemImage: "plus").labelStyle(.titleAndIcon) }
        }
        .buttonStyle(NewTaskCapsuleStyle(round: compact))
        .help(help).accessibilityIdentifier("addTask")
    }
}

private struct NewTaskCapsuleStyle: ButtonStyle {
    let round: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body, weight: .semibold))
            .foregroundStyle(Color(brand: Brand.crimsonOnTint))
            .padding(.horizontal, round ? 0 : DS.Space.m).padding(.vertical, DS.Space.xs)
            .frame(width: round ? 28 : nil, height: 28)
            .background(Capsule().fill(Color(brand: Brand.crimson, opacity: configuration.isPressed ? 0.20 : 0.12, darkOpacity: configuration.isPressed ? 0.28 : 0.18)))
            .contentShape(Capsule())
    }
}

/// The Details (ⓘ) button at the trailing edge: it opens the details popover for the selection (the batch editor for
/// several tasks, with the count on a badge), dimmed while nothing is selected. It is no longer a pane toggle.
private struct DetailsToolbarButton: View {
    @Environment(Workspace.self) private var workspace
    var body: some View {
        let count = workspace.actionSelection.count
        let details = workspace.details
        Toggle(isOn: Binding(get: { details.isShown }, set: { on in if on { details.showSelection() } else { details.close() } })) {
            Label("Details", systemImage: "info.circle")
        }
        .toggleStyle(.button)
        .disabled(count == 0)
        .background(DetailsAnchor(presenter: details))
        .overlay(alignment: .topTrailing) {
            if count > 1 {
                Text("\(count)").font(.system(size: 9, weight: .bold).monospacedDigit()).foregroundStyle(Color(brand: Brand.onCrimsonFill))
                    .padding(.horizontal, 4).frame(minWidth: 14, minHeight: 14)
                    .background(Capsule().fill(DS.Palette.accentFill)).offset(x: 0, y: 0).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .help(count == 0 ? "Select a task to see its details" : "Show details (⌥⌘I)")
        .accessibilityLabel(count > 1 ? "Details, \(count) tasks" : "Details").accessibilityIdentifier("detailsButton")
    }
}

/// The list's toolbar: View ⌄, the search field, the labelled New Task capsule and Details at the trailing edge (design
/// review mac-task-ui). Everything else is in the View menu here, the menu bar (File, Task, View, Window) and the sidebar
/// foot. Applied outside the detail column's per-section identity, so its items are updated, not recreated, when the
/// section changes.
struct ListToolbar: ViewModifier {
    @Environment(Workspace.self) private var workspace
    @Environment(ListToolbarCommands.self) private var commands
    /// The window's width; under `NewTaskToolbarButton.roundWidth` the New Task capsule is a round "+".
    var windowWidth: CGFloat = 0
    /// Sections shown by `TaskListView`; the others bring their own toolbars.
    static func showsList(_ section: SidebarItem) -> Bool { section != .someday && section != .habits && section != .calendar }
    func body(content: Content) -> some View {
        let list = Self.showsList(workspace.section)
        let compact = windowWidth > 0 && windowWidth < NewTaskToolbarButton.roundWidth
        content
            .toolbar {
                if list {
                    // An empty principal item keeps the list's controls at the trailing edge now that the toolbar shows no title.
                    if #available(macOS 26.0, *) {
                        ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }.sharedBackgroundVisibility(.hidden)
                    } else {
                        ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
                    }
                    ToolbarItem(placement: .primaryAction) { ListViewOptionsMenu(scope: workspace.scope, preferenceKey: workspace.section.key) }
                    if #available(macOS 26.0, *) {
                        DefaultToolbarItem(kind: .search, placement: .primaryAction)
                        // The capsule draws its own tint, so the system's shared glass behind it is off.
                        ToolbarItem(placement: .primaryAction) { NewTaskToolbarButton(compact: compact) { commands.send(.newTask) } }.sharedBackgroundVisibility(.hidden)
                    } else {
                        ToolbarItem(placement: .primaryAction) { NewTaskToolbarButton(compact: compact) { commands.send(.newTask) } }
                    }
                    ToolbarItem(placement: .primaryAction) { DetailsToolbarButton() }
                }
            }
            .toolbar(removing: list ? .title : nil)
    }
}

/// The View ⌄ menu: sort, filter, layout and list actions for the section on screen.
private struct ListViewOptionsMenu: View {
    @Environment(Store.self) private var store
    @Environment(Workspace.self) private var workspace
    @Environment(ListToolbarCommands.self) private var commands
    @Environment(\.startInboxReview) private var startInboxReview
    let scope: TaskScope
    let preferenceKey: String
    @AppStorage("defaultView") private var defaultView = "today"
    /// Device-local, so the shared view-preference rows keep their schema.
    @AppStorage("showBlockedTasks.today") private var showBlockedToday = false
    @AppStorage("showBlockedTasks.upcoming") private var showBlockedUpcoming = false
    private var showBlockedBinding: Binding<Bool>? {
        switch scope { case .today: return $showBlockedToday; case .upcoming: return $showBlockedUpcoming; default: return nil }
    }
    private var projectID: String { if case .project(let id) = scope { return id }; return "" }
    private var isStarterProject: Bool { if case .project(let id) = scope { return store.isStarterProject(id) }; return false }
    /// The starter project keeps finished tasks in place, so the list keeps teaching.
    private var showCompleted: Bool { get { isStarterProject || store.viewValue(scope, field: "include_completed", fallback: .bool(false)).flag } nonmutating set { store.setViewValue(scope, field: "include_completed", value: .bool(newValue)) } }
    private var priorityFilter: Int { get { store.viewValue(scope, field: "priority_filter", fallback: .number(0)).integer } nonmutating set { store.setViewValue(scope, field: "priority_filter", value: .number(Double(newValue))) } }
    private var sortBy: String { get { store.viewValue(scope, field: "sort_by", fallback: .string("manual")).text } nonmutating set { store.setViewValue(scope, field: "sort_by", value: .string(newValue)) } }
    /// "priority" was a sort option before bands became the default order; treat a stored value as default.
    private var manualOrder: Bool { sortBy == "manual" || sortBy == "priority" }
    private var storedLayout: String { get { store.viewValue(scope, field: "layout", fallback: .string("list")).text } nonmutating set { store.setViewValue(scope, field: "layout", value: .string(newValue)) } }
    private var layoutMode: TaskLayout { TaskLayout.resolved(storedLayout, for: scope) }
    var body: some View {
            Menu {
                if scope == .inbox { Button("Review Inbox…", systemImage: "tray") { startInboxReview(.five) }.accessibilityIdentifier("reviewInbox") }
                if scope == .today { Button("Plan Your Day…", systemImage: "sparkles") { workspace.planning = .day }.accessibilityIdentifier("planButton") }
                if scope == .upcoming {
                    Button("Review This Week…", systemImage: "sparkles") { workspace.planning = .week }.disabled(workspace.planQueue(.week).isEmpty).accessibilityIdentifier("planButton")
                }
                if scope == .inbox || scope == .today || scope == .upcoming { Divider() }
                Button("Print or Export…", systemImage: "printer") { commands.send(.print) }.disabled(store.filterError(scope) != nil).accessibilityIdentifier("openPrintReview")
                if store.teamTaskMovesAvailable { Button("Recent Shared Task Moves", systemImage: "arrow.left.arrow.right") { workspace.teamTaskMove = TeamTaskMoveRequest() }.accessibilityIdentifier("openRecentTeamTaskMoves") }
                Divider()
                Button(store.isFavorite(scope) ? "Remove Favorite" : "Add Favorite", systemImage: "star") { store.toggleFavorite(scope) }.accessibilityIdentifier("toggleFavorite")
                if case .saved = scope { Button("Edit Filter…") { commands.send(.editFilter) } }
                Button(defaultView == preferenceKey ? "Default View ✓" : "Make Default View", systemImage: "house") { defaultView = preferenceKey }
                Menu("Filter") {
                Toggle("Show Completed", isOn: Binding(get: { showCompleted }, set: { showCompleted = $0 }))
                if let showBlocked = showBlockedBinding { Toggle("Show Blocked Tasks", isOn: showBlocked).accessibilityIdentifier("viewShowBlocked") }
                Picker("Priority", selection: Binding(get: { priorityFilter }, set: { priorityFilter = $0 })) { Text("All Priorities").tag(0); ForEach(1...4, id: \.self) { Text("Priority \($0)").tag($0) } }
                }
                Picker("Sort", selection: Binding(get: { manualOrder ? "manual" : sortBy }, set: { sortBy = $0 })) { Text("Default Order").tag("manual"); Text("Due Date").tag("date"); Text("Title").tag("title"); Text("Deadline").tag("deadline"); Text("Estimate").tag("duration") }
                let layouts = TaskLayout.available(for: scope)
                if layouts.count > 1 { LayoutPicker(layouts: layouts, selection: Binding(get: { layoutMode }, set: { storedLayout = $0.rawValue })) }
                if !projectID.isEmpty {
                    Divider()
                    Button("Edit Project…", systemImage: "pencil") { commands.send(.editProject) }
                    if store.record("projects", id: projectID) != nil {
                        Button("Save as Template…", systemImage: "square.stack.3d.up") { commands.send(.saveProjectTemplate) }
                            .accessibilityIdentifier("captureProjectTemplate")
                    }
                    Button("Sections…", systemImage: "rectangle.split.3x1") { commands.send(.sections) }
                    Button("Collaborators…", systemImage: "person.2") { commands.send(.collaborators) }.disabled(store.localMode)
                }
            } label: { Label("View", systemImage: "line.3.horizontal.decrease") }
                .labelStyle(.titleAndIcon)
                .help("Sort, filter, layout and list actions").accessibilityLabel("View options").accessibilityIdentifier("viewOptionsMenu")
    }
}

/// Today's ring reads every task (about 15 ms with 2,000 tasks) and the header asks for it on each visit and each body
/// pass. The ring depends only on the tasks, the calendar events, the working hours and the day, so it is kept until
/// one of those changes.
@MainActor enum TodayRingMemo {
    private struct Key: Equatable { var store: ObjectIdentifier; var account: String; var generation: UUID; var revision: Int; var events: [PlannerEvent]; var hours: JSON; var day: String; var timeZone: TimeZone }
    private static var cached: (key: Key, ring: TodayRing)?
    static func ring(store: Store, events: [PlannerEvent], on now: Date) -> TodayRing {
        let calendar = Calendar.current
        let key = Key(store: ObjectIdentifier(store), account: store.userID, generation: store.workspaceGeneration, revision: store.taskRevision, events: events, hours: store.workingHoursDocument, day: TaskPlanner.dayKey(now, calendar: calendar), timeZone: calendar.timeZone)
        if let cached, cached.key == key { return cached.ring }
        let ring = DayPlan.todayRing(store.tasks, events: events, on: now, hours: store.workingHours, calendar: calendar)
        cached = (key, ring)
        return ring
    }
}
