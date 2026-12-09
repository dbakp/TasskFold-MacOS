import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// One line of the AppKit task list. Task lines are drawn by `AppKitTaskCell`; headers, empty states and drop strips
/// keep their SwiftUI views, hosted in a reused cell (there are only a few per list).
struct AppKitListLine {
    enum Kind: Equatable { case task, header, spacer, add }
    let id: String
    let kind: Kind
    var task: Record? = nil
    /// The group (day, section or scope key) the line belongs to; drops on a task line land in it.
    var day = ""
    /// What else decides a hosted line's content and height.
    var token = ""
    /// A blank line of this height, drawn by nothing.
    var blank: CGFloat? = nil
    var content: (() -> AnyView)? = nil
    /// An inline "New task" line: what a click starts.
    var add: (() -> Void)? = nil
    var taskID: String? { task?.id }
}

/// What hosted lines read from the environment. The list's SwiftUI environment does not reach views hosted in table
/// cells, so the values they depend on are passed across.
struct AppKitHostedEnvironment {
    let store: Store
    let workspace: Workspace
    let printCommand: TaskPrintCommand
    var flight: FoldFlight?
    var scope: TaskScope
}

private struct AppKitHostedLine: View {
    let build: () -> AnyView
    let environment: AppKitHostedEnvironment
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
            .environment(\.taskRowScope, environment.scope)
    }
}

/// Measured heights of hosted lines; they survive section switches.
@MainActor private final class AppKitHostedHeights {
    static let shared = AppKitHostedHeights()
    private var values: [String: (token: String, width: CGFloat, height: CGFloat)] = [:]
    var lastWidth: CGFloat = 0
    func height(_ line: AppKitListLine, width: CGFloat) -> CGFloat? {
        guard let entry = values[line.id], entry.width == width, entry.token == line.token else { return nil }
        return entry.height
    }
    func store(_ line: AppKitListLine, width: CGFloat, height: CGFloat) {
        if values.count > 5_000 { values.removeAll(keepingCapacity: true) }
        values[line.id] = (line.token, width, height)
    }
}

/// Keeps each window's table between section switches, so a switch swaps the lines instead of building a new table.
@MainActor final class AppKitTableShelf {
    private static let shelves = NSMapTable<Workspace, AppKitTableShelf>(keyOptions: .weakMemory, valueOptions: .strongMemory)
    static func shelf(for workspace: Workspace) -> AppKitTableShelf {
        if let shelf = shelves.object(forKey: workspace) { return shelf }
        let shelf = AppKitTableShelf(); shelves.setObject(shelf, forKey: workspace); return shelf
    }
    var scroll: NSScrollView?
}

final class AppKitTableContainer: NSView { override var isFlipped: Bool { true } }

/// A cell hosting one SwiftUI line (a header, an empty state, a drop strip).
final class AppKitHostCell: NSTableCellView {
    static let reuse = NSUserInterfaceItemIdentifier("taskfold.appkitHostedLine")
    let controller = NSHostingController<AnyView>(rootView: AnyView(EmptyView()))
    var lineID = ""
    var token: String?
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
    /// The hosting view always fills the cell. Its autoresizing mask only scales the size it had, so a view that was ever
    /// 0 pt tall (measuring a line can leave it so) stayed 0 pt and drew the line off-centre, cut by the row.
    private func fillCell() { if controller.view.frame != bounds { controller.view.frame = bounds } }
    override func layout() { super.layout(); fillCell() }
    override func resizeSubviews(withOldSize oldSize: NSSize) { super.resizeSubviews(withOldSize: oldSize); fillCell() }
}

final class AppKitBlankCell: NSView {
    static let reuse = NSUserInterfaceItemIdentifier("taskfold.appkitBlankLine")
    override func isAccessibilityElement() -> Bool { false }
}

/// The "New task" line at the end of a list or section (design review mac-task-ui, B1): a crimson plus and a secondary
/// label, 32 pt tall, a hover fill. It is not a task: the table never selects it.
final class AppKitAddCell: NSView {
    static let reuse = NSUserInterfaceItemIdentifier("taskfold.appkitAddLine")
    static let height: CGFloat = 32
    var action: (() -> Void)?
    private var hovering = false { didSet { needsDisplay = true } }
    private var pressing = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.reuse
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("New task")
        setAccessibilityIdentifier("addTaskInline")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseDown(with event: NSEvent) { pressing = true }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        pressing = false
        if inside { action?() }
    }
    override func accessibilityPerformPress() -> Bool { action?(); return action != nil }
    override func draw(_ dirtyRect: NSRect) {
        let inset = AppKitRowLayout.inset
        if hovering || pressing {
            (pressing ? AKPalette.brand(Brand.ink, 0.09, dark: 0.11) : AKPalette.hover).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: 1), xRadius: DS.Radius.s, yRadius: DS.Radius.s).fill()
        }
        let plus = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold).applying(NSImage.SymbolConfiguration(paletteColors: [AKPalette.accent])))
        let check = NSRect(x: inset + AppKitRowLayout.padding, y: 0, width: DS.Space.xxxl, height: bounds.height)
        if let plus {
            plus.draw(in: NSRect(x: check.midX - plus.size.width / 2, y: bounds.midY - plus.size.height / 2, width: plus.size.width, height: plus.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let text = NSAttributedString(string: "New task", attributes: [.font: AKFont.title, .foregroundColor: AKPalette.secondary])
        let size = text.size()
        text.draw(at: NSPoint(x: check.maxX + AppKitRowLayout.gap, y: bounds.midY - size.height / 2))
    }
}

/// The insertion line over the table while a task is dragged between rows: the same 8 pt dot and 2 pt line as
/// `InsertionIndicator`, with the band hint at its trailing end.
final class AppKitDropIndicator: NSView {
    var hint: String? { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let accent = AKPalette.accent
        var right = bounds.maxX
        if let hint {
            let text = NSAttributedString(string: hint, attributes: [.font: NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: .caption2).pointSize, weight: .semibold), .foregroundColor: accent])
            let size = text.size()
            let capsule = NSRect(x: bounds.maxX - size.width - 16, y: bounds.midY - size.height / 2 - 2, width: size.width + 16, height: size.height + 4)
            NSColor.controlBackgroundColor.setFill()
            let path = NSBezierPath(roundedRect: capsule, xRadius: capsule.height / 2, yRadius: capsule.height / 2); path.fill()
            accent.withAlphaComponent(0.35).setStroke(); path.lineWidth = 1; path.stroke()
            text.draw(at: NSPoint(x: capsule.minX + 8, y: capsule.minY + 2))
            right = capsule.minX - DS.Space.s
        }
        accent.setFill()
        NSBezierPath(ovalIn: NSRect(x: 0, y: bounds.midY - 4, width: 8, height: 8)).fill()
        NSRect(x: 8, y: bounds.midY - 1, width: max(0, right - 8), height: 2).fill()
    }
}

/// The task table: AppKit owns rows, selection, keyboard, type-select, dragging and the context menu.
final class AppKitTaskTableView: NSTableView {
    weak var coordinator: AppKitTaskList.Coordinator?
    /// Set when the press being tracked became a drag.
    var pressDragged = false
    /// A plain single click on a task row opens its details popover once the button comes up without a drag. The table
    /// tracks the press inside `super.mouseDown` (selection, drag, double-click), so the outcome is known when it returns.
    /// The row's own controls (the check, disclosure, date) take their clicks themselves and never get here.
    override func mouseDown(with event: NSEvent) {
        let row = row(at: convert(event.locationInWindow, from: nil))
        let plain = event.clickCount == 1 && event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty
        let origin = NSEvent.mouseLocation
        pressDragged = false
        coordinator?.pressBegan()
        super.mouseDown(with: event)
        // A drag session may start after the tracking returns; a button still down or a pointer that travelled is a drag too.
        let here = NSEvent.mouseLocation
        let dragged = pressDragged || NSEvent.pressedMouseButtons & 1 != 0 || hypot(here.x - origin.x, here.y - origin.y) > 4
        coordinator?.pressEnded(clickedRow: plain && !dragged ? row : nil)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        return coordinator?.menu(forRow: row) ?? super.menu(for: event)
    }
    override func keyDown(with event: NSEvent) {
        // Delete and Forward Delete remove the selection, as `.onDeleteCommand` did on the List.
        if [51, 117].contains(event.keyCode), event.modifierFlags.intersection([.command, .option, .control]).isEmpty, coordinator?.deleteSelection() == true { return }
        // ⌥⌘→ / ⌥⌘← indent and outdent the selected task: layout-independent twins of ⌘] / ⌘[ (the Task menu keeps those), for keyboards
        // that cannot type the brackets. Only the focused list gets here, so ⌥⌘arrows keep their text meaning inside any field.
        if [123, 124].contains(event.keyCode), event.modifierFlags.intersection([.command, .option, .control, .shift]) == [.command, .option], coordinator?.indentSelection(outdent: event.keyCode == 123) == true { return }
        super.keyDown(with: event)
    }
    @objc func delete(_ sender: Any?) { _ = coordinator?.deleteSelection() }
    /// Edit ▸ Delete is available only with a selection, as the List's `onDeleteCommand` was.
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(delete(_:)) { return !selectedRowIndexes.isEmpty }
        return super.validateUserInterfaceItem(item)
    }
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if responder is AppKitRowHotspot { return true }
        return super.validateProposedFirstResponder(responder, for: event)
    }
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
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let operation = super.draggingUpdated(sender)
        if !operation.isEmpty { coordinator?.track(sender) }
        return operation
    }
    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        super.draggingExited(sender)
        coordinator?.dropExited()
    }
    /// The whole row is the cell: no intercell offsets.
    override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
        let rect = rect(ofRow: row)
        return NSRect(x: 0, y: rect.minY, width: bounds.width, height: rect.height)
    }
}

struct AppKitTaskList: NSViewRepresentable {
    let lines: [AppKitListLine]
    let context: AppKitRowContext
    let hosted: AppKitHostedEnvironment
    let handle: ListNativeHandle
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
        let container = AppKitTableContainer()
        let shelf = AppKitTableShelf.shelf(for: hosted.workspace)
        let scroll = shelf.scroll ?? Self.makeScrollView()
        shelf.scroll = scroll
        scroll.removeFromSuperview()
        scroll.frame = container.bounds
        scroll.autoresizingMask = [.width, .height]
        container.addSubview(scroll)
        let table = scroll.documentView as! AppKitTaskTableView
        table.coordinator = coordinator
        table.target = coordinator
        table.delegate = coordinator
        table.dataSource = coordinator
        coordinator.table = table
        coordinator.scroll = scroll
        coordinator.observe()
        coordinator.apply(lines, animated: false, initial: true)
        coordinator.watchSelection()
        coordinator.watchDrag()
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
        let table = AppKitTaskTableView()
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
        table.rowHeight = 32
        table.focusRingType = .none
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.verticalMotionCanBeginDrag = true
        table.draggingDestinationFeedbackStyle = .none
        table.setDraggingSourceOperationMask([.move, .copy], forLocal: true)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.registerForDraggedTypes([NSPasteboard.PasteboardType(UTType.taskfoldTask.identifier)])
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
        coordinator.update(lines, animated: animation)
        coordinator.requestFocus(focusRequest)
    }

    static func dismantleNSView(_ container: NSView, coordinator: Coordinator) { coordinator.detach() }

    @MainActor final class Coordinator: NSObject, NSTableViewDelegate, NSTableViewDataSource {
        var parent: AppKitTaskList?
        weak var table: AppKitTaskTableView?
        weak var scroll: NSScrollView?
        private(set) var lines: [AppKitListLine] = []
        private var index: [String: Int] = [:]
        private var taskRows: [String: [Int]] = [:]
        private var prepared: [String: AppKitHostCell] = [:]
        private var observers: [NSObjectProtocol] = []
        private var syncingSelection = false
        private var adjusting = false
        private var lastWidth: CGFloat = 0
        private var focusTick = Int.min
        private var detached = false
        private var proposedByTable = false
        private let indicator = AppKitDropIndicator()
        private static let estimate: CGFloat = 36
        /// The shared table belongs to a newer list once that list has taken it; this one then stays quiet.
        private var owns: Bool { !detached && table?.coordinator === self }
        private var context: AppKitRowContext? { parent?.context }

        // MARK: Data

        private var pending: (lines: [AppKitListLine], animated: Bool)?
        private var deferred = false
        /// Rows leaving the list wait one turn of the run loop: a check made from a row draws the list once between
        /// the commit and the start of its linger, and the row must not leave and come back (its fold would be lost).
        func update(_ newLines: [AppKitListLine], animated: Bool) {
            pending = (newLines, animated)
            if deferred { return }
            if newLines.count < lines.count {
                deferred = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.deferred = false
                    if let pending = self.pending { self.pending = nil; self.apply(pending.lines, animated: pending.animated, initial: false) }
                }
                return
            }
            pending = nil
            apply(newLines, animated: animated, initial: false)
        }

        func apply(_ newLines: [AppKitListLine], animated: Bool, initial: Bool) {
            guard let table, owns else { return }
            let oldIDs = lines.map(\.id), newIDs = newLines.map(\.id)
            let oldLines = lines
            lines = newLines
            index = Dictionary(newLines.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            var rows: [String: [Int]] = [:]
            for (row, line) in newLines.enumerated() { if let id = line.taskID { rows[id, default: []].append(row) } }
            taskRows = rows
            lastWidth = width
            if initial || oldIDs != newIDs {
                let difference = newIDs.difference(from: oldIDs)
                let changes = difference.insertions.count + difference.removals.count
                if initial || oldIDs.isEmpty || changes > 40 {
                    measureHostedForFirstScreen()
                    syncingSelection = true
                    table.reloadData()
                    syncingSelection = false
                    if initial { scroll?.contentView.scroll(to: .zero); scroll.map { $0.reflectScrolledClipView($0.contentView) } }
                } else {
                    let removed = IndexSet(difference.removals.map { if case .remove(let offset, _, _) = $0 { return offset }; return 0 })
                    let inserted = IndexSet(difference.insertions.map { if case .insert(let offset, _, _) = $0 { return offset }; return 0 })
                    // Rows on their way out keep showing while they fade; the scroll memory must not anchor on them.
                    for row in removed where row < table.numberOfRows { (table.view(atColumn: 0, row: row, makeIfNecessary: false) as? AppKitTaskCell)?.leftTable() }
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
                    refreshVisible(old: oldLines)
                }
            } else {
                refreshVisible(old: oldLines)
                // Every row's height may have changed (density, text size): the table re-asks for all of them.
                if oldLines.count == newLines.count, let first = newLines.firstIndex(where: { $0.task != nil }), oldLines[first].token != newLines[first].token {
                    noteHeights(IndexSet(integersIn: 0..<newLines.count))
                }
            }
            syncSelection()
            updateIndicator()
        }

        /// Reconfigures visible lines whose content changed and corrects heights that changed with it.
        private func refreshVisible(old: [AppKitListLine]) {
            guard let table, let context else { return }
            let oldLines = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var changed = IndexSet()
            let visible = table.rows(in: table.visibleRect)
            for row in visible.lowerBound..<visible.upperBound where lines.indices.contains(row) {
                let line = lines[row]
                let view = table.view(atColumn: 0, row: row, makeIfNecessary: false)
                if let cell = view as? AppKitTaskCell, let task = line.task {
                    if cell.task != task || cell.signature != line.token || cell.taskID != task.id || cell.context !== context {
                        cell.configure(task, signature: line.token, context: context)
                    }
                    if abs(taskHeight(row) - table.rect(ofRow: row).height) > 0.01 { changed.insert(row) }
                } else if let cell = view as? AppKitHostCell, line.content != nil {
                    if line.kind == .header || oldLines[line.id]?.token != line.token || cell.lineID != line.id {
                        configure(cell, line)
                        if AppKitHostedHeights.shared.height(line, width: width) == nil { _ = measure(row, cell: cell); changed.insert(row) }
                    }
                }
            }
            if !changed.isEmpty { noteHeights(changed) }
        }

        private var width: CGFloat {
            let live = table?.tableColumns.first?.width ?? 0
            if live > 50, let scroll, scroll.frame.width > 50 { return live.rounded() }
            return max(1, AppKitHostedHeights.shared.lastWidth)
        }

        // MARK: Heights

        private func taskHeight(_ row: Int) -> CGFloat {
            guard let context, lines.indices.contains(row), let task = lines[row].task else { return Self.estimate }
            let w = width
            if let known = AppKitRowHeights.shared.height(for: task, signature: lines[row].token, width: w) { return known }
            let height = AppKitTaskCell.measure(task, context: context, width: w)
            AppKitRowHeights.shared.store(height, for: task, signature: lines[row].token, width: w)
            return height
        }

        private func rootView(_ line: AppKitListLine) -> AnyView {
            guard let parent, let content = line.content else { return AnyView(EmptyView()) }
            let id = line.id
            return AnyView(AppKitHostedLine(build: content, environment: parent.hosted, measured: { [weak self] height in
                MainActor.assumeIsolated { self?.reported(height, for: id) }
            }).id(id))
        }

        private func configure(_ cell: AppKitHostCell, _ line: AppKitListLine) {
            cell.lineID = line.id; cell.token = line.token
            cell.controller.rootView = rootView(line)
        }

        /// Measures one hosted line at the table's width, keeping the cell for display.
        @discardableResult private func measure(_ row: Int, cell given: AppKitHostCell? = nil) -> CGFloat {
            guard lines.indices.contains(row), width > 50 else { return Self.estimate }
            let line = lines[row]
            if given == nil, let height = AppKitHostedHeights.shared.height(line, width: width) { return height }
            let cell: AppKitHostCell
            if let given { cell = given }
            else if let ready = prepared[line.id] { cell = ready }
            else {
                cell = (table?.makeView(withIdentifier: AppKitHostCell.reuse, owner: nil) as? AppKitHostCell) ?? AppKitHostCell()
                configure(cell, line)
                prepared[line.id] = cell
            }
            if cell.lineID != line.id || cell.token != line.token { configure(cell, line) }
            let size = cell.controller.sizeThatFits(in: NSSize(width: width, height: 100_000))
            let height = max(1, size.height)
            AppKitHostedHeights.shared.store(line, width: width, height: height)
            return height
        }

        /// Hosted lines report their own height as they render (a drop zone opening during a drag).
        private func reported(_ height: CGFloat, for id: String) {
            guard owns, let row = index[id], lines.indices.contains(row), height > 0 else { return }
            let line = lines[row]
            let known = AppKitHostedHeights.shared.height(line, width: width)
            guard known == nil || abs((known ?? 0) - height) > 0.5 else { return }
            AppKitHostedHeights.shared.store(line, width: width, height: height)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.owns, self.index[id] == row else { return }
                self.noteHeights(IndexSet(integer: row))
            }
        }

        /// A task row's content changed height after it was shown.
        private func taskHeightChanged(_ id: String) {
            guard owns, let rows = taskRows[id] else { return }
            DispatchQueue.main.async { [weak self] in self?.noteHeights(IndexSet(rows)) }
        }

        private func noteHeights(_ rows: IndexSet) {
            guard let table, let scroll, !rows.isEmpty else { return }
            let clip = scroll.contentView
            let top = clip.bounds.minY
            let valid = rows.filteredIndexSet { $0 < table.numberOfRows }
            let before = valid.filter { table.rect(ofRow: $0).maxY <= top + 0.5 }.reduce(CGFloat(0)) { $0 + table.rect(ofRow: $1).height }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                table.noteHeightOfRows(withIndexesChanged: valid)
            }
            // Rows above the viewport that changed height must not move what is on screen.
            let after = valid.filter { $0 < table.numberOfRows && table.rect(ofRow: $0).maxY <= top + 0.5 }.reduce(CGFloat(0)) { $0 + table.rect(ofRow: $1).height }
            if abs(after - before) > 0.5 {
                adjusting = true
                clip.scroll(to: NSPoint(x: 0, y: top + after - before)); scroll.reflectScrolledClipView(clip)
                adjusting = false
            }
            updateIndicator()
        }

        /// Hosted lines near the top are measured before the table loads, so no frame shows an estimated height.
        private func measureHostedForFirstScreen() {
            prepared.removeAll()
            let visible = max(scroll?.contentView.bounds.height ?? 0, 900)
            var y: CGFloat = 0, row = 0
            while row < lines.count, y < visible + 400 {
                let line = lines[row]
                if line.task != nil { y += taskHeight(row) } else if line.kind == .add { y += AppKitAddCell.height } else if let blank = line.blank { y += blank } else { y += measure(row) }
                row += 1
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
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    MainActor.assumeIsolated {
                        guard let self, let window = note.object as? NSWindow, window === self.table?.window else { return }
                        self.refreshEmphasis()
                    }
                })
            }
        }

        /// Hosted lines scrolled into view are measured before they draw.
        private func scrolled() {
            guard owns, !adjusting, let table, let scroll else { return }
            var rect = scroll.contentView.bounds; rect.origin.y -= 150; rect.size.height += 300
            let range = table.rows(in: rect)
            var changed = IndexSet()
            for row in range.lowerBound..<range.upperBound where lines.indices.contains(row) && lines[row].content != nil {
                if AppKitHostedHeights.shared.height(lines[row], width: width) == nil {
                    let height = measure(row)
                    if abs(height - table.rect(ofRow: row).height) > 0.5 { changed.insert(row) }
                }
            }
            if !changed.isEmpty { noteHeights(changed) }
        }

        private func resized() {
            guard owns, let table, let scroll, scroll.frame.width > 50 else { return }
            if width > 50 { AppKitHostedHeights.shared.lastWidth = width }
            guard abs(width - lastWidth) > 0.5 else { return }
            lastWidth = width
            prepared.removeAll()
            let visible = table.rows(in: table.visibleRect)
            for row in visible.lowerBound..<visible.upperBound where lines.indices.contains(row) && lines[row].content != nil {
                _ = measure(row, cell: table.view(atColumn: 0, row: row, makeIfNecessary: false) as? AppKitHostCell)
            }
            noteHeights(IndexSet(integersIn: 0..<lines.count))
        }

        func detach() {
            if table?.coordinator === self {
                table?.coordinator = nil; table?.delegate = nil; table?.dataSource = nil; table?.target = nil
            }
            indicator.removeFromSuperview()
            detached = true
            observers.forEach(NotificationCenter.default.removeObserver); observers.removeAll()
            if let menuObserver { NotificationCenter.default.removeObserver(menuObserver); self.menuObserver = nil }
            prepared.removeAll()
        }

        // MARK: Table

        func numberOfRows(in tableView: NSTableView) -> Int { lines.count }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard lines.indices.contains(row) else { return Self.estimate }
            let line = lines[row]
            if line.task != nil { return taskHeight(row) }
            if line.kind == .add { return AppKitAddCell.height }
            if let blank = line.blank { return blank }
            return AppKitHostedHeights.shared.height(line, width: width) ?? Self.estimate
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let rowView = AppKitTaskRowView()
            rowView.listEmphasized = emphasized
            return rowView
        }

        /// The list has focus in the key window: selected rows draw crimson with white ink.
        private var emphasized: Bool {
            guard let table, let window = table.window else { return false }
            return window.isKeyWindow && window.firstResponder === table
        }
        private func refreshEmphasis() {
            guard owns, let table else { return }
            let value = emphasized
            table.enumerateAvailableRowViews { rowView, _ in (rowView as? AppKitTaskRowView)?.listEmphasized = value }
        }

        func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
            for case let cell as AppKitTaskCell in rowView.subviews { cell.leftTable() }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard lines.indices.contains(row), let parent else { return nil }
            let line = lines[row]
            if let task = line.task {
                let cell = (tableView.makeView(withIdentifier: AppKitTaskCell.reuse, owner: nil) as? AppKitTaskCell) ?? AppKitTaskCell(handle: parent.handle, swipe: parent.context.swipe)
                cell.heightChanged = { [weak self] id, _ in self?.taskHeightChanged(id) }
                if cell.task != task || cell.signature != line.token || cell.context !== parent.context { cell.configure(task, signature: line.token, context: parent.context) }
                cell.enteredTable()
                return cell
            }
            if line.kind == .add {
                let cell = (tableView.makeView(withIdentifier: AppKitAddCell.reuse, owner: nil) as? AppKitAddCell) ?? AppKitAddCell(frame: NSRect(x: 0, y: 0, width: 400, height: AppKitAddCell.height))
                cell.action = line.add
                return cell
            }
            if line.content == nil {
                return (tableView.makeView(withIdentifier: AppKitBlankCell.reuse, owner: nil)) ?? { let view = AppKitBlankCell(); view.identifier = AppKitBlankCell.reuse; return view }()
            }
            if let cell = prepared.removeValue(forKey: line.id) {
                if cell.token != line.token { configure(cell, line) }
                return cell
            }
            let cell = (tableView.makeView(withIdentifier: AppKitHostCell.reuse, owner: nil) as? AppKitHostCell) ?? AppKitHostCell()
            if cell.lineID != line.id || cell.token != line.token || line.kind == .header { configure(cell, line) }
            return cell
        }

        /// The table row of a task line (its first, when the task shows in several groups). Nil once the section has moved
        /// on: the next list takes this table over (`makeNSView` re-parents it), and anything anchored to it would be torn
        /// down in the middle of SwiftUI's update.
        func row(forTask id: String) -> Int? { owns && isCurrent ? taskRows[id]?.first : nil }
        /// Whether this list still belongs to the section on screen.
        var isCurrent: Bool { parent?.isCurrent() != false }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { lines.indices.contains(row) && lines[row].kind == .task }

        func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
            proposed.filteredIndexSet { lines.indices.contains($0) && lines[$0].kind == .task }
        }

        func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
            lines.indices.contains(row) ? lines[row].task?.title : nil
        }

        func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { false }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard owns, !syncingSelection, let table, let parent, parent.isCurrent() else { return }
            let ids = Set(table.selectedRowIndexes.compactMap { lines.indices.contains($0) ? lines[$0].taskID : nil })
            parent.selectionChanged(ids)
        }

        /// Follows the workspace selection without making the list's body depend on it.
        func watchSelection() {
            guard !detached, let workspace = parent?.hosted.workspace else { return }
            withObservationTracking { _ = workspace.selection } onChange: { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.syncSelection(); self?.watchSelection() } }
            }
        }

        /// Shows the workspace selection in the table (a new task, Escape, the inspector, undo).
        func syncSelection() {
            guard owns, let table, let parent else { return }
            let selection = parent.isCurrent() ? parent.hosted.workspace.selection : []
            var rows = IndexSet()
            for id in selection { for row in taskRows[id] ?? [] { rows.insert(row) } }
            guard rows != table.selectedRowIndexes else { return }
            syncingSelection = true
            table.selectRowIndexes(rows, byExtendingSelection: false)
            syncingSelection = false
        }

        func pressBegan() { parent?.hosted.workspace.details.rowPressBegan() }

        /// The press ended; `row` is where a plain single click landed (nil for a drag or a modified click).
        func pressEnded(clickedRow row: Int?) {
            guard let details = parent?.hosted.workspace.details else { return }
            var id: String?
            if let row, owns, isCurrent, lines.indices.contains(row), lines[row].kind == .task { id = lines[row].taskID }
            details.rowPressEnded(open: id)
        }

        @objc func doubleClicked(_ sender: Any?) {
            guard let table, let parent, table.clickedRow >= 0, lines.indices.contains(table.clickedRow), let id = lines[table.clickedRow].taskID else { return }
            // Double-click means "this task": it is selected alone and its details open.
            parent.open(id)
        }

        func menu(forRow row: Int) -> NSMenu? {
            guard let table, let parent else { return nil }
            var ids: Set<String> = []
            if row >= 0, lines.indices.contains(row), let id = lines[row].taskID {
                let selected = Set(table.selectedRowIndexes.compactMap { lines.indices.contains($0) ? lines[$0].taskID : nil })
                ids = selected.contains(id) ? selected : [id]
            } else if row >= 0 { return nil }
            let menu = NSHostingMenu(rootView: parent.menu(ids).environment(parent.hosted.store).environment(parent.hosted.workspace))
            markMenuTargets(ids, until: menu)
            return menu
        }

        private var menuTargets: Set<String> = []
        private var menuObserver: NSObjectProtocol?
        /// Outlines the rows the menu acts on until it closes.
        private func markMenuTargets(_ ids: Set<String>, until menu: NSMenu) {
            menuTargets = ids
            refreshMenuTargets()
            if let menuObserver { NotificationCenter.default.removeObserver(menuObserver) }
            menuObserver = NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: menu, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.menuTargets = []; self.refreshMenuTargets()
                    if let observer = self.menuObserver { NotificationCenter.default.removeObserver(observer); self.menuObserver = nil }
                }
            }
        }
        private func refreshMenuTargets() {
            guard let table else { return }
            table.enumerateAvailableRowViews { rowView, row in
                (rowView as? AppKitTaskRowView)?.menuTarget = lines.indices.contains(row) && lines[row].taskID.map(menuTargets.contains) == true
            }
        }

        func deleteSelection() -> Bool {
            guard let table, let parent, !table.selectedRowIndexes.isEmpty else { return false }
            parent.delete(); return true
        }

        /// Indent or outdent the single selected task, as the Task menu items do; false (key ignored) when it cannot move.
        func indentSelection(outdent: Bool) -> Bool {
            guard let workspace = parent?.hosted.workspace, workspace.actionSelection.count == 1, let id = workspace.actionSelection.first else { return false }
            if outdent { guard workspace.canOutdent(id) else { return false }; workspace.outdentTask(id) }
            else { guard workspace.canIndent(id) else { return false }; workspace.indentTask(id) }
            return true
        }

        func focusChanged(_ focused: Bool) {
            parent?.focusChanged(focused)
            DispatchQueue.main.async { [weak self] in self?.refreshEmphasis() }
        }

        func requestFocus(_ tick: Int) {
            guard tick != focusTick else { return }
            focusTick = tick
            DispatchQueue.main.async { [weak self] in
                guard let table = self?.table, let window = table.window, window.firstResponder !== table else { return }
                window.makeFirstResponder(table)
            }
        }

        // MARK: Dragging out

        func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
            guard lines.indices.contains(row), let task = lines[row].task, !task.completed else { return nil }
            let item = NSPasteboardItem()
            item.setString(task.title, forType: .string)
            if let data = try? TaskfoldJSONEncoder().encode([task.id]) { item.setData(data, forType: NSPasteboard.PasteboardType(UTType.taskfoldTask.identifier)) }
            return item
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
            // The press is a drag, not a click: the details popover closes and does not open on release.
            (tableView as? AppKitTaskTableView)?.pressDragged = true
            parent?.hosted.workspace.details.dragBegan()
            guard let parent, let first = rowIndexes.first, lines.indices.contains(first), let id = lines[first].taskID else { return }
            _ = parent.dragTasks(id)
        }

        func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            parent?.hosted.workspace.drag.end()
        }

        // MARK: Dropping between rows

        func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
            guard let (hovered, upper) = track(info) else { return [] }
            tableView.setDropRow(upper ? hovered : hovered + 1, dropOperation: .above)
            return .move
        }

        /// Proposes the slot under the pointer: before the hovered task in its upper half, before its successor in the
        /// lower half, as `RowDropDelegate` does. The table asks `validateDrop` only when the pointer enters another row,
        /// so the table view also calls this on every dragging update.
        @discardableResult func track(_ info: any NSDraggingInfo) -> (row: Int, upper: Bool)? {
            guard let table, let drag = parent?.hosted.workspace.drag, drag.active else { return nil }
            let point = table.convert(info.draggingLocation, from: nil)
            let hovered = table.row(at: point)
            guard lines.indices.contains(hovered), let task = lines[hovered].task else { return nil }
            let rect = table.rect(ofRow: hovered)
            let upper = point.y - rect.minY < rect.height / 2
            // Over a dragged row: no new slot.
            guard !drag.ids.contains(task.id) else { return (hovered, upper) }
            let day = lines[hovered].day
            proposedByTable = true
            drag.propose(raw: DragSlot(day: day, before: upper ? task.id : drag.successor(of: task.id, in: day)))
            return (hovered, upper)
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
            guard let workspace = parent?.hosted.workspace else { return false }
            let drag = workspace.drag
            defer { drag.end(); proposedByTable = false }
            guard let slot = drag.target, !drag.isNoop(slot) else { return false }
            return workspace.move(drag.ids, to: slot)
        }

        func dropExited() {
            guard proposedByTable, let drag = parent?.hosted.workspace.drag else { return }
            proposedByTable = false
            if let target = drag.target, target.before != nil, taskRows[target.before ?? ""] != nil { drag.propose(nil) }
        }

        /// Moves the insertion line to the slot the drag proposes (hosted end strips draw their own).
        func watchDrag() {
            guard !detached, let drag = parent?.hosted.workspace.drag else { return }
            withObservationTracking { _ = drag.target; _ = drag.bandHint; _ = drag.ids } onChange: { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateIndicator(); self?.watchDrag() } }
            }
        }

        private func updateIndicator() {
            guard let table, owns, let drag = parent?.hosted.workspace.drag else { indicator.isHidden = true; return }
            guard drag.active, let target = drag.target, let before = target.before,
                  let row = (taskRows[before] ?? []).first(where: { lines[$0].day == target.day }) else { indicator.isHidden = true; return }
            if indicator.superview !== table { table.addSubview(indicator) }
            let rect = table.rect(ofRow: row)
            indicator.frame = NSRect(x: AppKitRowLayout.inset, y: rect.minY - 5, width: table.bounds.width - AppKitRowLayout.inset * 2, height: 8)
            indicator.hint = drag.bandHint
            indicator.isHidden = false
        }
    }
}
