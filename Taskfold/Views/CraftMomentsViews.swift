import SwiftUI
import AppKit

// Craft moments (Phase 11.15, Mac): the ring that closes, and an empty Today worth seeing. The decisions and the words live in
// Core/CraftMoments.swift (identical in both apps); the fold of a completed row is in AppKitTaskRow.swift. Cut on purpose:
// confetti, more sounds, haptics on every interaction, animated illustrations, Momentum fanfare changes.

// MARK: The ring closes

extension Workspace {
    /// The one trigger for the ring close. It reads Today's ring and compares it with the last one seen (`CraftMoments.ringClose`),
    /// so it does not matter how a task was completed: list, editor, Calendar, Plan your day, bulk select, keyboard, widget, Siri.
    /// Called when the tasks change (RootView), and synchronously by the list's completion so the pling and the goal toast can
    /// give way to the ring. Safe to call any number of times: the baseline moves on and a close is remembered once a day.
    func observeDayRing(now: Date = Date()) {
        let calendar = Calendar.current
        let today = TaskPlanner.dayKey(now, calendar: calendar)
        let ring = DayPlan.todayRing(store.tasks, events: [], on: now, hours: store.workingHours, calendar: calendar)
        let baseline = observedRing?.account == store.userID ? observedRing : nil
        observedRing = (store.userID, today, ring)
        guard pendingRingClose == nil else { return }
        let lastClosed = UserDefaults.standard.string(forKey: CraftMoments.ringCloseKey(account: store.userID))
        guard let close = CraftMoments.ringClose(previous: baseline?.ring, previousDay: baseline?.day, current: ring, today: today, lastClosedDay: lastClosed,
                                                 soundEnabled: CompletionSound.enabled, appActive: NSApplication.shared.isActive) else { return }
        pendingRingClose = close
        if lingering.isEmpty { fireRingClose() }
    }

    /// The app became active: whatever changed while it was away is not a moment, so the next look starts a new baseline.
    func forgetObservedRing() { observedRing = nil }

    /// After a completion from the list is saved: look at the ring, then at the daily goal (whose toast waits behind the ring).
    func finishCompletion() {
        celebrateDailyGoalIfReached()
        if lingering.isEmpty { fireRingClose() }
    }

    /// Plays the close: the ring animates, the two-note cue sounds if the setting is on, and the goal toast follows two seconds later.
    func fireRingClose() {
        guard let close = pendingRingClose else {
            if let toast = pendingGoalToast { pendingGoalToast = nil; toast() }
            return
        }
        pendingRingClose = nil
        // Undone before it played: the day is not done any more, so there is nothing to close.
        let now = Date(), calendar = Calendar.current
        guard CraftMoments.dayDone(DayPlan.todayRing(store.tasks, events: [], on: now, hours: store.workingHours, calendar: calendar)) != nil else {
            if let toast = pendingGoalToast { pendingGoalToast = nil; toast() }
            return
        }
        let key = CraftMoments.ringCloseKey(account: store.userID)
        UserDefaults.standard.set(TaskPlanner.dayKey(Date(), calendar: .current), forKey: key)
        if close.animate {
            let id = UUID()
            ringClosing = id; ringCloseCount += 1
            // The close plays once; later renderings draw the finished ring as it is.
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2 * FoldMotion.slowFactor))
                if self?.ringClosing == id { self?.ringClosing = nil }
            }
        }
        if close.sound { CompletionSound.playRing() }
        if let toast = pendingGoalToast {
            pendingGoalToast = nil
            Task { try? await Task.sleep(for: .seconds(close.goalToastDelay)); toast() }
        }
    }
}

// MARK: An empty Today

/// Nothing is due and nothing was completed today: a 72 pt empty ring, "A clear day." in Fraunces, one line, and the two places
/// to go next. The Inbox sentence appears only when the Inbox holds something; with nothing anywhere the line is "Nothing is due."
struct ClearDayView: View {
    var content: CraftMoments.EmptyToday
    var openInbox: () -> Void
    var pickFromSomeday: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        VStack(spacing: 0) {
            emptyRing.accessibilityHidden(true)
            Text(content.title).font(DS.Font.emptyTitle).foregroundStyle(DS.Palette.textPrimary).padding(.top, DS.Space.l)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("emptyTitle")
            Text(content.line).font(.callout).foregroundStyle(DS.Palette.textSecondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 6).frame(maxWidth: 320)
                .accessibilityIdentifier("emptyLine")
            if content.offersInbox || content.offersSomeday {
                HStack(spacing: DS.Space.m) {
                    if content.offersInbox { pill("Open Inbox", id: "emptyOpenInbox", action: openInbox) }
                    if content.offersSomeday { pill("Pick from Someday", id: "emptyPickSomeday", action: pickFromSomeday) }
                }
                .padding(.top, 18)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 260)
        .padding(.top, DS.Space.xl)
        .opacity(shown ? 1 : 0)
        .onAppear { withAnimation(reduceMotion ? .easeOut(duration: 0.15) : Motion.settle) { shown = true } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("emptyState")
    }

    /// An empty ring: a sunken track with the dashed hairline of "no plan yet", 72 pt.
    private var emptyRing: some View {
        let size = CGFloat(Brand.Ring.size), width = CGFloat(Brand.Ring.doneWidth) * 0.7
        return ZStack {
            Circle().stroke(DS.Palette.surfaceSunken, lineWidth: width)
            Circle().stroke(DS.Palette.textTertiary, style: StrokeStyle(lineWidth: 1.5, dash: [3, 6]))
        }
        .padding(width / 2).frame(width: size, height: size)
    }

    private func pill(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.brandCrimson)
                .padding(.horizontal, 14).frame(minHeight: 30)
                .background(Color.brandCrimson.opacity(0.1), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).pointerStyle(.link).accessibilityIdentifier(id)
    }
}

// MARK: Fixtures (DEBUG)

#if DEBUG
/// `--craft-fixture=last|done|fold|open`, next to `--preview` or `--uitesting`, seeds Today with demo tasks:
/// - `last`: four tasks done and one open (45m), so completing it closes the ring. Tomorrow holds four tasks, the first at 9:00.
/// - `done`: all five already done, so Today opens on the finished ring and the "Day done" lines.
/// - `fold`: six open tasks, some without an estimate (those fold up in place; a task with an estimate flies to its ring segment).
/// - `open`: the same day with nothing done.
/// - `empty`, `empty-inbox`: no tasks at all; or two in the Inbox and two on the Someday shelf.
/// `--craft-complete-after=<seconds>[:<title prefix>]` completes a task by itself (the first open one when no title is given), as a click
/// would. `--slow-fold` stretches the fold twelve times. The once-a-day marker is cleared at launch, so a capture or test always starts fresh.
/// Demo data only; local fixture workspace only. Release builds ignore all of it.
enum CraftFixture {
    static var variant: String? { ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--craft-fixture=") }.map { String($0.dropFirst("--craft-fixture=".count)) } }
    static var enabled: Bool { variant != nil }
    static var completeAfter: (seconds: Double, title: String)? {
        guard let value = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--craft-complete-after=") })?.dropFirst("--craft-complete-after=".count) else { return nil }
        let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
        return (Double(parts.first ?? "") ?? 1, parts.count > 1 ? parts[1] : "")
    }

    @MainActor static func apply(store: Store, workspace: Workspace) {
        guard let variant else { return }
        let user = store.userID, calendar = Calendar.current
        UserDefaults.standard.removeObject(forKey: CraftMoments.ringCloseKey(account: user))
        let projects: [(String, String, String)] = [("cr-work", "Work", "#2F5BD3"), ("cr-writing", "Writing", "#C77B12"), ("cr-health", "Health", "#3E8E4A"),
                                                    ("cr-home", "Home", "#1B8F8A"), ("cr-admin", "Admin", "#8E44AD")]
        store.snapshot.tables["projects"] = projects.enumerated().map { index, entry in
            Record(["id": .string(entry.0), "name": .string(entry.1), "user_id": .string(user), "color": .string(entry.2), "order_index": .number(Double(index))])
        }
        func make(_ id: String, _ title: String, _ project: String, _ minutes: Int?, day: Int = 0, time: String? = nil, done: Bool = false) -> Record {
            var task = Record.task(user: user, project: project, date: calendar.date(byAdding: .day, value: day, to: Date()))
            task["id"] = .string(id); task["title"] = .string(title)
            if let time { task["due_time"] = .string(time) }
            if let minutes { task["duration_minutes"] = .number(Double(minutes)) }
            if done { task["completed"] = .bool(true); task["completed_at"] = .string(Dates.timestamp()) }
            return task
        }
        var tasks: [Record]
        switch variant {
        case "fold":
            tasks = [make("cr-q4", "Review the Q4 numbers", "cr-work", 60), make("cr-plumber", "Call the plumber", "cr-home", nil), make("cr-chapter", "Sketch the next chapter", "cr-writing", 60),
                     make("cr-parking", "Renew the parking permit", "cr-admin", nil), make("cr-walk", "A walk, without the phone", "cr-health", 30), make("cr-essay", "Draft the onboarding essay", "cr-writing", 45)]
        case "open":
            tasks = [make("cr-q4", "Review the Q4 numbers", "cr-work", 90), make("cr-idea", "Make time for the big idea", "cr-writing", 60), make("cr-walk", "A walk, without the phone", "cr-health", 30),
                     make("cr-plumber", "Call the plumber", "cr-home", 15), make("cr-plan", "Plan something worth looking forward to", "cr-home", 45)]
        default:
            let all = variant == "done"
            tasks = [make("cr-q4", "Review the Q4 numbers", "cr-work", 90, done: true), make("cr-idea", "Make time for the big idea", "cr-writing", 60, done: true),
                     make("cr-walk", "A walk, without the phone", "cr-health", 30, done: true), make("cr-plumber", "Call the plumber", "cr-home", 15, done: true),
                     make("cr-plan", "Plan something worth looking forward to", "cr-home", 45, done: all)]
        }
        tasks += [make("cr-t1", "Prepare the board update", "cr-work", 60, day: 1, time: "09:00"), make("cr-t2", "Pick up the dry cleaning", "cr-home", 15, day: 1, time: "12:30"),
                  make("cr-t3", "Reply to the partner emails", "cr-work", 30, day: 1), make("cr-t4", "Book the dentist", "cr-admin", 15, day: 1)]
        store.snapshot.tables["tasks"] = tasks
        workspace.section = .today
        // `empty`: nothing anywhere. `empty-inbox`: two tasks in the Inbox and two on the Someday shelf (the UI tests' twins of --empty-fixture).
        if variant == "empty" || variant == "empty-inbox" {
            store.snapshot.tables["tasks"] = []
            if variant == "empty-inbox" {
                let held = ["Read that article about slow productivity", "Reply to Maya about the weekend"].map { title -> Record in var task = Record.task(user: user); task["title"] = .string(title); return task }
                let shelf = ["Learn to play the cello", "Build a bookshelf for the hallway"].map { title -> Record in var task = Record.task(user: user); task["title"] = .string(title); return task }
                store.snapshot.tables["tasks"] = held + shelf
                store.snapshot.tables["view_orders"] = [Record(["id": .string(Planning.somedayKey), "user_id": .string(user), "ids": .array(shelf.map { .string($0.id) })])]
            }
        }
        guard let completion = completeAfter else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(completion.seconds))
            let open = store.tasks.first { !$0.completed && TaskPlanner.plannedDay($0) == store.calendarContext.today && (completion.title.isEmpty || $0.title.hasPrefix(completion.title)) }
            if let open { workspace.complete(open) }
        }
    }
}
#endif
