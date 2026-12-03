import Foundation
import Observation

/// Settings and sync state for "Show time blocks in Calendar". Off by default; the choice, the chosen calendar and the
/// task-to-event mapping live on this device only (calendar identifiers are device-specific).
/// This file is identical in the iOS and Mac repositories.
@MainActor @Observable final class CalendarBlocksController {
    static let shared: CalendarBlocksController = {
        #if DEBUG
        if let fixture = debugFixture {
            let controller = CalendarBlocksController(store: fixture.store, defaults: fixture.defaults)
            controller.debounce = fixture.debounce
            return controller
        }
        if ProcessInfo.processInfo.arguments.contains("--uitesting") || ProcessInfo.processInfo.arguments.contains("--preview") { return CalendarBlocksController(store: EmptyCalendarBlockStore()) }
        #endif
        return CalendarBlocksController(store: SystemCalendarBlockStore())
    }()

    #if DEBUG
    /// Set once at launch by a DEBUG fixture (`--calendar-link-fixture`) before `shared` is first read: an in-memory calendar, throwaway
    /// defaults and a short debounce, so tests never reach EventKit or the person's real calendars.
    @MainActor static var debugFixture: (store: any CalendarBlockStoring, defaults: UserDefaults, debounce: Duration)?
    #endif
    private let store: any CalendarBlockStoring
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var running = false
    @ObservationIgnored private var rerun = false
    @ObservationIgnored private var lastTasks: [Record] = []

    private(set) var account = ""
    private(set) var enabled = false
    private(set) var calendars: [PlannerCalendar] = []
    /// The calendar chosen by the user; nil means the calendar named "Taskfold".
    private(set) var chosenCalendarID: String?
    private(set) var calendarName = CalendarBlocks.calendarTitle
    private(set) var status = ""
    private(set) var busy = false
    private(set) var lastSynced: Date?
    private(set) var revision = 0
    /// Tasks that have an event in the calendar right now; the Day grid draws a calendar glyph on their blocks.
    private(set) var linkedTaskIDs: Set<String> = []
    /// Set when the chosen calendar went away and blocks went to "Taskfold" instead; the view shows it once as a toast.
    private(set) var fallbackNotice: String?
    /// How long a calendar change settles before it is read (a burst of EKEventStoreChanged becomes one read).
    @ObservationIgnored var debounce: Duration = .seconds(3)
    @ObservationIgnored private var linkTasks: (@MainActor () -> [Record])?
    @ObservationIgnored private var linkApply: (@MainActor ([CalendarLink.Action]) -> Bool)?
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var usingFallback = false

    init(store: any CalendarBlockStoring, defaults: UserDefaults = .standard) {
        self.store = store; self.defaults = defaults
    }

    private static let enabledKey = "calendarBlocks.enabled", ownerKey = "calendarBlocks.owner",
                               calendarKey = "calendarBlocks.calendar", mappingKey = "calendarBlocks.mapping", ledgerKey = "calendarBlocks.ledger"
    private var mapping: [String: String] {
        get { (defaults.dictionary(forKey: Self.mappingKey) as? [String: String]) ?? [:] }
        set { defaults.set(newValue, forKey: Self.mappingKey); linkedTaskIDs = Set(newValue.keys) }
    }
    /// What Taskfold last wrote per event, on this device only (never synced). Cleared whenever the mapping is.
    private(set) var ledger: CalendarLink.Ledger {
        get { defaults.data(forKey: Self.ledgerKey).flatMap { try? JSONDecoder().decode(CalendarLink.Ledger.self, from: $0) } ?? CalendarLink.Ledger() }
        set {
            if newValue.entries.isEmpty { defaults.removeObject(forKey: Self.ledgerKey) }
            else if let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: Self.ledgerKey) }
        }
    }
    private func resetLinkState() { mapping = [:]; ledger = CalendarLink.Ledger() }
    /// Syncing runs only for the account that switched it on, so a second account never deletes the first one's blocks.
    var active: Bool { enabled && !account.isEmpty }

    func bind(account: String) {
        guard self.account != account else { return }
        self.account = account
        let owner = defaults.string(forKey: Self.ownerKey) ?? ""
        enabled = defaults.bool(forKey: Self.enabledKey) && !account.isEmpty && owner == account
        chosenCalendarID = defaults.string(forKey: Self.calendarKey)
        linkedTaskIDs = enabled ? Set(mapping.keys) : []
        status = enabled ? "" : (defaults.bool(forKey: Self.enabledKey) && !owner.isEmpty && owner != account ? "Time blocks are on for another account on this device. Switching on here takes them over." : "")
        revision += 1
    }

    // MARK: Switching on and off

    /// Asks for calendar access only now, when the user switches the feature on.
    func enable() async {
        guard !account.isEmpty else { return }
        let token = account
        do {
            guard try await store.requestFullAccess() else {
                status = "Calendar access was not granted. Time blocks need full calendar access, because Taskfold reads back its own events to update and remove them. Allow it in system settings, then try again."
                revision += 1; return
            }
            guard token == account else { return }
            if defaults.string(forKey: Self.ownerKey) != account { resetLinkState() }
            defaults.set(account, forKey: Self.ownerKey); defaults.set(true, forKey: Self.enabledKey)
            enabled = true; status = ""; revision += 1
            await refreshCalendars()
            await sync(tasks: lastTasks)
        } catch {
            status = "Could not turn on time blocks: " + error.localizedDescription; revision += 1
        }
    }

    /// Stops syncing. When `removeEvents`, also deletes every Taskfold event from the calendar.
    func disable(removeEvents: Bool) async {
        let id = await currentCalendarID(create: false)
        enabled = false
        defaults.set(false, forKey: Self.enabledKey); defaults.removeObject(forKey: Self.ownerKey); resetLinkState()
        status = ""; revision += 1
        guard removeEvents else { status = "Time blocks stay in your calendar until you delete them there."; return }
        guard let id else { return }
        do {
            let removed = try await store.removeAll(calendarID: id)
            status = removed == 0 ? "" : "Removed \(removed) time block\(removed == 1 ? "" : "s") from Calendar."
        } catch let failure as CalendarBlockFailure { status = failure.message } catch { status = "Could not remove time blocks: " + error.localizedDescription }
        revision += 1
    }

    /// Removing the account takes its blocks with it, best effort.
    func eraseAccount(_ erased: String) async {
        guard defaults.string(forKey: Self.ownerKey) == erased else { return }
        await disable(removeEvents: true)
    }

    // MARK: Calendar choice

    func refreshCalendars() async {
        calendars = await store.writableCalendars()
        if let chosenCalendarID, let match = calendars.first(where: { $0.id == chosenCalendarID }) { calendarName = match.title }
        else if chosenCalendarID == nil { calendarName = CalendarBlocks.calendarTitle }
        revision += 1
    }

    /// `nil` goes back to the calendar named "Taskfold". Blocks already written to the old calendar are removed first.
    func chooseCalendar(_ id: String?) async {
        guard id != chosenCalendarID else { return }
        let previous = await currentCalendarID(create: false)
        if let previous { _ = try? await store.removeAll(calendarID: previous) }
        chosenCalendarID = id; resetLinkState(); usingFallback = false
        if let id { defaults.set(id, forKey: Self.calendarKey) } else { defaults.removeObject(forKey: Self.calendarKey) }
        await refreshCalendars()
        await sync(tasks: lastTasks)
    }

    private func currentCalendarID(create: Bool) async -> String? {
        guard await store.access() == .full else { return nil }
        if let chosenCalendarID { return (try? await store.resolveCalendar(preferredID: chosenCalendarID))?.id }
        if !create {
            return await store.writableCalendars().first { $0.title == CalendarBlocks.calendarTitle }?.id
        }
        return (try? await store.resolveCalendar(preferredID: nil))?.id
    }

    // MARK: Two-way link

    /// The platform glue for reading calendar changes back into tasks. `tasks` returns the current tasks; `apply` writes the
    /// actions through the normal store path as one undo group (and shows the toast) and returns whether they were saved.
    func configureLink(tasks: @escaping @MainActor () -> [Record], apply: @escaping @MainActor ([CalendarLink.Action]) -> Bool) {
        linkTasks = tasks; linkApply = apply
    }
    func clearFallbackNotice() { fallbackNotice = nil }

    /// A calendar change (EKEventStoreChanged). Bursts collapse into one read after `debounce`.
    func calendarDidChange() {
        guard active else { return }
        debounceTask?.cancel()
        let wait = debounce
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self else { return }
            await self.sync(tasks: self.linkTasks?() ?? self.lastTasks)
        }
    }

    /// Reads the marked events, lets `CalendarLink.reconcile` decide what changed in the calendar, applies those actions, and only then
    /// stores the new ledger. A failed read skips the whole step: a missing read is never a deletion.
    /// Returns false when changes were found but could not be applied; the pass then writes nothing, so the person's edit in
    /// Calendar is not overwritten with the task's old time before the next read gets another go.
    private func readBack(calendarID: String, now: Date, calendar: Calendar) async -> Bool {
        guard let linkApply, let linkTasks else { return true }
        let window = CalendarBlocks.window(now: now, calendar: calendar)
        let events: [CalendarBlocks.Event]
        do { events = try await store.markedEvents(calendarID: calendarID, window: window) } catch { return true }
        guard active else { return true }
        let result = CalendarLink.reconcile(tasks: linkTasks(), events: events, ledger: ledger, window: window, calendar: calendar)
        if result.actions.isEmpty { if result.ledger != ledger { ledger = result.ledger }; return true }
        guard linkApply(result.actions) else { return false }   // not applied: keep the old ledger, so the next read decides again
        ledger = result.ledger
        lastTasks = linkTasks()
        return true
    }

    /// The chosen calendar, or "Taskfold" when it is gone or read-only (with a one-time notice). The ledger and mapping belong to
    /// one calendar, so they start over on the switch.
    private func resolveForSync() async throws -> PlannerCalendar {
        do {
            let resolved = try await store.resolveCalendar(preferredID: chosenCalendarID)
            usingFallback = false
            return resolved
        } catch CalendarBlockFailure.calendarUnavailable where chosenCalendarID != nil {
            let fallback = try await store.resolveCalendar(preferredID: nil)
            if !usingFallback {
                usingFallback = true; resetLinkState()
                fallbackNotice = "Your chosen calendar isn\u{2019}t available, so blocks went to Taskfold"
            }
            return fallback
        }
    }

    // MARK: Sync

    /// Mirror `tasks` into the calendar. Each pass first reads back what changed in the calendar (so a move made there is never
    /// overwritten by the task's old time), then writes. Calls made while a sync runs collapse into one follow-up pass.
    func sync(tasks: [Record], now: Date = Date(), calendar: Calendar = .current) async {
        lastTasks = tasks
        guard active else { return }
        guard !running else { rerun = true; return }
        running = true; busy = true; revision += 1
        defer { running = false; busy = false; revision += 1 }
        repeat {
            rerun = false
            let owner = account
            do {
                switch await store.access() {
                case .full: break
                case .writeOnly, .denied, .notDetermined:
                    status = CalendarBlockFailure.accessNeeded.message; return
                }
                let resolved = try await resolveForSync()
                guard active, owner == account else { return }
                calendarName = resolved.title
                guard await readBack(calendarID: resolved.id, now: now, calendar: calendar) else { status = "A change made in Calendar could not be applied yet."; return }
                guard active, owner == account else { return }
                let outcome = try await CalendarBlockSync.run(tasks: lastTasks, store: store, calendarID: resolved.id, mapping: mapping, keepCompleted: true, now: now, calendar: calendar)
                guard active, owner == account else { return }
                mapping = outcome.mapping
                let next = ledger.recording(plan: outcome.plan, desired: outcome.desired, created: outcome.createdIdentifiers)
                if next != ledger { ledger = next }
                lastSynced = now; status = ""
            } catch let failure as CalendarBlockFailure { status = failure.message; return } catch { status = "Calendar update failed: " + error.localizedDescription; return }
        } while rerun
    }
}
