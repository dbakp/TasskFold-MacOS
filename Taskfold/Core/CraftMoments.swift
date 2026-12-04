import Foundation

/// Craft moments (Phase 11.15): the ring that closes, the fold, and an empty Today worth seeing. Only the platform-neutral
/// decisions and words live here; each app draws and plays them. This file is identical in the iOS and Mac repositories.
///
/// Rules (design review phase 11, section 7):
/// - The ring closes when the last of today's planned tasks is completed, once per day. Completing another task the same day,
///   or reopening and completing again, never replays it.
/// - It plays the two-note cue only when "Play sound on completion" is on.
/// - If the daily-goal toast fires on the same completion, the ring wins and the toast waits two seconds.
/// - With Reduce Motion the ring and the fold use fades only.
/// - Cut, on purpose: confetti, more sounds, haptics on every interaction, animated illustrations, level-up changes.
enum CraftMoments {
    // MARK: The ring closes

    /// What "Day done" says, from the day's ring. Nil until every task planned for today is done.
    struct DayDone: Equatable, Sendable {
        var plannedMinutes: Int
        var doneMinutes: Int
        var taskCount: Int
        /// "Day done", bold.
        var lead: String { "Day done" }
        /// " · 4h 30m planned, 4h 45m done"; a day without estimates says " · 3 tasks done".
        var rest: String {
            if plannedMinutes > 0 { return " · \(DayPlan.duration(plannedMinutes)) planned, \(DayPlan.duration(doneMinutes)) done" }
            return " · \(taskCount) \(taskCount == 1 ? "task" : "tasks") done"
        }
        var text: String { lead + rest }
        var spoken: String {
            if plannedMinutes > 0 { return "Day done. \(DayPlan.spoken(plannedMinutes)) planned, \(DayPlan.spoken(doneMinutes)) done" }
            return "Day done. \(taskCount) \(taskCount == 1 ? "task" : "tasks") done"
        }
    }

    static func dayDone(_ ring: TodayRing) -> DayDone? {
        guard ring.taskCount > 0, ring.doneCount >= ring.taskCount else { return nil }
        return DayDone(plannedMinutes: ring.plannedMinutes, doneMinutes: ring.doneMinutes, taskCount: ring.taskCount)
    }

    /// "Tomorrow: 4 tasks, first at 9:00." The first time is the earliest start among tomorrow's timed tasks; without one the
    /// line stops at the count. An empty tomorrow says so.
    static func tomorrowLine(_ tasks: [Record], now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return "" }
        let plan = DayPlan.todayTasks(tasks, day: TaskPlanner.dayKey(tomorrow, calendar: calendar), calendar: calendar).filter { $0.string("parent_id").isEmpty }
        guard !plan.isEmpty else { return "Nothing is planned for tomorrow yet." }
        let count = "\(plan.count) \(plan.count == 1 ? "task" : "tasks")"
        guard let first = plan.compactMap({ TaskPlanning.start($0, calendar: calendar) }).min() else { return "Tomorrow: \(count)." }
        return "Tomorrow: \(count), first at \(ClockFormat.string(first, locale: locale, calendar: calendar))."
    }

    /// The UserDefaults key (per account) holding the day key on which the ring last closed.
    static func ringCloseKey(account: String) -> String { "lastRingClose." + account }
    /// How long the daily-goal toast waits when it fires on the completion that closes the ring.
    static let goalToastDelay: TimeInterval = 2

    struct RingClose: Equatable, Sendable {
        /// Play the close (animation, and the "Day done" lines settle in).
        var animate = true
        /// Play the two-note cue: only with the completion-sound setting on.
        var sound: Bool
        /// The daily-goal toast waits this long so the ring has the moment to itself.
        var goalToastDelay: TimeInterval = CraftMoments.goalToastDelay
    }

    /// Whether the completion that was just saved closes the ring, once per day. `isDone` is the day's state after the
    /// completion; `lastClosedDay` is what was stored last time (`ringCloseKey`).
    static func ringClose(isDone: Bool, today: String, lastClosedDay: String?, soundEnabled: Bool) -> RingClose? {
        guard isDone, !today.isEmpty, lastClosedDay != today else { return nil }
        return RingClose(sound: soundEnabled)
    }

    /// The one trigger, independent of how the task was completed (list, editor, Calendar, Plan your day, bulk select, keyboard,
    /// widget, Siri, agent): the ring closes when Today's ring goes from "tasks planned, not all done" to `dayDone` while the app is
    /// active, and has not closed yet today. `previous` is the ring last seen on `previousDay`; with no baseline for today (first look
    /// after launch, a new day, becoming active, an empty day that fills up on load) nothing plays, so opening the app on a day that
    /// was already done shows the closed ring statically. Completions made while Today is off screen count at the moment they happen:
    /// the cue sounds then, and Today shows the closed ring when it next appears.
    static func ringClose(previous: TodayRing?, previousDay: String?, current: TodayRing, today: String, lastClosedDay: String?,
                          soundEnabled: Bool, appActive: Bool) -> RingClose? {
        guard appActive, let previous, previousDay == today, previous.taskCount > 0, dayDone(previous) == nil else { return nil }
        return ringClose(isDone: dayDone(current) != nil, today: today, lastClosedDay: lastClosedDay, soundEnabled: soundEnabled)
    }

    /// How the ring closes. `usesMovement` is false with Reduce Motion: the ring cross-fades to its final form and nothing moves.
    struct RingClosePlan: Equatable, Sendable {
        var usesMovement: Bool
        /// Segments gather into one crimson ring (600 ms, `Motion.settle`), or the cross-fade.
        var closeDuration: TimeInterval
        /// The check is drawn inside after the ring is closed (300 ms).
        var checkDelay: TimeInterval
        var checkDuration: TimeInterval
        var drawsCheck: Bool
    }
    static func ringClosePlan(reduceMotion: Bool) -> RingClosePlan {
        reduceMotion
            ? RingClosePlan(usesMovement: false, closeDuration: 0.2, checkDelay: 0, checkDuration: 0.2, drawsCheck: true)
            : RingClosePlan(usesMovement: true, closeDuration: 0.6, checkDelay: 0.6, checkDuration: 0.3, drawsCheck: true)
    }

    // MARK: The fold

    /// A completed row folds up along its top edge once the linger is over (perspective 400, rotateX 0 to -90 degrees, 260 ms,
    /// ease-in) while the rows below rise. Reduce Motion: a 150 ms fade. The data write happens at tap, never here.
    struct FoldPlan: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case rotate, fade }
        var kind: Kind
        var duration: TimeInterval
        var perspective: Double
        var endAngle: Double
        /// The rotation, in degrees, at `progress` (0...1 of the duration), eased in. Always 0 for a fade.
        func angle(at progress: Double) -> Double {
            guard kind == .rotate else { return 0 }
            let t = min(1, max(0, progress))
            return endAngle * t * t
        }
    }
    static func foldPlan(reduceMotion: Bool) -> FoldPlan {
        reduceMotion ? FoldPlan(kind: .fade, duration: 0.15, perspective: 0, endAngle: 0)
                     : FoldPlan(kind: .rotate, duration: 0.26, perspective: 400, endAngle: -90)
    }
    /// The completed row stays as it is for this long before the fold starts.
    static let lingerDuration: TimeInterval = 0.45

    // MARK: An empty Today

    /// What Today shows when nothing is due and nothing was completed today.
    struct EmptyToday: Equatable, Sendable {
        var title: String
        var line: String
        /// "Open Inbox", offered only when the Inbox holds something.
        var offersInbox: Bool
        /// "Pick from Someday", offered only when Someday holds something.
        var offersSomeday: Bool
        var spoken: String { title + " " + line }
    }
    static func emptyToday(inboxCount: Int, somedayCount: Int) -> EmptyToday {
        var line = "Nothing is due."
        if inboxCount >= 1 {
            line += inboxCount == 1 ? " 1 task in Inbox is waiting for a day." : " \(inboxCount) tasks in Inbox are waiting for a day."
        }
        return EmptyToday(title: "A clear day.", line: line, offersInbox: inboxCount >= 1, offersSomeday: somedayCount >= 1)
    }
}
