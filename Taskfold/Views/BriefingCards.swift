import SwiftUI

// Your day at a glance (Phase 11.13, rank 5): the morning card and the wrap-up card on Today, under the header.
// Every fact and the one suggestion come from Core (`Briefing`); this file draws them and wires the buttons to flows
// that already exist: Schedule My Day (the Day view's proposal), Plan Your Day, Move to Someday (with undo) and Shut Down.
// No notification, no model, one card at a time.

/// Where the cards sit: the Today header column, between the ring and the first section. Nothing is drawn when
/// `Briefing.outcome` says there is nothing to offer.
struct BriefingCards: View {
    @Environment(Store.self) private var store
    @Environment(Workspace.self) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Today's calendar events and whether the calendar is connected, as the ring reads them.
    var events: [PlannerEvent]
    var calendarConnected: Bool

    var body: some View {
        // Re-read every minute so the morning card leaves at the cut-off and the wrap-up card arrives when working hours end.
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let outcome = BriefingMemo.outcome(store: store, events: BriefingFixture.events ?? events, calendarConnected: BriefingFixture.connected ?? calendarConnected,
                                               now: BriefingFixture.now ?? context.date)
            Group {
                switch outcome {
                case .morning(let card): MorningCard(card: card, startsWithoutEstimates: startsWithoutEstimates)
                case .wrapUp(let card): WrapUpCard(card: card)
                case .hidden: EmptyView()
                }
            }
            .transition(.opacity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: outcome)
        }
    }

    /// "Plan My Day" opens at Estimate when nothing planned today has an estimate yet.
    private var startsWithoutEstimates: Bool {
        let today = DayPlan.todayTasks(store.tasks, day: store.calendarContext.today)
        return !today.isEmpty && today.allSatisfy { $0.durationMinutes == nil }
    }
}

/// The card's chrome: a `cell` surface, radius 14, 16 pt padding, a hairline instead of a shadow.
private struct BriefingSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(DS.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(brand: Brand.cell), in: .rect(cornerRadius: DS.Radius.l, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.l, style: .continuous).strokeBorder(DS.Palette.separator.opacity(0.7), lineWidth: 0.5))
    }
}

private extension Color {
    /// The mockup's `--amber`: a calm caution that is not an error (#B25E00 light, #F2A33A dark).
    static var briefingAmber: Color { Color(brand: BrandPair(0xB25E00, 0xF2A33A)) }
}

/// A card button: 28 pt tall capsule. `fill` is the one primary action in crimson with white ink; the plain one carries a hairline.
private struct BriefingButtonStyle: ButtonStyle {
    var fill = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body, weight: fill ? .semibold : .medium))
            .foregroundStyle(fill ? Color(brand: Brand.onCrimsonFill) : DS.Palette.textPrimary)
            .padding(.horizontal, DS.Space.m).frame(height: 28)
            .background { if fill { Capsule().fill(DS.Palette.accentFill.opacity(configuration.isPressed ? 0.85 : 1)) } }
            .overlay { if !fill { Capsule().strokeBorder(DS.Palette.separator, lineWidth: 1) } }
            .contentShape(Capsule())
            .fixedSize()
    }
}

private struct BriefingLineText: View {
    let line: Briefing.Line
    var body: some View {
        line.segments.reduce(Text("")) { text, segment in
            var piece = Text(segment.text)
            if segment.strong { piece = piece.fontWeight(.semibold).foregroundStyle(DS.Palette.textPrimary) }
            else { piece = piece.foregroundStyle(segment.alert ? Color.briefingAmber : DS.Palette.textPrimary) }
            if segment.alert { piece = piece.fontWeight(.semibold) }
            return text + piece
        }
        .font(DS.Font.taskTitle)
        // No fixedSize(vertical) here or on the drop row: with it the card raised Today's minimum height past the window (1155 pt of
        // content in an 840 pt window), which pushed the toast and the sidebar footer below the window's bottom edge.
    }
}

// MARK: Morning

private struct MorningCard: View {
    @Environment(Store.self) private var store
    @Environment(Workspace.self) private var workspace
    let card: Briefing.Morning
    let startsWithoutEstimates: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(alignment: .firstTextBaseline) {
                Text(card.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(DS.Palette.textPrimary)
                    .accessibilityHidden(true)
                Spacer(minLength: DS.Space.m)
                Button("Not today") { _ = store.dismissBriefing() }
                    .buttonStyle(.plain).font(DS.Font.taskTitle).foregroundStyle(DS.Palette.textSecondary).pointerStyle(.link)
                    .help("Hide this until tomorrow").accessibilityHint("Hides this card until tomorrow").accessibilityIdentifier("briefingNotToday")
            }
            VStack(alignment: .leading, spacing: 9) {
                if let agenda = card.agenda { row("calendar", tint: DS.Palette.textSecondary) { BriefingLineText(line: agenda) }.accessibilityIdentifier("briefingAgenda") }
                row("clock", tint: DS.Palette.textSecondary) { BriefingLineText(line: card.plan) }.accessibilityIdentifier("briefingPlan")
                if let drop = card.drop { dropRow(drop) }
            }
            HStack {
                Spacer(minLength: 0)
                Button(card.action.title) { run(card.action) }
                    .buttonStyle(BriefingButtonStyle(fill: true))
                    .accessibilityHint(card.action == .scheduleMyDay ? "Opens a proposal for today on the Day view. Nothing moves until you apply it" : "Opens Plan your day")
                    .accessibilityIdentifier("briefingPrimary")
            }
        }
        .modifier(BriefingSurface())
        // One group for VoiceOver: "Thursday at a glance. 3 meetings, first at 9:30, 4 hours 30 minutes free. …", buttons apart.
        .accessibilityElement(children: .contain)
        .accessibilityLabel(card.spoken)
        .accessibilityIdentifier("briefingMorningCard")
    }

    private func row<Content: View>(_ symbol: String, tint: Color, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(tint).frame(width: 20, alignment: .leading).accessibilityHidden(true)
            content().accessibilityHidden(true)
            Spacer(minLength: 0)
        }
    }
    private func dropRow(_ drop: Briefing.Drop) -> some View {
        HStack(alignment: .top, spacing: DS.Space.s) {
            Image(systemName: "arrow.down").font(.system(size: 13, weight: .semibold)).foregroundStyle(DS.Palette.accent).frame(width: 20, alignment: .leading).padding(.top, 1).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                (Text("Consider dropping ") + Text(drop.title.isEmpty ? "an untitled task" : drop.title).fontWeight(.semibold))
                    .font(DS.Font.taskTitle).foregroundStyle(DS.Palette.textPrimary).lineLimit(2)
                Text(drop.detail).font(DS.Font.taskTitle).foregroundStyle(DS.Palette.textSecondary)
            }
            .accessibilityHidden(true)
            Spacer(minLength: DS.Space.m)
            Button("Someday") { workspace.moveToSomeday([drop.taskID]) }
                .buttonStyle(BriefingButtonStyle())
                .help("Move this task to Someday. Undo is in the bar that appears.")
                .accessibilityLabel("Move \(drop.title.isEmpty ? "the task" : drop.title) to Someday").accessibilityIdentifier("briefingSomeday")
        }
    }

    private func run(_ action: Briefing.Action) {
        switch action {
        case .scheduleMyDay: workspace.openScheduleMyDay()
        case .planMyDay:
            workspace.planningStart = startsWithoutEstimates ? .estimate : nil
            workspace.planning = .day
        }
    }
}

// MARK: Wrap-up

private struct WrapUpCard: View {
    @Environment(Workspace.self) private var workspace
    let card: Briefing.WrapUp

    var body: some View {
        HStack(alignment: .center, spacing: DS.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(card.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(DS.Palette.textPrimary)
                Text(card.detail).font(DS.Font.taskTitle).foregroundStyle(DS.Palette.textSecondary).monospacedDigit()
            }
            .accessibilityElement(children: .ignore).accessibilityLabel(card.spoken).accessibilityIdentifier("briefingWrapUpText")
            Spacer(minLength: DS.Space.m)
            Button(card.action) { workspace.shuttingDown = true }
                .buttonStyle(BriefingButtonStyle(fill: true))
                .accessibilityHint("Review today and close it").accessibilityIdentifier("briefingShutDown")
        }
        .modifier(BriefingSurface())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("briefingWrapUpCard")
    }
}

// MARK: Memo

/// The facts read every task (a few times each), and the header asks on each body pass. They depend only on the tasks, the
/// events, the working hours, the planning markers and the minute, so they are kept until one of those changes.
@MainActor enum BriefingMemo {
    private struct Key: Equatable {
        var store: ObjectIdentifier; var account: String; var generation: UUID; var revision: Int
        var events: [PlannerEvent]; var connected: Bool; var hours: JSON; var state: DayPlanState; var dismissed: Bool; var vacation: Bool
        var completed: Int; var minute: Int
    }
    private static var cached: (key: Key, outcome: Briefing.Outcome)?
    static func outcome(store: Store, events: [PlannerEvent], calendarConnected: Bool, now: Date) -> Briefing.Outcome {
        let key = Key(store: ObjectIdentifier(store), account: store.userID, generation: store.workspaceGeneration, revision: store.taskRevision, events: events, connected: calendarConnected,
                      hours: store.workingHoursDocument, state: store.dayPlanState, dismissed: store.briefingDismissed, vacation: store.briefingVacation(now: now),
                      completed: store.completedTodayRoots(now: now), minute: Int(now.timeIntervalSinceReferenceDate / 60))
        if let cached, cached.key == key { return cached.outcome }
        let outcome = store.briefing(events: events, calendarConnected: calendarConnected, now: now)
        cached = (key, outcome)
        return outcome
    }
}

extension Workspace {
    /// Plan ▸ Schedule My Day: the Calendar's Day view for today, which answers by building a proposal.
    func openScheduleMyDay() {
        section = .calendar; calendarMode = .day
        calendarDay = Calendar.current.startOfDay(for: Date()); scheduleMyDayPending = true
    }
}

// MARK: Fixture

enum BriefingFixture {
    #if DEBUG
    /// `--briefing-fixture=morning|amber|noestimates|nocalendar|dismissed|planned|quiet|wrapup`, next to `--preview` or `--uitesting`.
    /// Morning variants sit at 08:12 and the wrap-up at 17:48 on today's date, whatever the real clock says, so a capture or a test
    /// reaches the state at any hour. Demo data only; local fixture workspace only.
    static var variant: String? { ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--briefing-fixture=") }.map { String($0.dropFirst(19)) } }
    static var enabled: Bool { variant != nil }
    static var now: Date? {
        guard let variant else { return nil }
        let calendar = Calendar.current
        let (hour, minute) = variant == "wrapup" ? (17, 48) : (8, 12)
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: Date())
    }
    static var connected: Bool? { variant == nil ? nil : variant != "nocalendar" }
    /// The wrap-up variant sits after working hours.
    static var afterHours: Bool { variant == "wrapup" }
    /// What the ring reads: the same meetings, or none when the fixture has no calendar, exactly as the real ring reads `CalendarBusyStore`.
    static var ringEvents: [PlannerEvent]? { connected == false ? [] : events }
    /// Three meetings from 09:30: 3 h 30 m busy against 09:00 to 17:00 leaves 4 h 30 m free (the mockup).
    static var events: [PlannerEvent]? {
        guard variant != nil, let day = now else { return nil }
        let calendar = Calendar.current, start = calendar.startOfDay(for: day)
        func at(_ hour: Int, _ minute: Int) -> Date { start.addingTimeInterval(Double(hour * 60 + minute) * 60) }
        return [PlannerEvent(id: "br-review", calendarID: "work", title: "Design review", source: "Work", start: at(9, 30), end: at(10, 30), color: "#1BADF8"),
                PlannerEvent(id: "br-sprint", calendarID: "work", title: "Sprint planning", source: "Work", start: at(11, 0), end: at(12, 30), color: "#1BADF8"),
                PlannerEvent(id: "br-oneonone", calendarID: "work", title: "1:1 with Alex", source: "Work", start: at(15, 0), end: at(16, 0), color: "#1BADF8")]
    }

    @MainActor static func apply(store: Store, workspace: Workspace) {
        guard let variant else { return }
        let user = store.userID, calendar = Calendar.current
        let projects: [(String, String, String)] = [("br-work", "Work", "#2F5BD3"), ("br-writing", "Writing", "#C77B12"), ("br-home", "Home", "#1B8F8A"), ("br-admin", "Admin", "#8E44AD")]
        store.snapshot.tables["projects"] = projects.enumerated().map { index, entry in
            Record(["id": .string(entry.0), "name": .string(entry.1), "user_id": .string(user), "color": .string(entry.2), "order_index": .number(Double(index))])
        }
        let stamp = ISO8601DateFormatter()
        func make(_ id: String, _ title: String, _ project: String, minutes: Int?, day: Int = 0, priority: Int = 4, done: Date? = nil) -> Record {
            var task = Record.task(user: user, project: project, date: calendar.date(byAdding: .day, value: day, to: Date()), createdAt: stamp.string(from: calendar.date(byAdding: .day, value: -30, to: Date()) ?? Date()))
            task["id"] = .string(id); task["title"] = .string(title); task["priority"] = .number(Double(priority))
            if let minutes, variant != "noestimates" { task["duration_minutes"] = .number(Double(minutes)) }
            if let done { task["completed"] = .bool(true); task["completed_at"] = .string(stamp.string(from: done)) }
            return task
        }
        var tasks: [Record] = []
        let clock = now ?? Date()
        switch variant {
        case "quiet":
            break
        case "wrapup":
            let earlier = clock.addingTimeInterval(-3 * 3600)
            tasks = [make("br-q4", "Review the Q4 numbers", "br-work", minutes: 60, done: earlier), make("br-notes", "Write the release notes", "br-writing", minutes: 45, done: earlier),
                     make("br-dentist", "Book the dentist", "br-admin", minutes: 15, done: earlier), make("br-plants", "Water the plants", "br-home", minutes: 10, done: earlier),
                     make("br-email", "Reply to the partner emails", "br-work", minutes: 30, done: earlier),
                     make("br-parking", "Renew the parking permit", "br-admin", minutes: 45), make("br-chapter", "Sketch the next chapter", "br-writing", minutes: 60)]
        default:
            tasks = [make("br-q4", "Review the Q4 numbers", "br-work", minutes: 60), make("br-chapter", "Sketch the next chapter", "br-writing", minutes: 60),
                     make("br-parking", "Renew the parking permit", "br-admin", minutes: 45), make("br-email", "Reply to the partner emails", "br-work", minutes: 30),
                     make("br-dentist", "Book the dentist", "br-admin", minutes: 15), make("br-plants", "Water the plants", "br-home", minutes: 15),
                     // A priority task that is overdue, which the drop rule must skip, and the one it picks: nine days, no priority, no deadline.
                     make("br-proposal", "Send the revised proposal", "br-work", minutes: 30, day: -1, priority: 1),
                     make("br-downloads", "Tidy the downloads folder", "br-home", minutes: nil, day: -9)]
            if variant == "amber" { tasks.append(make("br-deck", "Rewrite the pitch deck", "br-work", minutes: 120)) }
        }
        store.snapshot.tables["tasks"] = tasks
        store.snapshot.tables["view_preferences"] = [Record(["id": .string("planner"), "user_id": .string(user), "working_hours": WorkingHours(start: 540, end: 1020, weekdays: Set(1...7)).document])]
        let today = store.calendarContext.today
        var markers: [Record] = []
        if variant == "dismissed" { markers.append(Record(["id": .string(Briefing.dismissKey(today)), "user_id": .string(user), "ids": .array([])])) }
        if variant == "planned" { markers.append(Record(["id": .string(DayPlan.plannedKey(today)), "user_id": .string(user), "ids": .array(tasks.prefix(3).map { .string($0.id) })])) }
        store.snapshot.tables["view_orders"] = markers
        store.setViewValue(.today, field: "include_completed", value: .bool(variant == "wrapup"))
        store.setViewValue(.today, field: "sort_by", value: .string("manual"))
        workspace.section = .today
    }
    #else
    static var enabled: Bool { false }
    static var afterHours: Bool { false }
    static var now: Date? { nil }
    static var connected: Bool? { nil }
    static var events: [PlannerEvent]? { nil }
    static var ringEvents: [PlannerEvent]? { nil }
    @MainActor static func apply(store: Store, workspace: Workspace) {}
    #endif
}
