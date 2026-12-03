import SwiftUI

/// Calendar for a wide window: the period on the left (day columns for 3/5/week, a grid for month, twelve heat
/// months for year) and the selected day's tasks alongside. Tasks open in the inspector; days accept drops.
struct CalendarView: View {
    @AppStorage("mac.taskDensity") private var density = DS.Size.densityDefault
    var showsDayPanel = false
    /// The window's width, which decides whether the view switcher fits in the toolbar as segments (mac-r2 CAL-5).
    var windowWidth: CGFloat = 0
    @Environment(Store.self) private var store
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var page = 0
    private var quickAdd: String {
        get { workspace.quickAdd }
        nonmutating set { workspace.quickAdd = newValue }
    }
    @State private var referenceChoices: [String: String] = [:]
    @State private var quickAddVisible = false
    @State private var declinedGroups = Set<String>()
    @FocusState private var calendarFocused: Bool
    @FocusState private var taskListFocused: Bool
    @FocusState private var focusedCard: String?
    @FocusState private var focusedGridDay: String?
    @State private var gridNavigationActive = false
    @State private var yearNavigationActive = false
    /// Briefly highlights today's header when Today is pressed while today is already showing (mac-r2 CAL-3).
    @State private var todayFlash = false
    @Namespace private var dayNamespace
    /// "Schedule my day": the open proposal, shared by the planner (strip and ghosts), the panel and the keys.
    @State private var proposal = ScheduleProposal()
    private var proposing: Bool { proposal.isActive && mode == .day }

    private var calendar: Calendar { Calendar.current }
    private var today: Date { calendar.startOfDay(for: Date()) }
    private var mode: CalendarMode { workspace.calendarMode }
    private var selected: Date { workspace.calendarDay }
    private var layout: Animation? { Motion.respecting(reduceMotion, Motion.layout) }

    @State private var periodWork = CalendarWorkReading(work: ProductiveTaskReading(tasks: []))
    private func rebuildIndex() { periodWork = CalendarWorkReading(work: store.productiveReading, calendar: calendar) }
    private func tasks(on day: Date) -> [Record] {
        let key = Dates.day(day)
        return workspace.ordered(periodWork.rowsByDay[key] ?? [], day: key).sorted { a, b in
            if a.completed != b.completed { return !a.completed }
            return false
        }
    }
    private func open(on day: Date) -> Int { periodWork.open(on: Dates.day(day), excluding: workspace.completing) }

    // MARK: Period math

    private func start(of page: Int, mode: CalendarMode) -> Date {
        switch mode {
        case .day, .threeDay, .fiveDay: return calendar.date(byAdding: .day, value: page * (mode.days ?? 1), to: today)!
        case .week: return calendar.date(byAdding: .day, value: page * 7, to: startOfWeek(today))!
        case .month: return calendar.date(byAdding: .month, value: page, to: startOfMonth(today))!
        case .year: return calendar.date(byAdding: .year, value: page, to: startOfYear(today))!
        }
    }
    private func page(containing day: Date, mode: CalendarMode) -> Int {
        switch mode {
        case .day, .threeDay, .fiveDay:
            let delta = calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: day)).day ?? 0
            return Int((Double(delta) / Double(mode.days ?? 1)).rounded(.down))
        case .week: return calendar.dateComponents([.weekOfYear], from: startOfWeek(today), to: startOfWeek(day)).weekOfYear ?? 0
        case .month: return calendar.dateComponents([.month], from: startOfMonth(today), to: startOfMonth(day)).month ?? 0
        case .year: return calendar.dateComponents([.year], from: startOfYear(today), to: startOfYear(day)).year ?? 0
        }
    }
    private func startOfWeek(_ date: Date) -> Date { calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date }
    private func startOfMonth(_ date: Date) -> Date { calendar.dateInterval(of: .month, for: date)?.start ?? date }
    private func startOfYear(_ date: Date) -> Date { calendar.dateInterval(of: .year, for: date)?.start ?? date }
    private func days(from start: Date, count: Int) -> [Date] { (0..<count).map { calendar.date(byAdding: .day, value: $0, to: start)! } }
    private var periodTitle: String {
        let start = start(of: page, mode: mode)
        switch mode {
        case .year: return start.formatted(.dateTime.year())
        case .month: return start.formatted(.dateTime.month(.wide).year())
        // One line in the toolbar, in the app's day-month style (the locale decides the order): "Wednesday 2 December",
        // or "30 Nov – 6 Dec" for 3, 5 and 7 days. The year joins only when the period is not in the current year.
        case .day:
            let day = start.formatted(.dateTime.weekday(.wide).day().month(.wide))
            return calendar.isDate(start, equalTo: today, toGranularity: .year) ? day : day + " " + start.formatted(.dateTime.year())
        default:
            let end = calendar.date(byAdding: .day, value: (mode.days ?? 7) - 1, to: start)!
            let style = Date.FormatStyle.dateTime.day().month(.abbreviated)
            let range = start.formatted(style) + " – " + end.formatted(style)
            return calendar.isDate(start, equalTo: today, toGranularity: .year) && calendar.isDate(end, equalTo: today, toGranularity: .year)
                ? range : range + " " + end.formatted(.dateTime.year())
        }
    }

    // MARK: Body

    var body: some View {
        @Bindable var workspace = workspace
        GeometryReader { proxy in
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                if textSize.isAccessibilitySize { header }
                if periodWork.incomplete {
                    Label("Some work needs review. Calendar totals include only readable tasks.", systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16).padding(.bottom, 8)
                        .accessibilityIdentifier("calendarPartialWork")
                }
                Divider()
                Group {
                    switch mode {
                    case .day: hourlyPlanner
                    case .threeDay, .fiveDay, .week: dayColumns(days(from: start(of: page, mode: mode), count: mode.days ?? 7))
                    case .month: monthGrid(start(of: page, mode: mode))
                    case .year: yearGrid(start(of: page, mode: mode))
                    }
                }
                .id("\(mode.rawValue)-\(page)")
                .transition(reduceMotion ? .opacity : .panelReveal(distance: 24))
                .animation(layout, value: page)
                .animation(layout, value: mode)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .layoutPriority(1)
            if proposing && proxy.size.width >= 1000 {
                Divider()
                ScheduleProposalPanel(proposal: proposal).frame(width: 280).frame(maxHeight: .infinity)
            } else if showsDayPanel {
                Divider()
                dayPanel
                    .frame(width: min(300, max(240, proxy.size.width * 0.3)))
                    .frame(maxHeight: .infinity)
                    .transition(.identity)
            }
        }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: store.taskRevision, initial: true) { _, _ in rebuildIndex() }
        .onChange(of: store.archivedProjectIDs) { _, _ in rebuildIndex() }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name.NSSystemTimeZoneDidChange)) { _ in rebuildIndex() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in rebuildIndex() }
        .navigationTitle(periodTitle)
        .navigationSubtitle("")
        .toolbar {
            if workspace.section == .calendar {
                ToolbarItemGroup(placement: .navigation) {
                    Button { shift(-1) } label: { Label("Previous", systemImage: "chevron.left") }.help("Previous period (←)")
                    Button { shift(1) } label: { Label("Next", systemImage: "chevron.right") }.help("Next period (→)")
                    // Always enabled (mac-r2 CAL-3): on today it flashes today's header instead of doing nothing.
                    Button("Today") { goToToday() }.help("Jump to today (⌘T)").keyboardShortcut("t", modifiers: .command).accessibilityIdentifier("calendarToday")
                }
                // The period switcher is a native segmented control in the toolbar, the one neutral control.
                if !textSize.isAccessibilitySize {
                    ToolbarItem(placement: .principal) {
                        // Segments when they fit; a "Week ▾" pull-down in a narrow window instead of a "»" overflow (mac-r2 CAL-5).
                        // Day · Week · Month · Year. 3 and 5 Days live in the View menu; while one is showing, Week stays lit.
                        let picker = Picker("Calendar view", selection: Binding(get: { Self.switcherMode(for: workspace.calendarMode) }, set: { workspace.calendarMode = $0 })) {
                            ForEach(CalendarMode.switcherModes) { Text($0.title).tag($0) }
                        }.labelsHidden().fixedSize().accessibilityIdentifier("calendarModePicker")
                        if windowWidth > 0 && windowWidth < Self.segmentedSwitcherMinimumWindowWidth { picker.pickerStyle(.menu) }
                        else { picker.pickerStyle(.segmented) }
                    }
                }
                if #available(macOS 26.0, *) {
                    ToolbarItem(placement: .primaryAction) {
                        NewTaskToolbarButton(compact: windowWidth > 0 && windowWidth < NewTaskToolbarButton.roundWidth, help: "Add a task on the selected day (⌘N)") { quickAddVisible = true }
                    }.sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .primaryAction) {
                        NewTaskToolbarButton(compact: windowWidth > 0 && windowWidth < NewTaskToolbarButton.roundWidth, help: "Add a task on the selected day (⌘N)") { quickAddVisible = true }
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    // The calendar keeps a pane: the selected day's panel. A task opens in its popover (double-click, Return).
                    Button { workspace.calendarDayPanel.toggle() } label: { Label(workspace.calendarDayPanel ? "Hide Day Panel" : "Show Day Panel", systemImage: "sidebar.trailing") }
                        .help(workspace.calendarDayPanel ? "Hide the day panel (⌥⌘I)" : "Show the day panel (⌥⌘I)").accessibilityIdentifier("toggleDayPanel")
                }
            }
        }

        .focusable()
        .focusEffectDisabled()
        .focused($calendarFocused)
        .onAppear {
            page = page(containing: selected, mode: mode)
            // Move focus into the destination, just like task lists do. Leaving
            // it in the sidebar keeps Calendar's active accent selection lit.
            calendarFocused = true
        }
        .task(id: page) {
            // Recreating a month grid removes its old focused cell. Keep arrow
            // navigation in the calendar until the new date receives focus.
            if (mode == .month && gridNavigationActive) || (mode == .year && yearNavigationActive) { refocusCalendar() }
        }
        .onChange(of: workspace.calendarDay) { _, _ in proposal.discard(); page = page(containing: selected, mode: mode) }
        .onChange(of: workspace.scheduleMyDayPending, initial: true) { _, pending in
            guard pending else { return }
            workspace.scheduleMyDayPending = false; proposal.startRequest += 1
        }
        .onDeleteCommand(perform: proposing ? { proposal.removeSelected() } : nil)
        .onChange(of: proposal.focusTick) { _, _ in calendarFocused = true }  // arrows and Delete go to the selected ghost
        #if DEBUG
        .task {
            // `--schedule-fixture` opens the proposal once the fixture tasks are in the store.
            guard ScheduleFixture.opensProposal else { return }
            try? await Task.sleep(for: .milliseconds(700)); proposal.startRequest += 1
            try? await Task.sleep(for: .milliseconds(500))
            if ScheduleFixture.overlap, let id = proposal.selected, let day = proposal.plan?.context.day, let at = calendar.date(bySettingHour: 10, minute: 10, second: 0, of: day) { proposal.move(id, to: at) }
            if ScheduleFixture.lifted { proposal.dragging = proposal.selected }
            await CalendarLinkFixture.drive(store: store, workspace: workspace, proposal: proposal)
        }
        #endif
        .onChange(of: workspace.calendarMode) { _, _ in
            proposal.discard()
            gridNavigationActive = false
            yearNavigationActive = false
            focusedGridDay = nil
            withAnimation(layout) { page = page(containing: selected, mode: mode) }
            refocusCalendar()
        }
        .quickAddPresentation(isPresented: $quickAddVisible) {
            TaskCapturePanel(text: Binding(get: { quickAdd }, set: { quickAdd = $0 }), declined: $declinedGroups, choices: $referenceChoices, prompt: "What needs to get done?", context: workspace.quickEntryContext(project: workspace.captureTask(date: selected).string("project_id")), task: workspace.captureTask(date: selected), submit: {
                if let id = workspace.add(quickAdd, date: selected, declined: declinedGroups, referenceChoices: referenceChoices, manual: workspace.quickAddManual) {
                    quickAdd = ""; workspace.quickAddManual = [:]; declinedGroups = []; referenceChoices = [:]
                    if !NSEvent.modifierFlags.contains(.command) { quickAddVisible = false; workspace.selection = [id] }
                }
            }, onClose: { quickAddVisible = false })
        }
        .onChange(of: workspace.quickAddFocusRequest, initial: true) { _, _ in
            if workspace.section == .calendar, workspace.consumeQuickAddRequest(destination: "calendar") { quickAddVisible = true }
        }
        .onChange(of: quickAddVisible) { _, shown in if !shown { refocusCalendar() } }  // the overlay, unlike the sheet before it, does not hand focus back
        .onDisappear { quickAddVisible = false }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .return, .escape, .delete, .deleteForward], phases: .down) { press in
            guard !quickAddVisible, press.modifiers.intersection([.command, .option, .control, .shift]).isEmpty else { return .ignored }
            // A proposal owns the arrows (15 minutes) and Delete (take the block out); Return and Escape are Apply and Discard in its strip.
            if proposing {
                switch press.key {
                case .upArrow: proposal.nudge(-15); return .handled
                case .downArrow: proposal.nudge(15); return .handled
                case .delete, .deleteForward: proposal.removeSelected(); return .handled
                case .leftArrow, .rightArrow: return .handled
                default: return .ignored
                }
            }
            // The native grid can retain focus at its collection rather than a cell.
            if mode == .month && gridNavigationActive { return monthGridKey(press, day: selected) }
            if mode == .month && press.key == .downArrow {
                gridNavigationActive = true
                focusedGridDay = Dates.day(selected)
                return .handled
            }
            if mode == .year && yearNavigationActive { return yearGridKey(press) }
            if mode == .year && press.key == .downArrow {
                yearNavigationActive = true
                return .handled
            }
            if press.key == .leftArrow { shift(-1); return .handled }
            if press.key == .rightArrow { shift(1); return .handled }
            return .ignored
        }
        .onChange(of: page) { _, new in
            let start = start(of: new, mode: mode)
            switch mode {
            case .year:
                if !calendar.isDate(selected, equalTo: start, toGranularity: .year) { workspace.calendarDay = calendar.isDate(start, equalTo: today, toGranularity: .year) ? today : start }
            case .month:
                if !calendar.isDate(selected, equalTo: start, toGranularity: .month) { workspace.calendarDay = calendar.isDate(start, equalTo: today, toGranularity: .month) ? today : start }
            default:
                let end = calendar.date(byAdding: .day, value: mode.days ?? 7, to: start)!
                if selected < start || selected >= end { workspace.calendarDay = (today >= start && today < end) ? today : start }
            }
        }
    }

    private var hourlyPlanner: some View {
        HourlyPlannerView(day: selected, work: store.productiveReading, open: { workspace.open($0.id) }, complete: { task in
            if LegacySubtaskReference.path(task.id) == nil { workspace.run("Complete Task") { store.toggle(task) } }
            else { _ = workspace.runSelection([task], name: "Complete Task") { _ in .completion(!task.completed, Date()) } }
        }, save: { task, fields in
            if LegacySubtaskReference.path(task.id) != nil { return workspace.runSelection([task], name: "Schedule Task") { _ in .patch(fields) } }
            var saved = false
            workspace.run("Schedule Task") { saved = store.commit([Mutation(table: "tasks", recordID: task.id, method: "PATCH", fields: fields, baseline: Dictionary(uniqueKeysWithValues: fields.keys.map { ($0, task[$0]) }))]) }
            return saved
        }, undo: { request in
            guard store.canApplyHistory(request), let manager = workspace.undoManager, manager.canUndo else { return false }
            manager.undo()
            return store.redoStack.last?.id == request.entry
        }, fitDay: { fit, tasks in
            var saved = false
            workspace.run("Fit My Day") { saved = store.applyDayFit(fit, tasks: tasks) }
            return saved
        }, proposal: proposal, scheduleDay: { plan in
            // Start times through the normal Store path as one undo group: ⌘Z reverts every block, and the one-way Calendar writer
            // (when "Time blocks in Calendar" is on) follows the tasks.
            var saved = false
            workspace.run("Schedule My Day") { saved = store.applyDayFit(plan.fit, tasks: store.tasks) }
            return saved
        }, addEstimates: {
            workspace.planningStart = .estimate; workspace.planning = .day
        })
    }

    /// The period title is the toolbar title; the header holds only the centred mode switcher.
    private var header: some View {
        HStack {
            Spacer(minLength: 0)
            if textSize.isAccessibilitySize { modeMenu }
            else {
                ViewThatFits(in: .horizontal) {
                    SlidingTabs(options: CalendarMode.allCases, selection: mode, title: { $0.title }) { workspace.calendarMode = $0 }
                        .fixedSize().accessibilityLabel("Calendar view")
                    modeMenu
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }
    private var modeMenu: some View {
        Menu {
            ForEach(CalendarMode.allCases) { option in
                Button(option.title) { workspace.calendarMode = option }
            }
        } label: { Label(mode.title, systemImage: "calendar").frame(minHeight: 44) }
        .accessibilityLabel("Calendar view, " + mode.title)
        .accessibilityIdentifier("calendarModeMenu")
    }
    /// The segment that stands for a mode: 3 and 5 Days belong to Week.
    static func switcherMode(for mode: CalendarMode) -> CalendarMode { mode == .threeDay || mode == .fiveDay ? .week : mode }
    private func shift(_ delta: Int) { withAnimation(layout) { page += delta } }
    /// Below this window width the segmented switcher overflows the toolbar into "»" (seen at 900 pt; fits at 1040 pt).
    static let segmentedSwitcherMinimumWindowWidth: CGFloat = 980
    /// Columns share the width equally down to this; Week always shows seven days (design review rank 4). Only a
    /// window too narrow even for this scrolls the period sideways, with a visible edge fade and a "›" hint.
    static let minimumDayColumnWidth: CGFloat = 96
    /// Cards in columns narrower than this drop to the compact form: bar, checkbox, a two-line title, time on its own line.
    static let compactCardWidth: CGFloat = 140
    private func goToToday() {
        let showing = calendar.isDate(selected, inSameDayAs: today) && page == page(containing: today, mode: mode)
        jump(to: today)
        guard showing else { return }
        withAnimation(Motion.respecting(reduceMotion, Motion.quick)) { todayFlash = true }
        Task { try? await Task.sleep(for: .milliseconds(650)); withAnimation(Motion.respecting(reduceMotion, Motion.quick)) { todayFlash = false } }
    }
    private func jump(to day: Date) { withAnimation(layout) { workspace.calendarDay = day; page = page(containing: day, mode: mode) } }
    private func select(_ day: Date) { withAnimation(Motion.respecting(reduceMotion, Motion.quick)) { workspace.calendarDay = calendar.startOfDay(for: day) } }

    // MARK: Day columns (3 / 5 / week)

    /// Columns take an equal share of the available width, so the pane never forces the window wider. Below
    /// `minimumDayColumnWidth` a column would break words mid-word, so the period scrolls sideways instead.
    private func dayColumns(_ days: [Date]) -> some View {
        GeometryReader { proxy in
            let share = max(0, (proxy.size.width - CGFloat(days.count - 1)) / CGFloat(days.count))
            let width = max(share, Self.minimumDayColumnWidth)
            let compact = width < Self.compactCardWidth
            let columns = HStack(alignment: .top, spacing: 0) {
                ForEach(days, id: \.self) { day in
                    dayColumn(day, compact: compact).frame(width: width)
                    if day != days.last { Divider() }
                }
            }
            if share < Self.minimumDayColumnWidth {
                ScrollView(.horizontal) { columns.frame(height: proxy.size.height) }
                    .scrollIndicators(.visible)
                    .overlay(alignment: .trailing) {
                        LinearGradient(colors: [Color(nsColor: .windowBackgroundColor).opacity(0), Color(nsColor: .windowBackgroundColor)], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 36).overlay(alignment: .trailing) { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.trailing, 6) }
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    .accessibilityIdentifier("calendarDayColumnsScroll")
            } else { columns }
        }
    }
    private func dayColumn(_ day: Date, compact: Bool) -> some View {
        let isSelected = calendar.isDate(day, inSameDayAs: selected)
        let isToday = calendar.isDate(day, inSameDayAs: today)
        let items = tasks(on: day)
        return VStack(alignment: .leading, spacing: 8) {
            Button { select(day) } label: {
                HStack(alignment: .firstTextBaseline, spacing: compact ? 4 : 6) {
                    Text(day.formatted(.dateTime.weekday(.abbreviated)).uppercased()).font(.caption.weight(.semibold)).tracking(compact ? 0.3 : 0.6).lineLimit(1).fixedSize().foregroundStyle(isToday ? Color.taskfold : .secondary)
                    Text(day.formatted(.dateTime.day())).font(.system(.title2, design: .rounded).weight(.semibold)).monospacedDigit()
                        .foregroundStyle(isSelected ? (isToday ? Color.onAccent : DS.Palette.surface) : isToday ? Color.brandCrimson : .primary)
                        .frame(width: 30, height: 30)
                        .background { if isSelected { Circle().fill(isToday ? Color.brandCrimson : DS.Palette.textPrimary).matchedGeometryEffect(id: "selectedDay", in: dayNamespace) } }
                    Spacer(minLength: 0)
                    let count = open(on: day)
                    if count > 0 && !compact { Text("\(count)").font(.caption).monospacedDigit().foregroundStyle(.tertiary) }
                }
                .padding(.horizontal, compact ? 6 : 10).padding(.top, 10).padding(.bottom, 2)
                .background(alignment: .bottom) { if isToday && todayFlash { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.taskfold.opacity(0.14)).padding(.horizontal, 4) } }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
            .accessibilityValue(open(on: day) == 0 ? "No tasks" : "\(open(on: day)) tasks")
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(items) { task in calendarCard(task, day: day, compact: compact) }
                    if items.isEmpty {
                        Text("Nothing planned").font(.caption).foregroundStyle(.tertiary).frame(maxWidth: .infinity).padding(.top, 20)
                    }
                }
                .padding(.horizontal, compact ? 4 : 8).padding(.bottom, 12)
                .animation(layout, value: items.map(\.id))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(isSelected ? DS.Palette.selectionFill.opacity(0.5) : Color.clear)
        .modifier(CalendarDayDrop(day: day))
        .accessibilityIdentifier("calendar-day-\(Dates.day(day))")
    }
    private func calendarCard(_ task: Record, day: Date, compact: Bool) -> some View {
        let selectedTask = workspace.selection.contains(task.id)
        let projectName = store.record("projects", id: task.string("project_id"))?.name ?? ""
        let plannedTime = task.string("due_time").isEmpty ? "" : TaskRowView.timeText(TaskPlanner.clockValue(task))
        let accessibilityValue = [task.completed ? "Completed" : "Open", store.productiveReading.parents[task.id] ?? "", plannedTime, projectName]
            .filter { !$0.isEmpty }.joined(separator: ", ")
        // No border: a 3 pt bar in the project's colour leads the card.
        return styledCard(task, selected: selectedTask, compact: compact)
        .contentShape(.rect)
        .focusable()
        .focusEffectDisabled()
        .focused($focusedCard, equals: task.id)
        .onChange(of: focusedCard) { _, id in
            if id == task.id { select(day); workspace.selection = [task.id] }
        }
        .onTapGesture { focusCard(task, day: day) }
        .onTapGesture(count: 2) { focusCard(task, day: day); workspace.open(task.id) }
        .onKeyPress(keys: [.space, .return, .escape, .upArrow, .downArrow], phases: .down) { press in
            calendarCardKey(press, task: task, day: day)
        }
        .onDrag {
            workspace.drag.begin([task.id], order: [], priorities: [task.id: task.priority])
            return taskItemProvider(for: [task])
        } preview: { DragPreview(tasks: [task]) }
        .contextMenu {
            Button("Open in Inspector") { workspace.open(task.id) }
            Button(task.completed ? "Reopen" : "Complete") { workspace.complete(task) }
            Divider()
            Button("Delete", role: .destructive) { workspace.delete([task.id]) }
        }
        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
        // Combining the check button made its completion action the card's default action.
        // Keep selection as the primary action and expose the two task actions explicitly.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(task.title)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("Press Return to open details, or Space to complete or reopen.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAddTraits(selectedTask ? .isSelected : [])
        .accessibilityIdentifier("calendar-card-" + task.id)
        .accessibilityAction { focusCard(task, day: day) }
        .accessibilityAction(named: Text("Open in Inspector")) { workspace.open(task.id) }
        .accessibilityAction(named: Text(task.completed ? "Reopen" : "Complete")) { workspace.complete(task) }
    }
    private func styledCard(_ task: Record, selected: Bool, compact: Bool) -> some View {
        let hue: ProjectHue = DS.Palette.project(store.record("projects", id: task.string("project_id")))
        let vertical: CGFloat = density == "compact" ? 5 : 8
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return calendarCardContent(task, compact: compact)
            .padding(.leading, compact ? 9 : 11).padding(.trailing, compact ? 5 : 8).padding(.vertical, compact ? min(vertical, 6) : vertical)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.7), in: shape)
            .overlay(alignment: .leading) { Capsule().fill(hue.color).frame(width: 3).padding(.vertical, 4).padding(.leading, 3) }
            .overlay(shape.strokeBorder(DS.Palette.textSecondary, lineWidth: selected ? 1.5 : 0))
    }
    private func calendarCardContent(_ task: Record, compact: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: compact ? 5 : 8) {
            Button { workspace.complete(task) } label: { CheckMark(checked: task.completed || workspace.completing.contains(task.id), color: Color.priority(task.priority), emphasized: task.priority < 4, size: compact ? 14 : 16, priority: task.priority) }
                .buttonStyle(GlyphStyle()).pointerStyle(.link)
                .accessibilityLabel(task.completed ? "Reopen \(task.title)" : "Complete \(task.title)")
            VStack(alignment: .leading, spacing: 2) {
                if !compact, let parent = store.productiveReading.parents[task.id] {
                    Text(parent).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(task.title).font(compact ? .footnote : .callout).lineLimit(compact ? 2 : 3).truncationMode(.tail).foregroundStyle(task.completed ? .secondary : .primary).strikethrough(task.completed)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !task.string("due_time").isEmpty {
                    Text(TaskRowView.timeText(TaskPlanner.clockValue(task))).font(compact ? .caption2.monospacedDigit() : .caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                }
            }
            Spacer(minLength: 0)
        }
    }
    private func calendarCardKey(_ press: KeyPress, task: Record, day: Date) -> KeyPress.Result {
        guard !quickAddVisible, press.modifiers.intersection([.command, .option, .control]).isEmpty else { return .ignored }
        switch press.key {
        case .space: workspace.complete(task)
        case .return: workspace.open(task.id)
        case .escape:
            focusedCard = nil; workspace.finderTaskID = nil; workspace.selection = []; calendarFocused = true
        case .upArrow, .downArrow:
            let items = tasks(on: day)
            if let index = items.firstIndex(where: { $0.id == task.id }) {
                let next = index + (press.key == .upArrow ? -1 : 1)
                if items.indices.contains(next) { focusCard(items[next], day: day) }
            }
        default: return .ignored
        }
        return .handled
    }
    private func focusCard(_ task: Record, day: Date) {
        select(day); workspace.selection = [task.id]; focusedCard = task.id
    }

    // MARK: Month

    private func monthGrid(_ month: Date) -> some View {
        let first = startOfWeek(month)
        let cells = days(from: first, count: 42)
        let symbols = calendar.shortStandaloneWeekdaySymbols
        let firstWeekday = calendar.firstWeekday - 1
        return GeometryReader { proxy in
            let rowHeight = max(76, floor((proxy.size.height - 28) / 6))
            let visible = max(1, Int((rowHeight - 36) / 18))
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { i in Text(symbols[(firstWeekday + i) % 7].uppercased()).font(.caption.weight(.semibold)).tracking(0.5).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 6) }
                }
                Divider()
                monthWeeks(cells, month: month, rowHeight: rowHeight, visible: visible)
            }
        }
    }
    private func monthWeeks(_ cells: [Date], month: Date, rowHeight: CGFloat, visible: Int) -> some View {
        // Plain rows of seven equal cells, not a LazyVGrid. A lazy grid realises rows after the first layout pass, and
        // during the page transition (.id + .panelReveal under a GeometryReader) the late rows were proposed almost no
        // width, which collapsed rows 2 to 6 into a strip with overlapping numbers (seen in dark; timing-dependent).
        VStack(spacing: 0) {
            ForEach(0..<6, id: \.self) { week in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { column in
                        let day = cells[week * 7 + column]
                        monthCell(day, inMonth: calendar.isDate(day, equalTo: month, toGranularity: .month), visible: visible)
                            .frame(maxWidth: .infinity)
                            .frame(height: rowHeight, alignment: .top)
                            .clipped()
                            .overlay(alignment: .trailing) { Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 0.5) }
                            .overlay(alignment: .bottom) { Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 0.5) }
                    }
                }
            }
        }
    }
    private func monthCell(_ day: Date, inMonth: Bool, visible: Int) -> some View {
        let isSelected = calendar.isDate(day, inSameDayAs: selected)
        let isToday = calendar.isDate(day, inSameDayAs: today)
        let items = tasks(on: day).filter { !$0.completed }
        return VStack(alignment: .leading, spacing: 3) {
                Text(day.formatted(.dateTime.day())).font(.callout.weight(isSelected || isToday ? .semibold : .regular)).monospacedDigit()
                    .foregroundStyle(dayNumberColor(selected: isSelected, today: isToday, inMonth: inMonth))
                    .frame(width: 24, height: 24)
                    .background { if isSelected { Circle().fill(Color.taskfold) } }
                ForEach(items.prefix(items.count > visible ? max(1, visible - 1) : visible)) { task in
                    HStack(spacing: 4) {
                        Circle().fill(projectColor(task)).frame(width: 5, height: 5)
                        Text(task.title).font(.caption).lineLimit(1).foregroundStyle(inMonth ? .primary : .tertiary)
                    }
                }
                if items.count > visible { Text("+\(items.count - max(1, visible - 1)) more").font(.caption2.weight(.medium)).foregroundStyle(.secondary).contentTransition(.numericText()) }
            }
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(isSelected ? Color.taskfold.opacity(0.06) : Color.clear)
            .contentShape(.rect)
        .onTapGesture { activateMonthDay(day) }
        .modifier(CalendarDayDrop(day: day))
        .focusable()
        .focused($focusedGridDay, equals: Dates.day(day))
        .onChange(of: focusedGridDay) { _, value in
            if value == Dates.day(day) { select(day) }
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .space, .return, .escape], phases: .down) { press in
            monthGridKey(press, day: day)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
        .accessibilityValue(items.isEmpty ? "No tasks" : "\(items.count) tasks")
        .accessibilityIdentifier("calendar-day-\(Dates.day(day))")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction { activateMonthDay(day) }
        .accessibilityHint("Use arrow keys to move by day or week. Press Return to open this day's planner.")
        .accessibilityAction(named: Text("Open day")) { openDay(day) }
    }

    private func refocusCalendar() {
        // A collection may have removed the focused child while the parent's
        // focus binding still reads true. Make this a new focus request.
        calendarFocused = false
        Task { @MainActor in
            await Task.yield()
            if workspace.section == .calendar { calendarFocused = true }
        }
    }

    private func activateMonthDay(_ day: Date) {
        if showsDayPanel {
            gridNavigationActive = true
            select(day)
            focusedGridDay = Dates.day(day)
        } else { openDay(day) }
    }

    private func monthGridKey(_ press: KeyPress, day: Date) -> KeyPress.Result {
        guard press.modifiers.intersection([.command, .option, .control, .shift]).isEmpty else { return .ignored }
        if press.key == .return { openDay(day); return .handled }
        if press.key == .space { activateMonthDay(day); return .handled }
        if press.key == .escape {
            gridNavigationActive = false
            focusedGridDay = nil
            refocusCalendar()
            return .handled
        }
        let delta: Int
        switch press.key {
        case .leftArrow: delta = -1
        case .rightArrow: delta = 1
        case .upArrow: delta = -7
        case .downArrow: delta = 7
        default: return .ignored
        }
        guard let next = calendar.date(byAdding: .day, value: delta, to: day) else { return .ignored }
        gridNavigationActive = true
        select(next)
        focusedGridDay = Dates.day(next)
        return .handled
    }

    private func openDay(_ day: Date) {
        gridNavigationActive = false
        focusedGridDay = nil
        select(day)
        workspace.calendarMode = .day
        calendarFocused = true
    }

    private func dayNumberColor(selected: Bool, today: Bool, inMonth: Bool) -> AnyShapeStyle {
        if selected { return AnyShapeStyle(Color.onAccent) }
        if today { return AnyShapeStyle(Color.taskfold) }
        return inMonth ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary)
    }
    private func projectColor(_ task: Record) -> Color {
        // The project palette, like Week and every list: Inbox tasks (no project) read in ink, not the accent.
        DS.Palette.project(store.record("projects", id: task.string("project_id"))).color
    }

    // MARK: Year

    private func yearGrid(_ year: Date) -> some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 4), spacing: 14) {
                ForEach(0..<12, id: \.self) { offset in miniMonth(calendar.date(byAdding: .month, value: offset, to: year)!) }
            }.padding(16).frame(maxWidth: 1080).frame(maxWidth: .infinity)
        }
    }
    private func miniMonth(_ month: Date) -> some View {
        let first = startOfWeek(month)
        let cells = days(from: first, count: 42)
        let isCurrent = calendar.isDate(month, equalTo: today, toGranularity: .month)
        let total = cells.filter { calendar.isDate($0, equalTo: month, toGranularity: .month) }.reduce(0) { $0 + open(on: $1) }
        let isSelected = calendar.isDate(month, equalTo: selected, toGranularity: .month)
        return Button { openMonth(month) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(month.formatted(.dateTime.month(.wide))).font(.system(size: 13, weight: .semibold)).foregroundStyle(isCurrent ? Color.taskfold : .primary)
                    Spacer()
                    if total > 0 { Text("\(total)").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary) }
                }
                // Weekday initials, day numbers, a workload dot and a today circle (mac-r2 CAL-4).
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 2) {
                    ForEach(Array(weekdayInitials.enumerated()), id: \.offset) { _, initial in
                        Text(initial).font(.system(size: 9, weight: .medium)).foregroundStyle(.tertiary).frame(maxWidth: .infinity)
                    }
                    ForEach(cells, id: \.self) { day in
                        miniMonthCell(day, month: month)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .modifier(CardSurface(radius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.taskfold, lineWidth: isSelected ? 2 : 0))
            .contentShape(.rect)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(month.formatted(.dateTime.month(.wide).year()))
        .accessibilityValue(total == 0 ? "No tasks" : "\(total) tasks")
        .accessibilityIdentifier("calendar-month-" + Dates.day(month))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint("Open this month's calendar. Press Down Arrow in Year view to navigate months with the arrow keys.")
        .accessibilityAction(named: Text("Open month")) { openMonth(month) }
    }

    /// Very short weekday symbols, starting on the calendar's first weekday.
    private var weekdayInitials: [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let first = calendar.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }
    private func miniMonthCell(_ day: Date, month: Date) -> some View {
        let inMonth = calendar.isDate(day, equalTo: month, toGranularity: .month)
        let count = inMonth ? open(on: day) : 0
        let isToday = inMonth && calendar.isDate(day, inSameDayAs: today)
        return VStack(spacing: 1) {
            Text(day.formatted(.dateTime.day())).font(.system(size: 10, weight: isToday ? .semibold : .regular)).monospacedDigit()
                .foregroundStyle(isToday ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
                .frame(width: 16, height: 16)
                .background { if isToday { Circle().fill(Color.brandCrimson) } }
            Circle().fill(count == 0 ? Color.clear : Color.taskfold.opacity(min(1, 0.45 + Double(count) * 0.18))).frame(width: 4, height: 4)
        }
        .frame(maxWidth: .infinity)
        .opacity(inMonth ? 1 : 0)
        .accessibilityHidden(true)
    }

    private func openMonth(_ month: Date) {
        yearNavigationActive = false
        withAnimation(layout) {
            workspace.calendarDay = calendar.isDate(month, equalTo: today, toGranularity: .month) ? today : month
            workspace.calendarMode = .month
        }
    }

    private func yearGridKey(_ press: KeyPress) -> KeyPress.Result {
        if press.key == .return { openMonth(startOfMonth(selected)); return .handled }
        if press.key == .escape {
            yearNavigationActive = false
            refocusCalendar()
            return .handled
        }
        let delta: Int
        switch press.key {
        case .leftArrow: delta = -1
        case .rightArrow: delta = 1
        case .upArrow: delta = -4
        case .downArrow: delta = 4
        default: return .ignored
        }
        guard let next = calendar.date(byAdding: .month, value: delta, to: startOfMonth(selected)) else { return .ignored }
        select(next)
        return .handled
    }

    // MARK: Selected day panel

    private var dayPanel: some View {
        @Bindable var workspace = workspace
        let items = tasks(on: selected)
        let count = open(on: selected)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(calendar.isDate(selected, inSameDayAs: today) ? "Today" : selected.formatted(.dateTime.weekday(.wide)))
                    .font(.headline).id(Dates.day(selected)).transition(.textSwap)
                HStack(spacing: 4) {
                    Text(selected.formatted(.dateTime.day().month(.wide).year()))
                    Text("·")
                    Text(count == 0 ? "Nothing planned" : count == 1 ? "1 task" : "\(count) tasks").id(count).transition(.textSwap)
                }.font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8)
            .animation(Transitions.Ease.smoothOut, value: count)
            .animation(Transitions.Ease.smoothOut, value: selected)
            List(selection: $workspace.selection) {
                ForEach(workspace.visibleTasks(items)) { task in
                    TaskRowView(task: task, compactDate: true).environment(\.narrowTaskRow, true).listRowSeparator(.hidden)
                        .modifier(DayDragRow(task: task, day: Dates.day(selected), orderProvider: { [(day: Dates.day(selected), ids: items.map(\.id))] }))
                        .tag(task.id)
                }

                DayEndRow(day: Dates.day(selected), isEmpty: items.isEmpty).selectionDisabled().listRowSeparator(.hidden)
            }
            .focused($taskListFocused)
            .environment(\.taskListFocused, taskListFocused)
            .accessibilityIdentifier("calendarTaskList")
            .listStyle(.inset)
            .background(QuietNativeSelection())
            .contextMenu(forSelectionType: String.self) { ids in
                if let id = ids.first, ids.count == 1 {
                    Button("Open in Inspector") { workspace.open(id) }
                    Button("Complete") { workspace.toggle(ids) }
                    Divider()
                    Button("Delete", role: .destructive) { workspace.delete(ids) }
                }
            } primaryAction: { ids in if let id = ids.first, ids.count == 1 { workspace.open(id) } }
            .onDeleteCommand { workspace.delete(workspace.selection) }
            .animation(layout, value: items.map(\.id))
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .safeAreaInset(edge: .bottom) { if let confirmation = workspace.confirmation { ConfirmationBar(confirmation: confirmation) } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendarDayPanel")
    }
}

/// Dropping tasks on a calendar day reschedules them to that day (end of the day's order).
struct CalendarDayDrop: ViewModifier {
    @Environment(Workspace.self) private var workspace
    let day: Date
    @State private var targeted = false
    func body(content: Content) -> some View {
        content
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.taskfold.opacity(targeted ? 0.9 : 0), lineWidth: 2).padding(2))
            .background(Color.taskfold.opacity(targeted ? 0.08 : 0))
            .animation(Motion.quick, value: targeted)
            .onDrop(of: [.taskfoldTask], isTargeted: $targeted) { _ in
                let ids = workspace.drag.ids
                defer { workspace.drag.end() }
                guard !ids.isEmpty else { return false }
                return workspace.move(ids, to: DragSlot(day: Dates.day(day), before: nil))
            }
    }
}

extension CalendarMode {
    /// The toolbar's segments. 3 and 5 Days are in the View menu.
    static let switcherModes: [CalendarMode] = [.day, .week, .month, .year]
}
