import SwiftUI
import AppKit

struct ProjectColumn: Identifiable {
    /// The drop key: a project group key, a day, `project:<id>` or an overdue list key.
    var id: String
    /// What the column's Add button hands back (a section id, a day, or a project id).
    var sectionID: String
    var title: String
    var subtitle: String? = nil
    var tasks: [Record]
    /// The Overdue column of Upcoming holds only late work, so a nested Overdue band would repeat it.
    var groupsOverdue = true
    var receivesDrops = true
}

struct ProjectBoard: View {
    /// The board's leading and trailing inset. The page title above takes the same inset, so it starts on the first column's edge.
    static let horizontalInset = DS.Space.xl
    /// One-off board geometry: a column is 280 pt wide whatever the window.
    static let columnWidth: CGFloat = 280
    @Environment(Workspace.self) private var workspace
    let columns: [ProjectColumn]
    var identifier = "projectBoard"
    var moveMenuTitle = "Move to Section"
    var compactDate = false
    var showsProject = true
    var canDrag: (Record) -> Bool = { _ in true }
    let add: (ProjectColumn) -> Void
    private var order: [(day: String, ids: [String])] { columns.map { ($0.id, $0.tasks.map(\.id)) } }
    private var selectedColumn: String? {
        guard workspace.selection.count == 1, let selected = workspace.selection.first else { return nil }
        let root = selected
        return columns.first { $0.tasks.contains(where: { $0.id == root }) }?.id
    }
    var body: some View {
        ScrollViewReader { proxy in
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: DS.Space.l) {
                ForEach(columns) { column in
                    BoardColumn(column: column, order: order, moveMenuTitle: moveMenuTitle, compactDate: compactDate, showsProject: showsProject, canDrag: canDrag, destinations: columns.filter(\.receivesDrops), add: { add(column) })
                        .frame(width: Self.columnWidth).id(column.id)
                }
            }.padding(.horizontal, Self.horizontalInset).padding(.bottom, DS.Space.m)
            .background(BoardEdgeScroller(active: workspace.drag.active))
        }.accessibilityIdentifier(identifier)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in
            reveal(selectedColumn, using: proxy)
        }
        .onChange(of: selectedColumn) { _, column in reveal(column, using: proxy) }
        }
    }
    private func reveal(_ column: String?, using proxy: ScrollViewProxy) {
        guard let column else { return }
        Task { @MainActor in
            await Task.yield()
            proxy.scrollTo(column, anchor: .trailing)
        }
    }
}

private struct BoardColumn: View {
    @FocusState private var taskListFocused: Bool
    @Environment(Workspace.self) private var workspace
    let column: ProjectColumn
    let order: [(day: String, ids: [String])]
    let moveMenuTitle: String
    let compactDate: Bool
    let showsProject: Bool
    let canDrag: (Record) -> Bool
    let destinations: [ProjectColumn]
    let add: () -> Void
    @AppStorage("mac.collapsedProjectSections") private var collapsedSections = ""
    private var collapsed: Bool { collapsedSections.split(separator: "\n").contains(Substring(column.id)) }
    private func toggleCollapsed() {
        var keys = Set(collapsedSections.split(separator: "\n").map(String.init))
        if !keys.insert(column.id).inserted { keys.remove(column.id) }
        collapsedSections = keys.sorted().joined(separator: "\n")
    }
    @AppStorage private var overdueCollapsed: Bool
    init(column: ProjectColumn, order: [(day: String, ids: [String])], moveMenuTitle: String, compactDate: Bool, showsProject: Bool, canDrag: @escaping (Record) -> Bool, destinations: [ProjectColumn], add: @escaping () -> Void) {
        self.column = column; self.order = order; self.moveMenuTitle = moveMenuTitle; self.compactDate = compactDate; self.showsProject = showsProject; self.canDrag = canDrag; self.destinations = destinations; self.add = add
        _overdueCollapsed = AppStorage(wrappedValue: false, "mac.board.\(column.id).overdueCollapsed")
    }
    private var overdue: [Record] { !column.groupsOverdue ? [] : column.tasks.filter { TaskKind.mayComplete($0) && !$0.completed && $0.due.map { $0 < Calendar.current.startOfDay(for: Date()) } == true } }
    private var regular: [Record] { let ids = Set(overdue.map(\.id)); return column.tasks.filter { !ids.contains($0.id) } }
    private var headerLabel: String {
        var label = column.title
        if let subtitle = column.subtitle { label += ", " + subtitle }
        return label + ", " + TaskKind.listCountLabel(column.tasks) + " tasks"
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { toggleCollapsed() } label: {
                    HStack { Image(systemName: collapsed ? "chevron.right" : "chevron.down"); Text(column.title); if let subtitle = column.subtitle { Text(subtitle).font(DS.Font.taskNote).foregroundStyle(DS.Palette.textSecondary) }; Text(TaskKind.listCountLabel(column.tasks)).monospacedDigit().foregroundStyle(DS.Palette.textTertiary) }
                }.buttonStyle(.plain).accessibilityIdentifier("board-collapse-" + column.sectionID)
                    .accessibilityLabel(headerLabel)
                    .accessibilityValue(collapsed ? "Collapsed" : "Expanded")
                Spacer()
                if column.receivesDrops { Button(action: add) { Image(systemName: "plus") }.buttonStyle(.borderless).help("Add task to \(column.title)").accessibilityLabel("Add task to \(column.title)").accessibilityIdentifier("board-add-" + column.sectionID) }
            }.padding(DS.Space.m).modifier(DropHeader(day: column.id, enabled: column.receivesDrops))
            if !collapsed {
                List(selection: Binding(get: { workspace.selection }, set: { workspace.selection = $0; workspace.details.listSelectionChanged($0) })) {
                    if !overdue.isEmpty {
                        Section {
                            if !overdueCollapsed { rows(overdue) }
                        } header: {
                            Button {
                                overdueCollapsed.toggle()
                                if overdueCollapsed { workspace.selection.subtract(workspace.visibleTasks(overdue).map(\.id)) }
                            } label: {
                                // The same count style as every other header (design review phase 12, item 6): plain, right after the title.
                                Label { Text("Overdue") + Text("  \(overdue.count)").fontWeight(.regular).monospacedDigit().foregroundStyle(DS.Palette.textTertiary) } icon: { Image(systemName: overdueCollapsed ? "chevron.right" : "chevron.down") }
                            }.buttonStyle(.plain).accessibilityLabel("Overdue, \(overdue.count) \(overdue.count == 1 ? "task" : "tasks")").accessibilityValue(overdueCollapsed ? "Collapsed" : "Expanded")
                        }
                    }
                    rows(regular)
                    if column.receivesDrops {
                        DayEndRow(day: column.id, isEmpty: column.tasks.isEmpty, emptyText: "Drop a task here, or use +", releaseText: "Move to \(column.title)")
                            .selectionDisabled().listRowSeparator(.hidden)
                    }
                }.focused($taskListFocused)
                .environment(\.taskListFocused, taskListFocused)
                .accessibilityIdentifier("boardTaskList")
                .environment(\.boardCard, BoardCardStyle(showsProject: showsProject))
                .listStyle(.inset).scrollContentBackground(.hidden).background(QuietNativeSelection())
                .contextMenu(forSelectionType: String.self) { ids in
                    if !ids.isEmpty {
                        Button("Complete / Reopen") { workspace.toggle(ids) }
                        Menu(moveMenuTitle) {
                            ForEach(destinations) { destination in
                                Button(destination.title + (destination.subtitle.map { " · " + $0 } ?? "")) {
                                    workspace.drag.order = order
                                    let ordered = order.flatMap(\.ids).filter { ids.contains($0) }
                                    _ = workspace.move(ordered, to: DragSlot(day: destination.id, before: nil))
                                    workspace.drag.end()
                                }
                            }
                        }
                        if ids.count == 1, let id = ids.first { Button("Edit Details") { workspace.open(id) } }
                    }
                } primaryAction: { ids in
                    if ids.count == 1, let id = ids.first { workspace.open(id) }
                }
                .onDeleteCommand { workspace.delete(workspace.selection) }
            } else { Spacer(minLength: 0) }
        }.background(.quaternary.opacity(0.35), in: .rect(cornerRadius: DS.Radius.xl, style: .continuous))
        .accessibilityElement(children: .contain).accessibilityIdentifier("board-column-" + column.id)
    }
    @ViewBuilder private func rows(_ tasks: [Record]) -> some View {
        ForEach(workspace.visibleTasks(tasks)) { task in
            TaskRowView(task: task, compactDate: compactDate)
                .modifier(DayDragRow(task: task, day: column.id, enabled: canDrag(task), orderProvider: { order }))
                .tag(task.id).listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: DS.Space.xs, leading: DS.Space.s, bottom: DS.Space.xs, trailing: DS.Space.s))
        }
        .onMove { DayDropHandling(workspace: workspace, day: column.id, tasks: tasks).move(from: $0, to: $1) }
        .onInsert(of: [.taskfoldTask]) { DayDropHandling(workspace: workspace, day: column.id, tasks: tasks).insert(at: $0, providers: $1) }
    }
}

/// Header drop target that can be switched off for columns that only display work.
private struct DropHeader: ViewModifier {
    let day: String
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.modifier(DayHeaderDrop(day: day)) } else { content }
    }
}

struct ProjectSectionHeader: View {
    let key: String
    let title: String
    let count: String
    @Binding var collapsed: Bool
    let add: () -> Void
    /// Shown on hover next to "+": adds a section to the project (mac-r2 L-8).
    var addSection: (() -> Void)? = nil
    @State private var hovering = false
    var body: some View {
        // Ink, 13 pt semibold; the chevron and "+" show on hover (and stay reachable by VoiceOver).
        HStack {
            Button { collapsed.toggle() } label: {
                HStack(spacing: DS.Space.s) {
                    Text(title).font(DS.Font.sectionHeader).foregroundStyle(DS.Palette.textPrimary)
                    Text("\(count)").font(DS.Font.sectionHeader.weight(.regular)).monospacedDigit().foregroundStyle(DS.Palette.textTertiary)
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down").font(DS.Font.badge).foregroundStyle(DS.Palette.textTertiary).opacity(collapsed || hovering ? 1 : 0)
                }.contentShape(.rect)
            }
                .buttonStyle(.plain).accessibilityIdentifier("section-collapse-" + key).accessibilityValue(collapsed ? "Collapsed" : "Expanded")
            Spacer()
            if let addSection {
                Button("Add section", action: addSection).buttonStyle(.plain).font(DS.Font.badge).foregroundStyle(DS.Palette.textSecondary)
                    .opacity(hovering ? 1 : 0).help("Add a section to this project").accessibilityIdentifier("section-new-" + key)
            }
            Button(action: add) { Image(systemName: "plus").frame(width: 20, height: 20).contentShape(.rect) }.buttonStyle(.plain).foregroundStyle(DS.Palette.textSecondary)
                .opacity(hovering ? 1 : 0).help("Add task to \(title)").accessibilityLabel("Add task to \(title)").accessibilityIdentifier("section-add-" + key)
        }.contentShape(.rect).onHover { hovering = $0 }.modifier(DayHeaderDrop(day: key))
    }
}

/// Scrolls the enclosing horizontal board while a card is dragged near its left or right edge. SwiftUI drop callbacks stop
/// firing when the pointer rests, so a timer reads the pointer itself and steps the clip view; it runs only during a drag.
private struct BoardEdgeScroller: NSViewRepresentable {
    let active: Bool
    func makeNSView(context: Context) -> NSView { let view = NSView(); context.coordinator.anchor = view; return view }
    func updateNSView(_ view: NSView, context: Context) { context.coordinator.anchor = view; context.coordinator.setActive(active) }
    func makeCoordinator() -> Coordinator { Coordinator() }
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) { coordinator.setActive(false) }

    @MainActor final class Coordinator {
        weak var anchor: NSView?
        private var timer: Timer?
        private var last = Date()
        func setActive(_ on: Bool) {
            guard on != (timer != nil) else { return }
            if !on { timer?.invalidate(); timer = nil; return }
            last = Date()
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.step() } }
            RunLoop.main.add(timer, forMode: .common) // drags run the loop in event-tracking mode
            self.timer = timer
        }
        private func step() {
            let now = Date(); let dt = min(0.1, now.timeIntervalSince(last)); last = now
            // A button-up pointer means the drag ended or was cancelled even if the board has not been told yet.
            guard NSEvent.pressedMouseButtons & 1 != 0,
                  let scroll = anchor?.enclosingScrollView, let window = scroll.window, let document = scroll.documentView else { return }
            let inWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
            let point = scroll.convert(inWindow, from: nil)
            guard point.y >= 0, point.y <= scroll.bounds.height else { return }
            let velocity = BoardEdgeScroll.velocity(pointerX: point.x, viewportWidth: scroll.bounds.width)
            guard velocity != 0 else { return }
            let clip = scroll.contentView
            let x = BoardEdgeScroll.offset(clip.bounds.origin.x, adding: velocity * dt, contentWidth: document.frame.width, viewportWidth: clip.bounds.width)
            guard x != clip.bounds.origin.x else { return }
            clip.scroll(to: NSPoint(x: x, y: clip.bounds.origin.y))
            scroll.reflectScrolledClipView(clip)
        }
    }
}
