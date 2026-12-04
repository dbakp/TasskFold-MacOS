import SwiftUI
import AppKit

/// Shows a task's details where the person is looking (design review mac-task-ui, decisions of 1 December 2026).
///
/// - One task: a 440 pt popover anchored to its row, opened by double-click, Return, ⌘E or the Details button. It is
///   semitransient: it closes on Esc or a click in the list, not on a click inside it or in a picker it opens.
///   ⌘↓ and ⌘↑ move it to the next or previous task; ⌘O (or dragging it off) turns it into a floating window.
/// - Several tasks: a 360 pt batch editor anchored to the toolbar's Details button.
/// The content is the same `TaskInspectorForm` the inspector pane used, so editing, autosave and undo are unchanged.
@MainActor @Observable final class TaskDetailPresenter {
    enum Target: Equatable { case task(String), batch }
    /// What the popover shows now; nil when it is closed.
    private(set) var target: Target?
    var isShown: Bool { target != nil }

    @ObservationIgnored private weak var workspace: Workspace?
    /// The toolbar's Details button (registered by `DetailsAnchor`); the batch editor points at it.
    @ObservationIgnored weak var detailsAnchor: NSView?
    @ObservationIgnored private var popover: NSPopover?
    @ObservationIgnored private var delegate: PopoverDelegate?
    @ObservationIgnored private weak var parentWindow: NSWindow?
    /// The view the popover points into (NSPopover does not expose it).
    @ObservationIgnored private weak var anchoredView: NSView?
    @ObservationIgnored private var keyMonitor: Any?
    @ObservationIgnored private var clickMonitor: Any?
    @ObservationIgnored private var scrollObserver: NSObjectProtocol?
    @ObservationIgnored private var selectionWatch = 0
    @ObservationIgnored private var lastClick: (window: NSWindow, point: NSPoint, time: Date)?
    @ObservationIgnored private var windows: [String: NSWindow] = [:]
    @ObservationIgnored private var retiring: [NSHostingController<AnyView>] = []
    /// Set while the popover is moved to another row, so the close it implies is not taken for the person's.
    @ObservationIgnored private var replacing = false

    init(workspace: Workspace) {
        self.workspace = workspace
        // A double-click anywhere (a board card, a calendar block) points the popover at the place that was clicked.
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            if let window = event.window { MainActor.assumeIsolated { self?.lastClick = (window, event.locationInWindow, Date()) } }
            return event
        }
    }

    // MARK: Opening

    /// The popover for one task, anchored to its row. Already open for the task: the title takes focus again.
    func show(taskID: String) {
        guard let workspace, workspace.taskRecord(taskID) != nil else { return }
        if target == .task(taskID), popover?.isShown == true { workspace.titleFocusRequest += 1; return }
        let anchor = anchor(forTask: taskID)
        if anchor == nil, popover?.isShown == true, case .task = target {
            // Another task of the same popover (a subtask, "Back"): keep it where it is.
            target = .task(taskID); return
        }
        present(.task(taskID), at: anchor ?? fallbackAnchor())
    }

    /// The batch editor for the selection, pointing at the Details button.
    func showBatch() {
        guard let workspace, workspace.actionSelection.count > 1 else { return }
        if target == .batch, popover?.isShown == true { return }
        present(.batch, at: detailsAnchorTarget() ?? fallbackAnchor())
    }

    /// The Details button: closes an open popover, else opens the one for the selection.
    func toggleFromToolbar() {
        if isShown { close(); return }
        showSelection()
    }

    /// View ▸ Show Details (⌥⌘I) and the Details button: one task opens its row's popover, several the batch editor.
    func showSelection() {
        guard let workspace else { return }
        let ids = workspace.actionSelection
        if ids.count == 1, let id = ids.first { show(taskID: id) } else if ids.count > 1 { showBatch() }
    }

    func close() { popover?.performClose(nil) }

    /// Closes the popover and every floating window (the account or workspace changed).
    func closeAll() {
        discardPopover()
        for window in windows.values { window.close() }
        windows.removeAll()
    }

    /// The section is about to change: the next list takes over the shared table this popover points into, and removing
    /// the table from its old home closes the popover in the middle of SwiftUI's update (a layout loop). Close it first,
    /// here, outside any update. A popover pointing at the window itself (a board card, the Finder) stays.
    func closeIfAnchoredToList() {
        guard popover != nil, let workspace, let table = AppKitTableShelf.shelf(for: workspace).scroll, anchoredView?.isDescendant(of: table) == true else { return }
        discardPopover()
    }

    // MARK: Moving between tasks

    /// ⌘↓ / ⌘↑: the popover follows to the next or previous task of the list on screen.
    func move(by offset: Int) {
        guard let workspace, case .task(let id) = target, let order = workspace.visibleTaskOrder?(), let index = order.firstIndex(of: id) else { return }
        let next = index + offset
        guard order.indices.contains(next) else { NSSound.beep(); return }
        workspace.finderTaskID = nil
        workspace.selection = [order[next]]
        show(taskID: order[next])
    }

    // MARK: Detaching

    /// ⌘O: the task in a floating window that stays open and keeps saving; the popover closes.
    func detach() {
        guard case .task(let id) = target else { return }
        discardPopover()
        openWindow(for: id).makeKeyAndOrderFront(nil)
    }

    fileprivate var canDetach: Bool { if case .task = target { return true }; return false }

    /// The window a popover dragged off its row becomes.
    fileprivate func detachedWindow() -> NSWindow? {
        guard case .task(let id) = target else { return nil }
        return openWindow(for: id)
    }

    private func openWindow(for id: String) -> NSWindow {
        if let existing = windows[id] { return existing }
        guard let workspace else { return NSWindow() }
        let host = NSHostingController(rootView: AnyView(TaskDetailWindowRoot(taskID: id).environment(workspace.store).environment(workspace)))
        host.sizingOptions = []
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 560), styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentViewController = host
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 360, height: 300)
        panel.title = workspace.taskRecord(id).map { $0.title.isEmpty ? "Task" : $0.title } ?? "Task"
        panel.setContentSize(NSSize(width: 440, height: 560))
        panel.setFrameAutosaveName("")
        if let parent = parentWindow ?? NSApp.mainWindow { panel.setFrameTopLeftPoint(NSPoint(x: parent.frame.maxX - 480, y: parent.frame.maxY - 90 - CGFloat(windows.count) * 24)) }
        windows[id] = panel
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { [weak self, weak host] note in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Removing the form makes it save what is still in its fields.
                host?.rootView = AnyView(EmptyView())
                if let host { self.retire(host) }
                self.windows = self.windows.filter { $0.value !== note.object as? NSWindow }
            }
        }
        return panel
    }

    // MARK: Popover

    private struct Anchor { var view: NSView; var rect: NSRect; var edge: NSRectEdge }

    private func present(_ target: Target, at anchor: Anchor) {
        guard let workspace else { return }
        if let popover, popover.isShown, anchoredView === anchor.view {
            // Same surface (the next row of the same list): move it instead of closing and reopening.
            popover.positioningRect = anchor.rect
            self.target = target
            if case .task = target { watchSelection() }
            return
        }
        discardPopover()
        let host = NSHostingController(rootView: AnyView(TaskDetailPopoverRoot(presenter: self, store: workspace.store, workspace: workspace)))
        host.sizingOptions = [.preferredContentSize]
        let popover = NSPopover()
        popover.contentViewController = host
        popover.behavior = .semitransient
        popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let delegate = PopoverDelegate(owner: self)
        popover.delegate = delegate
        self.delegate = delegate
        self.popover = popover
        self.target = target
        parentWindow = anchor.view.window
        anchoredView = anchor.view
        popover.show(relativeTo: anchor.rect, of: anchor.view, preferredEdge: anchor.edge)
        installMonitors(scrolling: anchor.view.enclosingScrollView)
        watchSelection()
        // The title takes focus, so the popover is the key window and the row shows the unemphasised selection.
        DispatchQueue.main.async { if case .task = target { popover.contentViewController?.view.window?.makeKey() } }
        DispatchQueue.main.async { [weak popover] in
            guard let popover, let frame = popover.contentViewController?.view.window?.contentView?.superview else { return }
            PopoverSurface.apply(to: frame)
        }
    }

    /// Closes the popover now, without animation, ignoring what it would have done on close.
    private func discardPopover() {
        guard let popover else { target = nil; return }
        replacing = true
        self.popover = nil
        removeMonitors()
        if let host = popover.contentViewController as? NSHostingController<AnyView> {
            // Removing the form makes it save what is still in its fields.
            popover.close()
            host.rootView = AnyView(EmptyView())
            retire(host)
        } else { popover.close() }
        replacing = false
        target = nil
    }

    private func retire(_ host: NSHostingController<AnyView>) {
        retiring.append(host)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.retiring.removeAll { $0 === host } }
    }

    fileprivate func popoverClosed(_ closed: NSPopover) {
        guard closed === popover, !replacing else { return }
        popover = nil
        target = nil
        removeMonitors()
        if let host = closed.contentViewController as? NSHostingController<AnyView> { host.rootView = AnyView(EmptyView()); retire(host) }
        // The list is first responder again, so Space, Return and a second Esc work on the row.
        if NSApp.isActive, let window = parentWindow, window.isVisible, window.attachedSheet == nil {
            if !window.isKeyWindow { window.makeKey() }
            if let table = taskTable(in: window), window.firstResponder !== table, !(window.firstResponder is NSTextView) { window.makeFirstResponder(table) }
        }
    }

    // MARK: Monitors

    private func installMonitors(scrolling scroll: NSScrollView?) {
        removeMonitors()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) == true } ? nil : event
        }
        // Scrolling the list moves the row away from the arrow; the popover closes, as Reminders' does.
        if let scroll {
            scrollObserver = NotificationCenter.default.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            }
        }
    }
    private func removeMonitors() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        scrollObserver = nil
    }

    /// ⌘↓, ⌘↑ and ⌘O while the popover is open (from the popover or the window it points into).
    private func handle(_ event: NSEvent) -> Bool {
        guard let popover, popover.isShown, case .task = target else { return false }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function])
        guard modifiers == .command, let window = event.window, window === popover.contentViewController?.view.window || window === parentWindow else { return false }
        switch event.keyCode {
        case 125: move(by: 1); return true
        case 126: move(by: -1); return true
        case 31: detach(); return true
        default: return false
        }
    }

    /// Keeps the popover honest when the selection changes under it (a delete, Back, a task that leaves the list).
    private func watchSelection() {
        selectionWatch += 1
        let ticket = selectionWatch
        guard let workspace else { return }
        withObservationTracking {
            _ = workspace.actionSelection
            if case .task(let id) = target { _ = workspace.taskRecord(id) }
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, self.selectionWatch == ticket, self.isShown else { return }
                self.selectionChanged()
                if self.isShown { self.watchSelection() }
            } }
        }
    }
    private func selectionChanged() {
        guard let workspace else { return }
        let ids = workspace.actionSelection
        switch target {
        case .task(let id)?:
            if ids == [id], workspace.taskRecord(id) != nil { return }
            if ids.count == 1, let other = ids.first, workspace.taskRecord(other) != nil { show(taskID: other) } else { close() }
        case .batch?:
            if ids.count < 2 { close() }
        case nil: break
        }
    }

    // MARK: Anchors

    /// The task's row in the list on screen. The popover points at the title's part of the row.
    private func anchor(forTask id: String) -> Anchor? {
        guard let workspace else { return nil }
        let window = NSApp.mainWindow ?? parentWindow ?? NSApp.keyWindow
        let shared = AppKitTableShelf.shelf(for: workspace).scroll
        if let scroll = shared, let table = scroll.documentView as? AppKitTaskTableView,
           table.window != nil, table.window === window || window == nil, let coordinator = table.coordinator, let row = coordinator.row(forTask: id) {
            table.scrollRowToVisible(row)
            return Anchor(view: table, rect: titleRect(table.rect(ofRow: row)), edge: table.isFlipped ? .maxY : .minY)
        }
        // The shared table still shows the list of the section just left (an external open changed the section a moment
        // ago): the next list takes the table over, so nothing inside it can anchor a popover. Fall through to the window.
        let leaving = shared.flatMap { ($0.documentView as? AppKitTaskTableView)?.coordinator?.isCurrent } == false
        // The SwiftUI List: each realized row carries a marker (`ListScrollRowMarker`).
        if let root = window?.contentView, let marker = markers(in: root).first(where: { $0.taskID == id && !(leaving && shared.map($0.isDescendant(of:)) == true) }), marker.window != nil {
            return Anchor(view: marker, rect: titleRect(marker.bounds), edge: marker.isFlipped ? .maxY : .minY)
        }
        // A board card, a calendar block: the place that was just double-clicked.
        if let click = lastClick, Date().timeIntervalSince(click.time) < 1.5, click.window === window, let content = click.window.contentView {
            let point = content.convert(click.point, from: nil)
            return Anchor(view: content, rect: NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2), edge: content.isFlipped ? .maxY : .minY)
        }
        return nil
    }

    /// The arrow points into the first part of the row, where the title is.
    private func titleRect(_ row: NSRect) -> NSRect {
        let start = min(row.minX + 64, row.maxX - 40)
        return NSRect(x: start, y: row.minY, width: max(40, min(290, row.maxX - start - 24)), height: row.height)
    }

    private func detailsAnchorTarget() -> Anchor? {
        guard let view = detailsAnchor, view.window != nil else { return nil }
        return Anchor(view: view, rect: view.bounds, edge: view.isFlipped ? .maxY : .minY)
    }

    /// With no row to point at (the Finder opened the task, a surface with no list), the top of the window.
    private func fallbackAnchor() -> Anchor {
        let window = NSApp.mainWindow ?? NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible } ?? NSWindow()
        let content = window.contentView ?? NSView()
        let y = content.isFlipped ? CGFloat(6) : content.bounds.maxY - 6
        return Anchor(view: content, rect: NSRect(x: content.bounds.midX - 1, y: y, width: 2, height: 2), edge: content.isFlipped ? .maxY : .minY)
    }

    private func markers(in view: NSView) -> [ListScrollRowMarker.Marker] {
        (view as? ListScrollRowMarker.Marker).map { [$0] } ?? view.subviews.flatMap(markers)
    }
    private func taskTable(in window: NSWindow) -> NSTableView? {
        func tables(_ view: NSView) -> [NSTableView] { (view as? NSTableView).map { [$0] } ?? view.subviews.flatMap(tables) }
        guard let root = window.contentView else { return nil }
        return tables(root).first { ["taskList", "boardTaskList", "calendarTaskList", "layoutCalendarDayList"].contains($0.accessibilityIdentifier()) }
    }

    /// The tallest the popover grows before its content scrolls: 70% of the screen it opens on.
    fileprivate var heightCap: CGFloat { ((parentWindow?.screen ?? NSScreen.main)?.visibleFrame.height ?? 900) * 0.7 }

    // MARK: Delegate

    @MainActor private final class PopoverDelegate: NSObject, NSPopoverDelegate {
        weak var owner: TaskDetailPresenter?
        init(owner: TaskDetailPresenter) { self.owner = owner }
        func popoverDidClose(_ notification: Notification) {
            if let popover = notification.object as? NSPopover { owner?.popoverClosed(popover) }
        }
        func popoverShouldDetach(_ popover: NSPopover) -> Bool { owner?.canDetach == true }
        func detachableWindow(for popover: NSPopover) -> NSWindow? { owner?.detachedWindow() }
    }
}

/// Registers the toolbar's Details button, which the batch editor points at.
struct DetailsAnchor: NSViewRepresentable {
    let presenter: TaskDetailPresenter
    func makeNSView(context: Context) -> NSView { let view = AnchorView(); presenter.detailsAnchor = view; return view }
    func updateNSView(_ view: NSView, context: Context) { presenter.detailsAnchor = view }
    private final class AnchorView: NSView { override func hitTest(_ point: NSPoint) -> NSView? { nil } }
}

// MARK: - Hosted content

/// The popover's content: the task form or the batch editor, sized to its content up to 70% of the screen.
private struct TaskDetailPopoverRoot: View {
    let presenter: TaskDetailPresenter
    let store: Store
    let workspace: Workspace
    @State private var measured: CGFloat = 420
    var body: some View {
        let batch = presenter.target == .batch
        Group {
            switch presenter.target {
            case .task(let id)?: TaskInspectorForm(taskID: id).id(id)
            case .batch?: BatchTaskEditor()
            case nil: Color.clear
            }
        }
        .environment(store).environment(workspace)
        .environment(\.taskDetailPresentation, .popover)
        .environment(\.taskDetailMeasure, { measured = $0 })
        .frame(width: batch ? 360 : 440, height: min(max(measured, 200), presenter.heightCap))
        .tint(Color.taskfold)
    }
}

/// The floating window's content: one task, whatever the list does.
private struct TaskDetailWindowRoot: View {
    let taskID: String
    var body: some View {
        TaskInspectorForm(taskID: taskID).id(taskID)
            .environment(\.taskDetailPresentation, .window)
            .tint(Color.taskfold)
    }
}

// MARK: - Batch editor

/// Several tasks at once: what they share (or "Mixed"), a picker per property and the actions that fit a group.
/// It reuses the handlers the context menu uses; nothing here saves on its own.
struct BatchTaskEditor: View {
    @Environment(Store.self) private var store
    @Environment(Workspace.self) private var workspace
    @Environment(\.taskDetailMeasure) private var measure
    @State private var confirmDelete = false
    @State private var pickingDate = false
    @State private var openPicker: String?
    @State private var pickedDate = Date()
    @State private var contentHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0

    private static let labelColumn: CGFloat = 84
    private var ids: Set<String> { workspace.actionSelection }
    /// The selection in list order.
    private var tasks: [Record] {
        let order = workspace.visibleTaskOrder?() ?? []
        return ids.compactMap { workspace.taskRecord($0) }.sorted {
            let a = order.firstIndex(of: $0.id) ?? .max, b = order.firstIndex(of: $1.id) ?? .max
            return a == b ? $0.title < $1.title : a < b
        }
    }

    var body: some View {
        let tasks = self.tasks
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    header(tasks)
                    Divider()
                    properties(tasks)
                }
                .padding(DS.Space.l)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0; measure?($0 + footerHeight) }
            }
            footer(tasks)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0; measure?(contentHeight + $0) }
        }
        .accessibilityIdentifier("batchEditor")
        .confirmationDialog("Delete \(tasks.count) Tasks?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete \(tasks.count) Tasks", role: .destructive) { workspace.delete(ids); workspace.details.close() }
        } message: { Text("You can undo this from the Edit menu.") }
    }

    // MARK: Header

    private func header(_ tasks: [Record]) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
                Image(systemName: "checklist").font(DS.Font.taskTitle).foregroundStyle(DS.Palette.textSecondary).accessibilityHidden(true)
                Text("\(tasks.count) tasks").font(DS.Font.inspectorTitle).foregroundStyle(DS.Palette.textPrimary).accessibilityAddTraits(.isHeader).accessibilityIdentifier("batchTitle")
                Spacer(minLength: 0)
                if store.hasSharedTaskSelection(ids) {
                    Menu {
                        Button("Assign Shared Tasks…", systemImage: "person.crop.circle.badge.checkmark") { workspace.details.close(); workspace.assignSharedSelection(ids) }.accessibilityIdentifier("bulkAssignShared")
                        Button("Edit Shared Labels…", systemImage: "tag") { workspace.details.close(); workspace.editSharedLabels(ids) }.accessibilityIdentifier("bulkSharedLabels")
                    } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("More")
                }
            }
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                ForEach(tasks.prefix(3), id: \.id) { task in
                    HStack(spacing: DS.Space.s) {
                        Circle().fill(DS.Palette.project(store.record("projects", id: task.string("project_id"))).color).frame(width: 6, height: 6)
                        Text(task.title.isEmpty ? "Untitled task" : task.title).lineLimit(1)
                    }
                }
                if tasks.count > 3 { Text("and \(tasks.count - 3) more").foregroundStyle(DS.Palette.textTertiary) }
            }
            .font(DS.Font.taskNote).foregroundStyle(DS.Palette.textSecondary)
        }
    }

    // MARK: Properties

    private func properties(_ tasks: [Record]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            whenRow(tasks)
            deadlineRow(tasks)
            estimateRow(tasks)
            priorityRow(tasks)
            projectRow(tasks)
            labelsRow(tasks)
        }
    }

    private func row<Value: View>(_ label: String, identifier: String, @ViewBuilder value: () -> Value) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Text(label).font(DS.Font.inspectorLabel).foregroundStyle(DS.Palette.textSecondary).frame(width: Self.labelColumn, alignment: .leading)
            value().font(DS.Font.taskTitle).foregroundStyle(DS.Palette.textPrimary).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 28).contentShape(.rect)
        .accessibilityElement(children: .combine).accessibilityIdentifier(identifier)
    }
    /// "Mixed" with what the tasks have, in secondary.
    /// One line, so a long hint truncates at its tail and "Mixed" itself never wraps.
    private func mixed(_ hint: String) -> some View {
        (Text("Mixed").foregroundStyle(DS.Palette.textSecondary) + Text(hint.isEmpty ? "" : "  · " + hint).foregroundStyle(DS.Palette.textTertiary))
            .lineLimit(1).truncationMode(.tail)
    }
    private func none() -> some View { Text("None").foregroundStyle(DS.Palette.textTertiary) }
    /// A row that opens a list of choices in a small popover, as the single-task editor's rows do.
    private func pickerRow<Value: View, Items: View>(_ label: String, identifier: String, @ViewBuilder value: () -> Value, @ViewBuilder items: @escaping () -> Items) -> some View {
        Button { openPicker = identifier } label: { row(label, identifier: identifier, value: value) }
            .buttonStyle(.plain).pointerStyle(.link)
            .popover(isPresented: Binding(get: { openPicker == identifier }, set: { if !$0 && openPicker == identifier { openPicker = nil } }), arrowEdge: .leading) {
                VStack(alignment: .leading, spacing: DS.Space.xxs) { items() }
                    .buttonStyle(.borderless).foregroundStyle(DS.Palette.textPrimary)
                    .padding(DS.Space.s)
                    .simultaneousGesture(TapGesture().onEnded { openPicker = nil })
            }
    }
    private func buttonRow<Value: View>(_ label: String, identifier: String, action: @escaping () -> Void, @ViewBuilder value: () -> Value) -> some View {
        Button(action: action) { row(label, identifier: identifier, value: value) }.buttonStyle(.plain).pointerStyle(.link)
    }

    private func whenText(_ task: Record) -> (day: String, clock: String)? {
        guard let due = task.due else { return nil }
        return (TaskDetailFormat.relativeDay(due, completed: task.completed).text, task.string("due_time").isEmpty ? "" : TaskDetailFormat.clock(task.string("due_time")))
    }
    private func whenRow(_ tasks: [Record]) -> some View {
        let values = tasks.map { whenText($0).map { [$0.day, $0.clock].filter { !$0.isEmpty }.joined(separator: " ") } ?? "" }
        let distinct = Array(NSOrderedSet(array: values)) as? [String] ?? []
        let days = Set(tasks.compactMap { whenText($0)?.day })
        return pickerRow("When", identifier: "batchWhen") {
            if distinct.count == 1 { if distinct[0].isEmpty { none() } else { Text(distinct[0]) } }
            else if days.count == 1, !tasks.contains(where: { whenText($0) == nil }) {
                mixed(Array(NSOrderedSet(array: tasks.compactMap { whenText($0)?.clock }.filter { !$0.isEmpty })).compactMap { $0 as? String }.joined(separator: ", "))
            } else { mixed(distinct.filter { !$0.isEmpty }.prefix(3).joined(separator: ", ")) }
        } items: {
            Button("Today", systemImage: "sun.max") { workspace.reschedule(ids, to: Dates.day(Date()), label: "today") }
            Button("Tomorrow", systemImage: "sunrise") { workspace.reschedule(ids, to: Dates.day(Calendar.current.date(byAdding: .day, value: 1, to: Date())!), label: "tomorrow") }
            Button("Next Week", systemImage: "calendar.badge.clock") { if let day = store.datePhraseDay("next week") { workspace.reschedule(ids, to: Dates.day(day), label: "next week") } }.disabled(store.datePhrasePreferences == nil)
            Button("Pick a Date…", systemImage: "calendar") { pickedDate = Date(); pickingDate = true }
            Divider()
            Button("Remove Date", systemImage: "calendar.badge.minus") { workspace.reschedule(ids, to: nil, label: "") }
        }
        .popover(isPresented: $pickingDate, arrowEdge: .leading) {
            VStack(spacing: DS.Space.s) {
                DatePicker("Date", selection: $pickedDate, displayedComponents: .date).datePickerStyle(.graphical).labelsHidden()
                Button("Set Date") {
                    pickingDate = false
                    workspace.reschedule(ids, to: Dates.day(pickedDate), label: pickedDate.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                }.buttonStyle(.borderedProminent).tint(DS.Palette.accentFill).keyboardShortcut(.defaultAction)
            }.padding(DS.Space.m)
        }
    }

    private func deadlineRow(_ tasks: [Record]) -> some View {
        let values = tasks.map { $0.deadline.map { TaskDetailFormat.relativeDay($0, completed: true).text } ?? "" }
        let distinct = Array(NSOrderedSet(array: values)) as? [String] ?? []
        return buttonRow("Deadline", identifier: "batchDeadline", action: { workspace.details.close(); workspace.editDeadlines(ids) }) {
            if distinct.count == 1 { if distinct[0].isEmpty { none() } else { Text(distinct[0]) } } else { mixed(distinct.filter { !$0.isEmpty }.prefix(3).joined(separator: ", ")) }
        }
    }

    private func estimateRow(_ tasks: [Record]) -> some View {
        let total = tasks.reduce(0) { $0 + ($1.durationMinutes ?? 0) }
        return buttonRow("Estimate", identifier: "batchEstimate", action: { workspace.details.close(); workspace.editEstimates(ids) }) {
            if total == 0 { none() } else { HStack(spacing: DS.Space.xs) { Text(TaskDetailFormat.estimate(total)).monospacedDigit(); Text("total").foregroundStyle(DS.Palette.textSecondary) } }
        }
    }

    private func priorityName(_ value: Int) -> String { value < 4 ? "P\(value)" : "None" }
    private func priorityRow(_ tasks: [Record]) -> some View {
        let values = Array(Set(tasks.map(\.priority))).sorted()
        return pickerRow("Priority", identifier: "batchPriority") {
            if values.count == 1 {
                Text(priorityName(values[0])).fontWeight(values[0] == 1 ? .semibold : .regular)
                    .foregroundStyle(values[0] == 1 ? Color.brandCrimson : values[0] < 4 ? DS.Palette.textPrimary : DS.Palette.textTertiary)
            } else { mixed(values.map(priorityName).joined(separator: ", ")) }
        } items: {
            ForEach(1...4, id: \.self) { n in Button(n == 4 ? "None" : "Priority \(n)", systemImage: "flag") { workspace.setPriority(ids, n) } }
        }
    }

    private func projectRow(_ tasks: [Record]) -> some View {
        let values = Array(NSOrderedSet(array: tasks.map { $0.string("project_id") })).compactMap { $0 as? String }
        return pickerRow("Project", identifier: "batchProject") {
            if values.count == 1 {
                HStack(spacing: DS.Space.s) {
                    if let project = store.record("projects", id: values[0]) { Circle().fill(DS.Palette.project(project).color).frame(width: 7, height: 7); Text(project.name) } else { Text("Inbox") }
                }
            } else { mixed("") }
        } items: {
            Button("Inbox", systemImage: "tray") { workspace.move(ids, toProject: "") }
            ForEach(store.projects) { project in Button(project.name, systemImage: "folder") { workspace.move(ids, toProject: project.id) } }
        }
    }

    private func labelsRow(_ tasks: [Record]) -> some View {
        let perTask = tasks.map { Set(TaskLabels.normalized($0["labels"].list, labels: store.labels).compactMap { $0.text }) }
        let all = store.labels.filter { label in perTask.contains { $0.contains(label.id) } }
        let shared = all.filter { label in perTask.allSatisfy { $0.contains(label.id) } }
        let partial = all.filter { label in !shared.contains { $0.id == label.id } }
        return pickerRow("Labels", identifier: "batchLabels") {
            if all.isEmpty { none() } else {
                labelsSummary(shared: shared, partial: partial, perTask: perTask, count: tasks.count).lineLimit(1).truncationMode(.tail)
            }
        } items: {
            if store.hasSharedTaskSelection(ids) {
                Button("Edit Shared Labels…", systemImage: "tag") { workspace.details.close(); workspace.editSharedLabels(ids) }
            } else if store.labels.isEmpty {
                Text("No labels yet")
            } else {
                ForEach(store.labels) { label in
                    let everyone = perTask.allSatisfy { $0.contains(label.id) }
                    Button(everyone ? "Remove “\(label.name)” from all" : "Add “\(label.name)” to all", systemImage: everyone ? "minus.circle" : "plus.circle") { setLabel(label, on: !everyone, tasks) }
                }
            }
        }
    }

    /// "deep work" for what every task has, then each partial label dimmer with how many tasks have it.
    private func labelsSummary(shared: [Record], partial: [Record], perTask: [Set<String>], count: Int) -> Text {
        var out = Text(shared.map(\.name).joined(separator: ", "))
        for label in partial.prefix(2) {
            let on = perTask.filter { $0.contains(label.id) }.count
            out = out + Text((shared.isEmpty && label.id == partial.first?.id ? "" : "  ") + label.name).foregroundStyle(DS.Palette.textSecondary)
                + Text(" on \(on) of \(count)").foregroundStyle(DS.Palette.textTertiary)
        }
        return out
    }

    /// Adds or removes one label on every selected task as one undoable step.
    private func setLabel(_ label: Record, on: Bool, _ tasks: [Record]) {
        workspace.run(on ? "Add Label" : "Remove Label") {
            do {
                _ = try store.commitSelection(tasks, action: { task in
                    var values = task["labels"].list
                    let key = JSON.string(label.id)
                    if on { if !values.contains(key) { values.append(key) } } else { values.removeAll { $0 == key } }
                    return .patch(["labels": .array(TaskLabels.normalized(values, labels: store.labels))])
                })
            } catch { store.error = error.localizedDescription }
        }
        workspace.confirm(on ? "Added “\(label.name)”" : "Removed “\(label.name)”")
    }

    // MARK: Footer

    private func footer(_ tasks: [Record]) -> some View {
        let reopen = tasks.allSatisfy(\.completed)
        return HStack(spacing: DS.Space.m) {
            Button { workspace.toggle(ids) } label: { Label((reopen ? "Reopen " : "Complete ") + "\(tasks.count)", systemImage: reopen ? "arrow.uturn.backward.circle" : "checkmark.circle") }
                .buttonStyle(.borderedProminent).tint(DS.Palette.accentFill).controlSize(.small)
                .disabled(!tasks.allSatisfy(TaskKind.mayComplete)).accessibilityIdentifier("batchComplete")
            Button { workspace.duplicate(ids) } label: { Label("Duplicate", systemImage: "doc.on.doc") }
                .buttonStyle(.plain).foregroundStyle(DS.Palette.textPrimary).font(DS.Font.taskNote).pointerStyle(.link).accessibilityIdentifier("batchDuplicate")
            Spacer(minLength: 0)
            Button { confirmDelete = true } label: { Image(systemName: "trash") }
                .buttonStyle(.plain).foregroundStyle(DS.Palette.danger).pointerStyle(.link)
                .help("Delete \(tasks.count) Tasks").accessibilityLabel("Delete \(tasks.count) tasks").accessibilityIdentifier("batchDelete")
        }
        .padding(.horizontal, DS.Space.l).padding(.vertical, DS.Space.s)
        .overlay(alignment: .top) { Divider().padding(.horizontal, DS.Space.l) }
    }
}


/// The popover's own background is a system glass material that lets whatever is behind it (crimson selected rows
/// included) bleed through. Tasks and batches are forms, so the popover is painted with the solid `Brand.surface`
/// (white, or #2C2629 in dark) as the design review chose: the glass view's layer takes the colour, which keeps the
/// system shape, arrow and shadow, and its glass sublayers are hidden.
@MainActor private enum PopoverSurface {
    static func apply(to frame: NSView) {
        let appearance = frame.window?.effectiveAppearance ?? NSApp.effectiveAppearance
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let rgb = Brand.surface.value(dark: dark)
        let color = NSColor(srgbRed: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1).cgColor
        for view in frame.subviews where !(view is NSHostingView<AnyView>) {
            view.wantsLayer = true
            view.layer?.backgroundColor = color
            view.subviews.forEach { $0.isHidden = true }
        }
    }
}
