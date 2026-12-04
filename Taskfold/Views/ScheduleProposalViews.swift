import SwiftUI

// "Schedule my day" on the Calendar Day view (Phase 11, step 11.2). The proposal itself is `SchedulePlan` (Core); this
// file holds the state around it and the Mac views: the 52 pt header strip, hatched ghost blocks, the 280 pt day panel.
// Nothing here writes to the store. Apply is the planner's `scheduleDay` closure, one undo group through the Workspace.

/// The open proposal for the day being viewed. Owned by `CalendarView`, read by the planner (strip and ghosts) and by the panel.
@MainActor @Observable final class ScheduleProposal {
    var plan: SchedulePlan?
    /// The ghost the arrow keys and ⌫ act on.
    var selected: String?
    /// The ghost being dragged, and where it started, so every drag update is computed from the same origin.
    var dragging: String?
    var dragOrigin: Date?
    /// Tasks moved to Tomorrow or Someday from "Didn't fit"; they leave that list at once.
    var dismissed: Set<String> = []
    /// Raised by the button, the menu command and the fixture. The planner answers by building a proposal.
    var startRequest = 0
    var startHandled = 0
    /// "Also place This Evening tasks" (Plan your day's old step-3 option): off by default, and off again with every new proposal's
    /// session. When on, tasks held for This Evening are placed after working hours, never later than 22:00.
    var includeEvening: Bool = {
        #if DEBUG
        return ScheduleFixture.eveningOn   // `--schedule-evening-on` captures the option switched on
        #else
        return false
        #endif
    }()
    /// Bumped whenever a ghost is picked, so the calendar takes keyboard focus even when the selection did not change.
    var focusTick = 0
    var isActive: Bool { plan != nil }

    func begin(_ plan: SchedulePlan) {
        self.plan = plan
        selected = plan.blocks.first?.id
        dragging = nil; dragOrigin = nil; dismissed = []
        focusTick += 1
    }
    func select(_ id: String) { selected = id; focusTick += 1 }
    func discard() { plan = nil; selected = nil; dragging = nil; dragOrigin = nil; dismissed = [] }
    func move(_ id: String, to start: Date) { plan = plan?.moving(id, to: start) }
    /// Arrow keys: 15 minutes at a time.
    func nudge(_ minutes: Int) {
        guard let id = selected, let plan, plan.blocks.contains(where: { $0.id == id }) else { return }
        self.plan = plan.moving(id, byMinutes: minutes)
    }
    /// ⌫ takes the ghost out of the proposal; the task is untouched. The next ghost becomes the selection.
    func remove(_ id: String) {
        guard let plan, let index = plan.blocks.firstIndex(where: { $0.id == id }) else { return }
        let rest = plan.removing(id)
        self.plan = rest
        selected = rest.blocks.isEmpty ? nil : rest.blocks[min(index, rest.blocks.count - 1)].id
    }
    func removeSelected() { if let selected { remove(selected) } }
    /// Tasks still listed under "Didn't fit".
    var unplaced: [DayPlanFit.Unplaced] { (plan?.didntFit ?? []).filter { !dismissed.contains($0.taskID) } }
}

extension Color {
    /// The overlap edge: amber, never blocking (design review, Schedule my day).
    static var scheduleAmber: Color { Color(brand: BrandPair(0xB25E00, 0xF2A33A)) }
}

// MARK: Overlap columns

/// One column layout for everything on the Day grid while a proposal is open: ghosts, applied blocks and meetings.
/// Overlapping items split the width into columns like Apple Calendar; an item that was already there keeps the lower
/// column, so a meeting stays put and a ghost moves beside it. Same rule as `PlannerTimelineItem.layout`.
enum ScheduleLaneLayout {
    struct Slot: Equatable { var lane: Int; var count: Int }
    struct Merged { var items: [PlannerTimelineItem]; var ghosts: [String: Slot]; var laneCount: Int }

    static func merge(_ existing: [PlannerTimelineItem], ghosts: [SchedulePlan.Block], bounds: DateInterval) -> Merged {
        // (key, start minute, drawn end minute, existing first)
        var rows: [(key: String, start: Double, end: Double, rank: Int)] = existing.map { ("e:" + $0.id, $0.minute, $0.renderEnd, 0) }
        rows += ghosts.map { block in
            let start = block.start.timeIntervalSince(bounds.start) / 60
            return ("g:" + block.id, start, start + Double(max(1, block.minutes)), 1)
        }
        rows.sort { a, b in
            if a.start != b.start { return a.start < b.start }
            if a.rank != b.rank { return a.rank < b.rank }
            if a.end != b.end { return a.end > b.end }
            return a.key < b.key
        }
        var slots: [String: Slot] = [:]
        var cluster: [String] = [], laneEnds: [Double] = [], clusterEnd = -Double.infinity
        func finish() { for key in cluster { slots[key]?.count = laneEnds.count }; cluster = []; laneEnds = []; clusterEnd = -Double.infinity }
        for row in rows {
            if row.start >= clusterEnd { finish() }
            let lane = laneEnds.firstIndex { $0 <= row.start } ?? laneEnds.count
            if lane == laneEnds.count { laneEnds.append(row.end) } else { laneEnds[lane] = row.end }
            slots[row.key] = Slot(lane: lane, count: 1); cluster.append(row.key); clusterEnd = max(clusterEnd, row.end)
        }
        finish()
        var items = existing
        for index in items.indices { if let slot = slots["e:" + items[index].id] { items[index].lane = slot.lane; items[index].laneCount = slot.count } }
        var ghostSlots: [String: Slot] = [:]
        for block in ghosts { if let slot = slots["g:" + block.id] { ghostSlots[block.id] = slot } }
        return Merged(items: items, ghosts: ghostSlots, laneCount: slots.values.map(\.count).max() ?? 1)
    }
}

// MARK: Ghost block

/// A proposed block. A 45° hatch of 6 pt stripes (10% and 4% of the project colour), a 1 pt inner border and a 3 pt leading
/// bar at 55%. Never dashed: a dashed border already means "no estimate". Exactly start and duration tall.
struct ScheduleGhostBlock: View {
    var title: String
    var meta: String
    var hue: ProjectHue
    var height: CGFloat
    var flagged = false
    var selected = false
    var lifted = false
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    private var reduceMotion: Bool {
        #if DEBUG
        if ScheduleFixture.reduceMotion { return true }
        #endif
        return systemReduceMotion
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: TimeGrid.cornerRadius, style: .continuous)
        let colour = hue.color
        let compact = height < TimeGrid.compactHeight
        ZStack(alignment: .topLeading) {
            DS.Palette.surface
            ScheduleHatch(colour: colour)
            Group {
                if compact {
                    HStack(spacing: 6) {
                        Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).foregroundStyle(DS.Palette.textPrimary)
                        Text(meta).font(.system(size: 11)).monospacedDigit().lineLimit(1).foregroundStyle(DS.Palette.textSecondary)
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 11).padding(.trailing, 8)
                    .frame(maxHeight: .infinity)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(height > 60 ? 2 : 1).foregroundStyle(DS.Palette.textPrimary)
                        Text(meta).font(.system(size: 11)).monospacedDigit().lineLimit(1).foregroundStyle(DS.Palette.textSecondary)
                    }
                    .padding(.leading, 11).padding(.trailing, 8).padding(.vertical, 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            Rectangle().fill(colour.opacity(0.55)).frame(width: 3).frame(maxHeight: .infinity)
        }
        .clipShape(shape)
        .overlay { shape.strokeBorder(flagged ? Color.scheduleAmber : colour.opacity(selected || lifted ? 1 : 0.55), lineWidth: flagged || selected || lifted ? 1.5 : 1) }
        .shadow(color: .black.opacity(lifted ? 0.18 : 0), radius: lifted ? 12 : 0, y: lifted ? 6 : 0)
        .offset(x: lifted ? 6 : 0)
        .rotationEffect(.degrees(lifted && !reduceMotion ? -0.4 : 0))
        .frame(height: height)
        .contentShape(shape)
    }
}

/// 45° stripes, 6 pt wide with a 12 pt pitch, on a 4% wash.
private struct ScheduleHatch: View {
    var colour: Color
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(colour.opacity(0.04)))
            let pitch = 12 * 2.0.squareRoot(), width = 6 * 2.0.squareRoot()
            var x = -size.height
            while x < size.width {
                var stripe = Path()
                stripe.move(to: CGPoint(x: x, y: size.height)); stripe.addLine(to: CGPoint(x: x + width, y: size.height))
                stripe.addLine(to: CGPoint(x: x + width + size.height, y: 0)); stripe.addLine(to: CGPoint(x: x + size.height, y: 0))
                stripe.closeSubpath()
                context.fill(stripe, with: .color(colour.opacity(0.10)))
                x += pitch
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: Header strip

/// The 52 pt strip that replaces the planner's header while a proposal is open: the mini ring in proposal tints, the
/// summary, Discard (esc) and Apply (⏎). Crimson at 4% over the ground.
struct ScheduleProposalHeader: View {
    let plan: SchedulePlan
    /// The project colour of each block, for the ring.
    let hue: (String) -> ProjectHue
    var calendarDenied = false
    var apply: () -> Void
    var discard: () -> Void
    var refit: () -> Void
    var allowCalendar: () -> Void
    var addEstimates: (() -> Void)? = nil

    private var proposing: Bool { plan.state == .proposal }
    private var headline: (bold: String, rest: String) {
        let parts = plan.headline.components(separatedBy: " · ")
        guard proposing else { return (plan.headline, "") }
        let lead = parts.prefix(2).joined(separator: " · ")   // "Proposed: 5 blocks · 3h 45m"
        let rest = parts.dropFirst(2).joined(separator: " · ")
        return (lead, rest.isEmpty ? "" : " · " + rest)
    }

    var body: some View {
        HStack(spacing: DS.Space.m) {
            ring.frame(width: 28, height: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                (Text(headline.bold).fontWeight(.semibold).foregroundStyle(DS.Palette.textPrimary) + Text(headline.rest).foregroundStyle(DS.Palette.textSecondary))
                    .font(.system(size: 13)).lineLimit(1).truncationMode(.tail)
                    .accessibilityIdentifier("scheduleHeadline")
                if let notice = plan.overlapNotice, proposing {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(Color.scheduleAmber).accessibilityHidden(true)
                        Text(notice.replacingOccurrences(of: " · Re-fit", with: "")).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.scheduleAmber).lineLimit(1)
                        Button("Re-fit", action: refit).buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(DS.Palette.accent)
                            .accessibilityIdentifier("scheduleRefit")
                    }
                } else if calendarDenied {
                    HStack(spacing: 4) {
                        Text("Meetings aren't shown ·").font(.system(size: 11)).foregroundStyle(DS.Palette.textSecondary)
                        Button("Allow Calendar…", action: allowCalendar).buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(DS.Palette.accent)
                            .accessibilityIdentifier("scheduleAllowCalendar")
                    }
                }
            }
            Spacer(minLength: DS.Space.s)
            Button(action: discard) {
                HStack(spacing: 6) { Text(proposing ? "Discard" : "Close"); Text("esc").font(.system(size: 11, weight: .medium)).opacity(0.75) }
                    .font(.system(size: 13)).foregroundStyle(DS.Palette.textSecondary).padding(.horizontal, 12).frame(height: 28).contentShape(.capsule)
            }
            .buttonStyle(.plain).keyboardShortcut(.cancelAction).accessibilityIdentifier("scheduleDiscard")
            .accessibilityLabel(proposing ? "Discard proposal" : "Close")
            if proposing {
                Button(action: apply) {
                    HStack(spacing: 6) { Text("Apply").fontWeight(.semibold); Text("⏎").font(.system(size: 11, weight: .medium)).opacity(0.85) }
                        .font(.system(size: 13)).foregroundStyle(.white).padding(.horizontal, 14).frame(height: 28)
                        .background(DS.Palette.accentFill, in: .capsule).contentShape(.capsule)
                }
                .buttonStyle(.plain).keyboardShortcut(.defaultAction).accessibilityIdentifier("scheduleApply")
                .accessibilityLabel("Apply proposal").accessibilityHint("Gives each task its start time. You can undo it.")
            } else if let addEstimates {
                Button("Add estimates…", action: addEstimates).buttonStyle(.borderedProminent).tint(DS.Palette.accentFill).controlSize(.regular)
            }
        }
        .padding(.horizontal, DS.Space.l)
        .frame(height: 52)
        .background(DS.Palette.surface)
        .background(Color(brand: Brand.crimson, opacity: 0.04, darkOpacity: 0.04))
        .overlay(alignment: .bottom) { Rectangle().fill(DS.Palette.separator).frame(height: 0.5) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("scheduleProposalHeader")
    }

    /// The day ring in proposal tints: each block an arc of its project colour at 55%, over a sunken track.
    private var ring: some View {
        let free = plan.summary.freeMinutes
        let whole = Double(max(1, plan.summary.totalMinutes + free))
        var start = 0.0
        let arcs: [(Double, Double, Color)] = plan.blocks.map { block in
            let length = Double(block.minutes) / whole
            defer { start += length }
            return (start, start + length, hue(block.taskID).color)
        }
        return ZStack {
            Circle().stroke(DS.Palette.surfaceSunken, lineWidth: 4)
            ForEach(Array(arcs.enumerated()), id: \.offset) { _, arc in
                Circle().trim(from: arc.0, to: max(arc.0, arc.1 - 0.006)).stroke(arc.2.opacity(0.55), style: StrokeStyle(lineWidth: 4, lineCap: .butt)).rotationEffect(.degrees(-90))
            }
        }
        .padding(2)
    }
}

// MARK: Day panel

/// The 280 pt panel beside the grid while a proposal is open: the proposal in time order, "Didn't fit", and what Apply writes to.
struct ScheduleProposalPanel: View {
    @Environment(Store.self) private var store
    @Environment(Workspace.self) private var workspace
    let proposal: ScheduleProposal
    @State private var blocks = CalendarBlocksController.shared
    @State private var busy = CalendarBusyStore.shared
    @State private var showSettings = false
    @AppStorage("mac.scheduleCalendarOfferSeen") private var offerSeen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var plan: SchedulePlan? { proposal.plan }
    private func task(_ id: String) -> Record? { store.record("tasks", id: id) }
    private func hue(_ task: Record?) -> ProjectHue { DS.Palette.project(task.flatMap { store.record("projects", id: $0.string("project_id")) }) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let plan {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Proposal").font(.system(size: 13, weight: .semibold))
                    Text(subtitle(plan)).font(.system(size: 11)).foregroundStyle(DS.Palette.textSecondary).lineLimit(2)
                }
                .padding(.horizontal, DS.Space.l).padding(.top, DS.Space.l)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if plan.blocks.isEmpty {
                            Text(plan.state == .nothingFits ? "Nothing fits in the hours that are left." : "Nothing to schedule today. Give tasks today's date and an estimate, then try again.")
                                .font(.system(size: 12)).foregroundStyle(DS.Palette.textSecondary).fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
                        }
                        ForEach(plan.blocks) { block in row(block) }
                        unplaced(plan)
                    }
                    .padding(.horizontal, DS.Space.l).padding(.top, DS.Space.s).padding(.bottom, DS.Space.m)
                }
                .accessibilityIdentifier("scheduleProposalList")
                eveningOption
                footer
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(DS.Palette.surfaceRaised)
        .safeAreaInset(edge: .bottom, spacing: 0) { if let confirmation = workspace.confirmation { ConfirmationBar(confirmation: confirmation) } }
        .sheet(isPresented: $showSettings) { PlannerSettingsView(busy: busy) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("scheduleProposalPanel")
    }

    /// Today's tasks held for This Evening (open, planned for the day). The option appears only when there are some.
    private var eveningCount: Int {
        guard let plan else { return 0 }
        let held = Set(store.planningState.evening)
        let day = TaskPlanner.dayKey(plan.context.day, calendar: plan.context.calendar)
        return DayPlan.todayTasks(store.tasks, day: day, calendar: plan.context.calendar).filter { held.contains($0.id) }.count
    }
    /// "Also place This Evening tasks": off by default. Tasks you kept for the evening go after working hours, until 22:00.
    @ViewBuilder private var eveningOption: some View {
        let count = eveningCount
        if count > 0 || proposal.includeEvening {
            @Bindable var proposal = proposal
            Toggle(isOn: $proposal.includeEvening) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Also place This Evening tasks").font(.system(size: 12, weight: .medium)).foregroundStyle(DS.Palette.textPrimary)
                    Text(count == 1 ? "1 task · after working hours, until 22:00" : "\(count) tasks · after working hours, until 22:00")
                        .font(.system(size: 11)).foregroundStyle(DS.Palette.textSecondary)
                }
            }
            .toggleStyle(.checkbox)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DS.Space.l).padding(.vertical, DS.Space.s)
            .overlay(alignment: .top) { Rectangle().fill(DS.Palette.separator).frame(height: 0.5).padding(.horizontal, DS.Space.l) }
            .accessibilityIdentifier("scheduleIncludeEvening")
        }
    }

    private func subtitle(_ plan: SchedulePlan) -> String {
        let calendar = plan.context.calendar
        var parts = [plan.context.day.formatted(.dateTime.weekday(.wide))]
        let meetings = plan.context.events.filter { !$0.allDay && $0.end > $0.start }.count
        parts.append(meetings == 0 ? "no meetings" : meetings == 1 ? "around 1 meeting" : "around \(meetings) meetings")
        if let window = plan.context.hours?.interval(on: plan.context.day, calendar: calendar) {
            parts.append(ClockFormat.string(window.start) + "–" + ClockFormat.string(window.end))
        }
        return parts.joined(separator: " · ")
    }

    private func row(_ block: SchedulePlan.Block) -> some View {
        let record = task(block.taskID)
        let chosen = proposal.selected == block.id
        let flagged = plan?.isFlagged(block.id) == true
        var meta = DayPlan.duration(block.minutes)
        if let priority = record?.priority, priority < 4 { meta += " · P\(priority)" }
        if proposal.dragging == block.id { meta += " · moving" }
        return Button { proposal.select(block.id) } label: {
            HStack(alignment: .top, spacing: 10) {
                Text(ClockFormat.string(block.start)).font(.system(size: 13)).monospacedDigit().foregroundStyle(DS.Palette.textSecondary).frame(width: 52, alignment: .leading)
                Circle().fill(hue(record).color).frame(width: 8, height: 8).padding(.top, 4).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(record?.title ?? "Task").font(.system(size: 13)).foregroundStyle(DS.Palette.textPrimary).lineLimit(2).multilineTextAlignment(.leading)
                    HStack(spacing: 4) {
                        if flagged { Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9)).foregroundStyle(Color.scheduleAmber) }
                        Text(meta).font(.system(size: 11)).foregroundStyle(flagged ? Color.scheduleAmber : DS.Palette.textSecondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 7).padding(.horizontal, 6)
            .background(chosen ? DS.Palette.selectionFill : .clear, in: .rect(cornerRadius: DS.Radius.s, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -6)
        .overlay(alignment: .bottom) { Rectangle().fill(DS.Palette.separator).frame(height: 0.5).padding(.horizontal, 0) }
        .accessibilityLabel("\(record?.title ?? "Task"), \(ClockFormat.string(block.start)), \(meta)")
        .accessibilityIdentifier("scheduleRow-" + block.id)
    }

    @ViewBuilder private func unplaced(_ plan: SchedulePlan) -> some View {
        let items = proposal.unplaced
        if !items.isEmpty {
            Text("Didn't fit · \(items.count)").font(.system(size: 12, weight: .semibold)).foregroundStyle(DS.Palette.textSecondary)
                .padding(.top, DS.Space.l).padding(.bottom, 2).accessibilityIdentifier("scheduleDidntFit")
            ForEach(items) { item in
                let record = task(item.taskID)
                HStack(alignment: .top, spacing: 10) {
                    Circle().strokeBorder(DS.Palette.textTertiary, lineWidth: 1.3).frame(width: 16, height: 16).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(record?.title ?? "Task").font(.system(size: 13)).foregroundStyle(DS.Palette.textPrimary).lineLimit(2)
                        HStack(spacing: 6) {
                            Text(record?.durationMinutes.map { DayPlan.duration($0) } ?? "No estimate").font(.system(size: 11)).foregroundStyle(DS.Palette.textSecondary)
                            Text("·").font(.system(size: 11)).foregroundStyle(DS.Palette.textSecondary)
                            link("Tomorrow", id: "scheduleTomorrow-" + item.taskID) { moveToTomorrow([item.taskID]) }
                            Text("·").font(.system(size: 11)).foregroundStyle(DS.Palette.textSecondary)
                            link("Someday", id: "scheduleSomeday-" + item.taskID, enabled: store.canMoveToSomeday([item.taskID])) { moveToSomeday([item.taskID]) }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 7)
                .accessibilityElement(children: .contain)
                .help(item.reason.message)
            }
            if plan.blocks.isEmpty && items.count > 1 {
                Button("Move all to tomorrow") { moveToTomorrow(items.map(\.taskID)) }
                    .buttonStyle(.plain).font(.system(size: 12, weight: .semibold)).foregroundStyle(DS.Palette.accent).padding(.top, 4)
                    .accessibilityIdentifier("scheduleMoveAllTomorrow")
            }
        }
    }
    private func link(_ title: String, id: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.plain).font(.system(size: 11, weight: .semibold))
            .foregroundStyle(enabled ? DS.Palette.accent : DS.Palette.textTertiary).disabled(!enabled).accessibilityIdentifier(id)
    }
    private func moveToTomorrow(_ ids: [String]) {
        guard let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: proposal.plan?.context.day ?? Date())) else { return }
        workspace.reschedule(Set(ids), to: Dates.day(tomorrow), label: "tomorrow")
        proposal.dismissed.formUnion(ids)
    }
    private func moveToSomeday(_ ids: [String]) {
        workspace.moveToSomeday(Set(ids))
        proposal.dismissed.formUnion(ids)
    }

    /// "Writes to Taskfold · iCloud. Titles only; notes are never copied. Change…" when time blocks in Calendar are on;
    /// otherwise the one-time offer to switch them on.
    @ViewBuilder private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if blocks.active {
                let source = blocks.calendars.first { $0.title == blocks.calendarName }?.source
                HStack(spacing: 6) {
                    Image(systemName: "calendar").font(.system(size: 12)).accessibilityHidden(true)
                    (Text("Writes to ") + Text(blocks.calendarName).fontWeight(.semibold) + Text(source.map { " · " + $0 } ?? ""))
                        .font(.system(size: 12)).lineLimit(1)
                }.foregroundStyle(DS.Palette.textPrimary)
                HStack(spacing: 4) {
                    Text("Titles only; notes are never copied.").font(.system(size: 11)).foregroundStyle(DS.Palette.textSecondary)
                    Button("Change…") { showSettings = true }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(DS.Palette.accent).accessibilityIdentifier("scheduleChangeCalendar")
                }
            } else {
                Text("Apply schedules these inside Taskfold.").font(.system(size: 12)).foregroundStyle(DS.Palette.textPrimary)
                if !offerSeen {
                    Button("Also put these in Calendar…") { Task { await blocks.enable() }; offerSeen = true }
                        .buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(DS.Palette.accent).accessibilityIdentifier("scheduleAlsoCalendar")
                    Text("Titles only; notes are never copied.").font(.system(size: 11)).foregroundStyle(DS.Palette.textSecondary)
                } else {
                    Button("Calendar settings…") { showSettings = true }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(DS.Palette.accent)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, DS.Space.l).padding(.vertical, DS.Space.m)
        .overlay(alignment: .top) { Rectangle().fill(DS.Palette.separator).frame(height: 0.5).padding(.horizontal, DS.Space.l) }
        .accessibilityIdentifier("scheduleFooter")
    }
}

#if DEBUG
/// `--schedule-fixture` opens the Calendar Day view on today with three demo meetings, working hours of 9:00 to 17:30 and
/// estimated tasks, so the proposal can be captured and tested without EventKit. Add `--schedule-closed` to start without a
/// proposal, and `--schedule-state=nofit|empty|denied` for the empty, nothing-fits and access-denied states. Release builds ignore all of it.
enum ScheduleFixture {
    static var enabled: Bool { ProcessInfo.processInfo.arguments.contains("--schedule-fixture") }
    static var state: String { ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--schedule-state=") }.map { String($0.dropFirst("--schedule-state=".count)) } ?? "proposal" }
    /// Capture options: `--schedule-lifted` shows the selected ghost mid-drag, `--schedule-overlap` drags it onto a meeting, `--schedule-reduce-motion` drops the tilt.
    static var lifted: Bool { ProcessInfo.processInfo.arguments.contains("--schedule-lifted") }
    static var overlap: Bool { ProcessInfo.processInfo.arguments.contains("--schedule-overlap") }
    static var reduceMotion: Bool { ProcessInfo.processInfo.arguments.contains("--schedule-reduce-motion") }
    static var opensProposal: Bool { enabled && !ProcessInfo.processInfo.arguments.contains("--schedule-closed") }
    static var calendarDenied: Bool { enabled && state == "denied" }
    static let hours = WorkingHours(start: 9 * 60, end: 17 * 60 + 30, weekdays: Set(1...7))
    static func events(on day: Date, calendar: Calendar = .current) -> [PlannerEvent] {
        let start = calendar.dateInterval(of: .day, for: day)?.start ?? day
        func at(_ hour: Int, _ minute: Int) -> Date { start.addingTimeInterval(Double(hour * 60 + minute) * 60) }
        return [PlannerEvent(id: "sx-sync", calendarID: "work", title: "Design sync", source: "Work", start: at(10, 0), end: at(10, 30), color: "#1BADF8"),
                PlannerEvent(id: "sx-lunch", calendarID: "home", title: "Lunch with Maya", source: "Home", start: at(12, 30), end: at(13, 30), color: "#63DA38"),
                PlannerEvent(id: "sx-oneonone", calendarID: "work", title: "1:1 with Jonas", source: "Work", start: at(15, 0), end: at(15, 30), color: "#1BADF8")]
    }
    static func projects(user: String) -> [Record] {
        [("sx-work", "Work", "#2F5BD3"), ("sx-writing", "Writing", "#4338A8"), ("sx-home", "Home", "#0B7B73"), ("sx-admin", "Admin", "#4A5568")].enumerated().map { index, row in
            Record(["id": .string(row.0), "name": .string(row.1), "user_id": .string(user), "color": .string(row.2), "order_index": .number(Double(index + 10))])
        }
    }
    /// Five tasks that fit around the meetings and one that cannot; `nofit` makes every task longer than any gap, `empty` takes the estimates away.
    static func tasks(user: String, now: Date = Date()) -> [Record] {
        var rows: [(String, Int, Int?, String)] = [("Review the Q4 numbers", 1, 60, "sx-work"), ("Draft the onboarding essay", 3, 45, "sx-writing"), ("Call the plumber", 4, 15, "sx-home"),
                                                     ("Sketch the next chapter", 3, 60, "sx-writing"), ("Renew the parking permit", 4, 45, "sx-admin"), ("Tidy the downloads folder", 4, 240, "sx-admin")]
        if state == "nofit" { rows = rows.map { ($0.0, $0.1, 300, $0.3) } }
        if state == "empty" { rows = rows.map { ($0.0, $0.1, nil, $0.3) } }
        return rows.enumerated().map { index, row in
            var task = Record.task(user: user, date: now)
            task["id"] = .string("schedule-\(index)"); task["title"] = .string(row.0); task["priority"] = .number(Double(row.1)); task["project_id"] = .string(row.3)
            if let minutes = row.2 { task["duration_minutes"] = .number(Double(minutes)) }
            return task
        }
    }
    /// `--schedule-evening` holds two of the tasks for This Evening, so the panel offers "Also place This Evening tasks".
    static var evening: Bool { enabled && ProcessInfo.processInfo.arguments.contains("--schedule-evening") }
    static var eveningOn: Bool { evening && ProcessInfo.processInfo.arguments.contains("--schedule-evening-on") }
    @MainActor static func apply(store: Store, workspace: Workspace) {
        store.snapshot = Snapshot()
        store.snapshot.tables["projects"] = projects(user: store.userID)
        store.snapshot.tables["tasks"] = tasks(user: store.userID)
        if evening {
            store.snapshot.tables["view_orders"] = [Record(["id": .string(Planning.eveningKey(store.calendarContext.today)), "user_id": .string(store.userID),
                                                            "ids": .array([.string("schedule-2"), .string("schedule-4")])])]
        }
        workspace.section = .calendar; workspace.calendarMode = .day
        workspace.calendarDay = Calendar.current.startOfDay(for: Date())
    }
}
#endif
