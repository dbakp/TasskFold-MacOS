import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Which engine draws the task list. "table" is the native table below; anything else is the SwiftUI List.
enum TaskListEngine {
    static let key = "mac.taskListEngine"
    static var native: Bool { UserDefaults.standard.string(forKey: key) == "table" }
}

/// What decides whether a row must be rebuilt and measured again: the task as shown plus the row's context.
struct NativeListToken: Equatable {
    var task: Record?
    var extra: String
}

/// One line of the native task list. Only `.task` lines are selectable; headers and spacers are inert.
struct NativeListItem {
    enum Kind: Equatable { case task, header, spacer }
    let id: String
    let kind: Kind
    var taskID: String? = nil
    let token: NativeListToken
    var typeSelect: String? = nil
    let content: () -> AnyView
}

/// What hosted rows read from the environment. The list's own SwiftUI environment does not reach views hosted in
/// table cells, so the values rows depend on are carried across explicitly. System values (colour scheme, window
/// state, text size) come from the cell's own window.
struct NativeListEnvironment {
    let store: Store
    let workspace: Workspace
    let printCommand: TaskPrintCommand
    var flight: FoldFlight?
    var somedayMuted: Set<String>
    var focused: Bool
    var scope: TaskScope
    func same(as other: NativeListEnvironment) -> Bool {
        store === other.store && workspace === other.workspace && flight === other.flight && somedayMuted == other.somedayMuted && focused == other.focused && scope == other.scope
    }
}

/// The hosted line. The builder runs inside the cell's own SwiftUI graph, so what it reads is observed there.
private struct NativeHostedLine: View {
    let build: () -> AnyView
    let environment: NativeListEnvironment
    let measured: (CGFloat) -> Void
    var body: some View {
        build()
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { measured($0) }
            .environment(environment.store)
            .environment(environment.workspace)
            .environment(environment.printCommand)
            .environment(\.foldFlight, environment.flight)
            .environment(\.somedayMuted, environment.somedayMuted)
            .environment(\.taskListFocused, environment.focused)
            .environment(\.taskRowScope, environment.scope)
    }
}

/// Measured heights survive section switches: a revisit lays out without measuring again.
@MainActor private final class NativeListHeights {
    static let shared = NativeListHeights()
    private var values: [String: (token: NativeListToken, width: CGFloat, height: CGFloat)] = [:]
    /// The column width of the last table laid out. A new table has no width until its first layout; lines are
    /// measured at this width so the first frame needs no second measurement (the width rarely changes on a switch).
    var lastWidth: CGFloat = 0
    func height(_ item: NativeListItem, width: CGFloat) -> CGFloat? {
        guard let entry = values[item.id], entry.width == width, entry.token == item.token else { return nil }
        return entry.height
    }
    func store(_ item: NativeListItem, width: CGFloat, height: CGFloat) {
        if values.count > 30_000 { values.removeAll(keepingCapacity: true) }
        values[item.id] = (item.token, width, height)
    }
}

/// Keeps each window's table between section switches.
@MainActor final class NativeTableShelf {
    private static let shelves = NSMapTable<Workspace, NativeTableShelf>(keyOptions: .weakMemory, valueOptions: .strongMemory)
    static func shelf(for workspace: Workspace) -> NativeTableShelf {
        if let shelf = shelves.object(forKey: workspace) { return shelf }
        let shelf = NativeTableShelf(); shelves.setObject(shelf, forKey: workspace); return shelf
    }
    var scroll: NSScrollView?
}

/// Holds the shared scroll view while one list shows it.
final class NativeTableContainer: NSView {
    override var isFlipped: Bool { true }
}

/// A table cell that hosts one SwiftUI line. Cells are reused: a new line replaces the root view.
final class NativeHostCell: NSTableCellView {
    static let reuse = NSUserInterfaceItemIdentifier("taskfold.nativeLine")
    let controller = NSHostingController<AnyView>(rootView: AnyView(EmptyView()))
    var itemID = ""
    var token: NativeListToken?
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 36))
        identifier = Self.reuse
        controller.sizingOptions = []
        let view = controller.view
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// The native task table: AppKit owns the rows, selection, keyboard, type-select, dragging and the context menu;
/// each line's content is the existing SwiftUI view, hosted in a reused cell.
final class NativeTaskTableView: NSTableView {
    weak var coordinator: NativeTaskList.Coordinator?
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        return coordinator?.menu(forRow: row) ?? super.menu(for: event)
    }
    override func keyDown(with event: NSEvent) {
        // Delete and Forward Delete remove the selection, as `.onDeleteCommand` did on the List.
        if [51, 117].contains(event.keyCode), event.modifierFlags.intersection([.command, .option, .control]).isEmpty, coordinator?.deleteSelection() == true { return }
        super.keyDown(with: event)
    }
    @objc func delete(_ sender: Any?) { _ = coordinator?.deleteSelection() }
    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { coordinator?.focusChanged(true) }
        return became
    }
    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { coordinator?.focusChanged(false) }
        return resigned
    }
    /// The whole row is the cell: no disclosure or intercell offsets.
    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        let rect = rect(ofRow: row)
        return NSRect(x: 0, y: rect.minY, width: bounds.width, height: rect.height)
    }
}

struct NativeTaskList: NSViewRepresentable {
    let items: [NativeListItem]
    let environment: NativeListEnvironment
    let scrollKey: String
    let animation: Bool
    let focusRequest: Int
    let isCurrent: () -> Bool
    let selectionChanged: (Set<String>) -> Void
    let open: (String) -> Void
    let delete: () -> Void
    let menu: (Set<String>) -> AnyView
    /// The tasks a drag of this row carries (the selection when the row is selected); nil when it cannot be dragged.
    let dragTasks: (String) -> [Record]?
    let focusChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let coordinator = context.coordinator
        coordinator.parent = self
        let container = NativeTableContainer()
        // One table per window is kept across section switches: a switch swaps its lines rather than building a
        // new table, scroll view and set of hosted cells.
        let shelf = NativeTableShelf.shelf(for: environment.workspace)
        let scroll = shelf.scroll ?? Self.makeScrollView()
        shelf.scroll = scroll
        scroll.removeFromSuperview()
        scroll.frame = container.bounds
        scroll.autoresizingMask = [.width, .height]
        container.addSubview(scroll)
        let table = scroll.documentView as! NativeTaskTableView
        table.coordinator = coordinator
        table.target = coordinator
        table.delegate = coordinator
        table.dataSource = coordinator
        coordinator.table = table
        coordinator.scroll = scroll
        coordinator.observe()
        coordinator.apply(items, environment: environment, animated: false, initial: true)
        coordinator.watchSelection()
        coordinator.requestFocus(focusRequest)
        return container
    }

    private static func makeScrollView() -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let table = NativeTaskTableView()
        table.style = .plain
        table.headerView = nil
        table.selectionHighlightStyle = .none
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.allowsTypeSelect = true
        table.intercellSpacing = .zero
        table.gridStyleMask = []
        table.backgroundColor = .clear
        table.floatsGroupRows = false
        table.usesAutomaticRowHeights = false
        table.rowSizeStyle = .custom
        table.rowHeight = 36
        table.focusRingType = .none
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.verticalMotionCanBeginDrag = true
        table.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("line"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.setAccessibilityIdentifier("taskList")
        // UI tests and VoiceOver knew the List as an outline; the table keeps that role.
        table.setAccessibilityRole(.outline)
        table.doubleAction = #selector(Coordinator.doubleClicked(_:))
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ container: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.apply(items, environment: environment, animated: animation, initial: false)
        coordinator.requestFocus(focusRequest)
    }

    static func dismantleNSView(_ container: NSView, coordinator: Coordinator) { coordinator.detach() }

    @MainActor final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource {
        var parent: NativeTaskList?
        weak var table: NativeTaskTableView?
        weak var scroll: NSScrollView?
        private(set) var items: [NativeListItem] = []
        private var index: [String: Int] = [:]
        private var environment: NativeListEnvironment?
        private var prepared: [String: NativeHostCell] = [:]
        private var observers: [NSObjectProtocol] = []
        private var syncingSelection = false
        private var adjusting = false
        private var lastWidth: CGFloat = 0
        private var focusTick = Int.min
        private var detached = false
        private static let estimate: CGFloat = 36
        /// The shared table now belongs to a newer list once that list has taken it; this one then stays quiet.
        private var owns: Bool { !detached && table?.coordinator === self }

        // MARK: Data

        func apply(_ newItems: [NativeListItem], environment newEnvironment: NativeListEnvironment, animated: Bool, initial: Bool) {
            guard let table, owns else { return }
            let environmentChanged = environment.map { !$0.same(as: newEnvironment) } ?? true
            environment = newEnvironment
            let oldIDs = items.map(\.id), newIDs = newItems.map(\.id)
            let oldItems = items
            items = newItems
            index = Dictionary(newItems.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            lastWidth = width
            if initial || oldIDs != newIDs {
                let difference = newIDs.difference(from: oldIDs)
                let changes = difference.insertions.count + difference.removals.count
                if initial || oldIDs.isEmpty || changes > 40 {
                    measureForFirstScreen()
                    syncingSelection = true
                    table.reloadData()
                    syncingSelection = false
                    restoreScroll()
                } else {
                    let removed = IndexSet(difference.removals.map { if case .remove(let offset, _, _) = $0 { return offset }; return 0 })
                    let inserted = IndexSet(difference.insertions.map { if case .insert(let offset, _, _) = $0 { return offset }; return 0 })
                    for row in inserted { _ = measure(row) }
                    syncingSelection = true
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = animated ? 0.2 : 0
                        context.allowsImplicitAnimation = animated
                        table.beginUpdates()
                        if !removed.isEmpty { table.removeRows(at: removed, withAnimation: animated ? .effectFade : []) }
                        if !inserted.isEmpty { table.insertRows(at: inserted, withAnimation: animated ? .effectFade : []) }
                        table.endUpdates()
                    }
                    syncingSelection = false
                    refreshVisible(old: oldItems, force: environmentChanged)
                }
            } else {
                refreshVisible(old: oldItems, force: environmentChanged)
            }
            syncSelection()
        }

        /// Re-hosts visible lines whose content changed; lines whose token is unchanged keep their rendered content.
        private func refreshVisible(old: [NativeListItem], force: Bool) {
            guard let table else { return }
            let oldTokens = Dictionary(old.map { ($0.id, $0.token) }, uniquingKeysWith: { first, _ in first })
            var changed = IndexSet()
            let visible = table.rows(in: table.visibleRect)
            for row in visible.lowerBound..<visible.upperBound where items.indices.contains(row) {
                let item = items[row]
                guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? NativeHostCell else { continue }
                let headerLike = item.kind != .task
                if force || headerLike || oldTokens[item.id] != item.token || cell.itemID != item.id {
                    configure(cell, item)
                    if NativeListHeights.shared.height(item, width: width) == nil {
                        _ = measure(row, cell: cell)
                        changed.insert(row)
                    }
                }
            }
            if !changed.isEmpty { noteHeights(changed) }
        }

        private var width: CGFloat {
            let live = table?.tableColumns.first?.width ?? 0
            if live > 50, let scroll, scroll.frame.width > 50 { return live.rounded() }
            return max(1, NativeListHeights.shared.lastWidth)
        }

        private func rootView(_ item: NativeListItem) -> AnyView {
            guard let environment else { return AnyView(EmptyView()) }
            let id = item.id
            return AnyView(NativeHostedLine(build: item.content, environment: environment, measured: { [weak self] height in
                MainActor.assumeIsolated { self?.reported(height, for: id) }
            }).id(id))
        }

        private func configure(_ cell: NativeHostCell, _ item: NativeListItem) {
            cell.itemID = item.id; cell.token = item.token
            cell.controller.rootView = rootView(item)
        }

        /// Measures one line at the table's width, keeping the cell for display.
        @discardableResult private func measure(_ row: Int, cell given: NativeHostCell? = nil) -> CGFloat {
            guard items.indices.contains(row), width > 50 else { return Self.estimate }
            let item = items[row]
            if given == nil, let height = NativeListHeights.shared.height(item, width: width) { return height }
            let cell: NativeHostCell
            if let given { cell = given }
            else if let ready = prepared[item.id] { cell = ready }
            else {
                cell = (table?.makeView(withIdentifier: NativeHostCell.reuse, owner: nil) as? NativeHostCell) ?? NativeHostCell()
                configure(cell, item)
                prepared[item.id] = cell
            }
            if cell.itemID != item.id || cell.token != item.token { configure(cell, item) }
            let size = cell.controller.sizeThatFits(in: NSSize(width: width, height: 100_000))
            let height = max(1, size.height)
            NativeListHeights.shared.store(item, width: width, height: height)
            return height
        }

        /// Lines report their own height as they render; a change (a note prepared, text size) resizes the row.
        private func reported(_ height: CGFloat, for id: String) {
            guard owns, let row = index[id], items.indices.contains(row), height > 0 else { return }
            let item = items[row]
            let known = NativeListHeights.shared.height(item, width: width)
            guard known == nil || abs((known ?? 0) - height) > 0.5 else { return }
            NativeListHeights.shared.store(item, width: width, height: height)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.owns, self.index[id] == row else { return }
                self.noteHeights(IndexSet(integer: row))
            }
        }

        private func noteHeights(_ rows: IndexSet) {
            guard let table, let scroll, !rows.isEmpty else { return }
            let clip = scroll.contentView
            let top = clip.bounds.minY
            let before = rows.filter { table.rect(ofRow: $0).maxY <= top + 0.5 }.reduce(CGFloat(0)) { $0 + table.rect(ofRow: $1).height }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                table.noteHeightOfRows(withIndexesChanged: rows)
            }
            // Rows above the viewport that changed height must not move what is on screen.
            let after = rows.filter { $0 < table.numberOfRows && table.rect(ofRow: $0).maxY <= top + 0.5 }.reduce(CGFloat(0)) { $0 + table.rect(ofRow: $1).height }
            if abs(after - before) > 0.5 {
                adjusting = true
                clip.scroll(to: NSPoint(x: 0, y: top + after - before)); scroll.reflectScrolledClipView(clip)
                adjusting = false
            }
        }

        /// Before the table loads, measure the lines that will be on screen (from the remembered anchor), so no frame
        /// shows an estimated height.
        private func measureForFirstScreen() {
            prepared.removeAll()
            let visible = max(scroll?.contentView.bounds.height ?? 0, 900)
            var start = 0
            if let key = parent?.scrollKey, let bookmark = environment?.workspace.scrollBookmarks[key],
               let id = [bookmark.taskID, bookmark.nextID].compactMap({ $0 }).first(where: { id in items.contains { $0.taskID == id } }),
               let row = items.firstIndex(where: { $0.taskID == id }) { start = max(0, row - 2) }
            var y: CGFloat = 0, row = start
            while row < items.count, y < visible + 200 { y += measure(row); row += 1 }
        }

        private func restoreScroll() {
            guard let table, let scroll, let key = parent?.scrollKey, let bookmark = environment?.workspace.scrollBookmarks[key] else {
                scroll?.contentView.scroll(to: .zero); return
            }
            let clip = scroll.contentView
            if let id = [bookmark.taskID, bookmark.nextID].compactMap({ $0 }).first(where: { id in items.contains { $0.taskID == id } }),
               let row = items.firstIndex(where: { $0.taskID == id }) {
                table.layoutSubtreeIfNeeded()
                let y = max(0, table.rect(ofRow: row).minY - bookmark.relativeY)
                clip.scroll(to: NSPoint(x: 0, y: y)); scroll.reflectScrolledClipView(clip)
            } else {
                clip.scroll(to: .zero); scroll.reflectScrolledClipView(clip)
            }
        }

        // MARK: Observation

        func observe() {
            guard let scroll, let table else { return }
            scroll.contentView.postsBoundsChangedNotifications = true
            table.postsFrameChangedNotifications = true
            observers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.scrolled() }
            })
            observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: table, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.resized() }
            })
        }

        /// Lines scrolled into view are measured before they draw.
        private func scrolled() {
            guard owns, !adjusting, let table, let scroll else { return }
            var rect = scroll.contentView.bounds; rect.origin.y -= 150; rect.size.height += 300
            let range = table.rows(in: rect)
            var changed = IndexSet()
            for row in range.lowerBound..<range.upperBound where items.indices.contains(row) {
                if NativeListHeights.shared.height(items[row], width: width) == nil {
                    let height = measure(row)
                    if abs(height - table.rect(ofRow: row).height) > 0.5 { changed.insert(row) }
                }
            }
            if !changed.isEmpty { noteHeights(changed) }
        }

        private func resized() {
            guard owns, let table, let scroll, scroll.frame.width > 50 else { return }
            if width > 50 { NativeListHeights.shared.lastWidth = width }
            guard abs(width - lastWidth) > 0.5 else { return }
            lastWidth = width
            prepared.removeAll()
            let visible = table.rows(in: table.visibleRect)
            for row in visible.lowerBound..<visible.upperBound { _ = measure(row, cell: table.view(atColumn: 0, row: row, makeIfNecessary: false) as? NativeHostCell) }
            noteHeights(IndexSet(integersIn: 0..<items.count))
        }

        func detach() {
            if table?.coordinator === self {
                table?.coordinator = nil; table?.delegate = nil; table?.dataSource = nil; table?.target = nil
            }
            detached = true
            observers.forEach(NotificationCenter.default.removeObserver); observers.removeAll()
            prepared.removeAll()
        }

        // MARK: Table

        func numberOfRows(in tableView: NSTableView) -> Int { items.count }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard items.indices.contains(row) else { return Self.estimate }
            return NativeListHeights.shared.height(items[row], width: width) ?? Self.estimate
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard items.indices.contains(row) else { return nil }
            let item = items[row]
            if let cell = prepared.removeValue(forKey: item.id) {
                if cell.token != item.token { configure(cell, item) }
                return cell
            }
            let cell = (tableView.makeView(withIdentifier: NativeHostCell.reuse, owner: nil) as? NativeHostCell) ?? NativeHostCell()
            if cell.itemID != item.id || cell.token != item.token || item.kind != .task { configure(cell, item) }
            return cell
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { items.indices.contains(row) && items[row].kind == .task }

        func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
            proposed.filteredIndexSet { items.indices.contains($0) && items[$0].kind == .task }
        }

        func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
            items.indices.contains(row) ? items[row].typeSelect : nil
        }

        func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { false }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard owns, !syncingSelection, let table, let parent, parent.isCurrent() else { return }
            let ids = Set(table.selectedRowIndexes.compactMap { items.indices.contains($0) ? items[$0].taskID : nil })
            parent.selectionChanged(ids)
        }

        /// Follows the workspace selection without making the list's body depend on it.
        func watchSelection() {
            guard !detached, let workspace = environment?.workspace else { return }
            withObservationTracking { _ = workspace.selection } onChange: { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.syncSelection(); self?.watchSelection() } }
            }
        }

        /// Shows the workspace selection in the table (a new task, Escape, the inspector, undo).
        func syncSelection() {
            guard owns, let table, let workspace = environment?.workspace, let parent else { return }
            let selection = parent.isCurrent() ? workspace.selection : []
            let rows = IndexSet(items.indices.filter { items[$0].taskID.map(selection.contains) == true })
            guard rows != table.selectedRowIndexes else { return }
            syncingSelection = true
            table.selectRowIndexes(rows, byExtendingSelection: false)
            syncingSelection = false
        }

        @objc func doubleClicked(_ sender: Any?) {
            guard let table, let parent, table.clickedRow >= 0, items.indices.contains(table.clickedRow), let id = items[table.clickedRow].taskID else { return }
            let selected = Set(table.selectedRowIndexes.compactMap { items.indices.contains($0) ? items[$0].taskID : nil })
            let ids = selected.contains(id) ? selected : [id]
            if ids.count == 1, let only = ids.first { parent.open(only) }
        }

        func menu(forRow row: Int) -> NSMenu? {
            guard let table, let parent else { return nil }
            var ids: Set<String> = []
            if row >= 0, items.indices.contains(row), let id = items[row].taskID {
                let selected = Set(table.selectedRowIndexes.compactMap { items.indices.contains($0) ? items[$0].taskID : nil })
                ids = selected.contains(id) ? selected : [id]
            } else if row >= 0 { return nil }
            guard let environment else { return nil }
            return NSHostingMenu(rootView: parent.menu(ids).environment(environment.store).environment(environment.workspace))
        }

        func deleteSelection() -> Bool {
            guard let table, let parent, !table.selectedRowIndexes.isEmpty else { return false }
            parent.delete(); return true
        }

        func focusChanged(_ focused: Bool) { parent?.focusChanged(focused) }

        func requestFocus(_ tick: Int) {
            guard tick != focusTick else { return }
            focusTick = tick
            DispatchQueue.main.async { [weak self] in
                guard let table = self?.table, let window = table.window, window.firstResponder !== table else { return }
                window.makeFirstResponder(table)
            }
        }

        // MARK: Dragging

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard items.indices.contains(row), let id = items[row].taskID, let task = environment?.store.record("tasks", id: id), !task.completed else { return nil }
            let item = NSPasteboardItem()
            item.setString(task.title, forType: .string)
            if let data = try? TaskfoldJSONEncoder().encode([id]) { item.setData(data, forType: NSPasteboard.PasteboardType(UTType.taskfoldTask.identifier)) }
            return item
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
            guard let parent, let first = rowIndexes.first, items.indices.contains(first), let id = items[first].taskID else { return }
            _ = parent.dragTasks(id)
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            environment?.workspace.drag.end()
        }
    }
}
