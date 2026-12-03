import Foundation
import AppKit
import EventKit

// Phase 11.9: the platform readers behind the import sheet. Each source sits behind a small protocol that returns the
// plain value types Core already maps (RemindersImport, ThingsImport, TickTickImport). Tests and captures use the
// DEBUG fakes at the bottom, chosen by `--import-fixture=reminders|ticktick|things`; a test or preview launch without
// that flag gets a reader that refuses, so nothing in a test run can reach the real Reminders, Things or EventKit or
// raise a permission dialog.

enum ImportProblem: Equatable {
    case remindersNotAllowed(canAsk: Bool)
    case thingsNotInstalled
    case thingsNotRunning
    case thingsNotAllowed
    case notATickTickBackup(line: Int, detail: String)
    case unreadableFile
    case unavailable(String)

    var title: String {
        switch self {
        case .remindersNotAllowed(let canAsk): return canAsk ? "Taskfold needs to read your Reminders." : "Taskfold can’t read your Reminders. Allow it in System Settings ▸ Privacy & Security ▸ Reminders."
        case .thingsNotInstalled: return "Things isn’t installed on this Mac."
        case .thingsNotRunning: return "Open Things and keep it open while importing."
        case .thingsNotAllowed: return "Taskfold needs permission to read Things. System Settings ▸ Privacy & Security ▸ Automation."
        case .notATickTickBackup: return "This isn’t a TickTick backup file."
        case .unreadableFile: return "That file couldn’t be read."
        case .unavailable(let text): return text
        }
    }
    var detail: String? {
        switch self {
        case .notATickTickBackup(let line, let detail): return "Line \(line): \(detail)"
        case .unreadableFile: return "Choose the .csv from TickTick ▸ Settings ▸ Backup."
        default: return nil
        }
    }
    var identifier: String {
        switch self {
        case .remindersNotAllowed: return "importProblem-reminders"
        case .thingsNotInstalled: return "importProblem-things-not-installed"
        case .thingsNotRunning: return "importProblem-things-not-running"
        case .thingsNotAllowed: return "importProblem-things-not-allowed"
        case .notATickTickBackup: return "importProblem-ticktick"
        case .unreadableFile: return "importProblem-unreadable"
        case .unavailable: return "importProblem-unavailable"
        }
    }
}

struct ImportProblemError: Error { var problem: ImportProblem }

struct RemindersSnapshot: Sendable {
    var lists: [RemindersListValue]
    var reminders: [RemindersReminderValue]
}

struct ThingsSnapshot: Sendable {
    var areas: [ThingsAreaValue]
    var projects: [ThingsProjectValue]
    var todos: [ThingsTodoValue]
}

enum RemindersAccess: Equatable, Sendable { case allowed, notDetermined, denied }

protocol RemindersReading: Sendable {
    func access() -> RemindersAccess
    /// Shows the system question. Called only from the Allow… button.
    func requestAccess() async -> Bool
    func read() async throws -> RemindersSnapshot
    /// Only for the option "Mark imported reminders done".
    func markDone(ids: [String]) async throws
}

protocol ThingsReading: Sendable {
    func read(includeLogbook: Bool, logbookDays: Int) async throws -> ThingsSnapshot
}

protocol TickTickFileReading: Sendable {
    /// `nil` reads the fixture (tests); a URL reads a file the person chose.
    func text(at url: URL?) throws -> String
}

enum ImportReaders {
    #if DEBUG
    static var fixture: String? {
        for argument in ProcessInfo.processInfo.arguments where argument.hasPrefix("--import-fixture=") { return String(argument.dropFirst("--import-fixture=".count)) }
        return nil
    }
    /// `--import-fixture-fail=denied|not-asked|not-installed|not-running|not-allowed|bad-csv|unreadable`
    static var failure: String? {
        for argument in ProcessInfo.processInfo.arguments where argument.hasPrefix("--import-fixture-fail=") { return String(argument.dropFirst("--import-fixture-fail=".count)) }
        return nil
    }
    static var isolated: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("--uitesting") || arguments.contains("--preview") || arguments.contains { $0.hasPrefix("--capture") } || fixture != nil
    }
    #endif

    static var reminders: any RemindersReading {
        #if DEBUG
        if fixture == "reminders" { return FixtureRemindersReader(failure: failure) }
        if isolated { return RefusingReader() }
        #endif
        return EventKitRemindersReader()
    }
    static var things: any ThingsReading {
        #if DEBUG
        if fixture == "things" { return FixtureThingsReader(failure: failure) }
        if isolated { return RefusingReader() }
        #endif
        return AppleEventsThingsReader()
    }
    static var tickTick: any TickTickFileReading {
        #if DEBUG
        if fixture == "ticktick" { return FixtureTickTickReader(failure: failure) }
        if isolated { return RefusingReader() }
        #endif
        return FileTickTickReader()
    }
    /// True when the sheet should read without a file panel (tests and captures).
    static var tickTickFromFixture: Bool {
        #if DEBUG
        return fixture == "ticktick"
        #else
        return false
        #endif
    }
}

#if DEBUG
/// Used by every test or preview launch that did not ask for a fixture.
struct RefusingReader: RemindersReading, ThingsReading, TickTickFileReading {
    private var refusal: ImportProblemError { ImportProblemError(problem: .unavailable("Importing from other apps is switched off in this test build.")) }
    func access() -> RemindersAccess { .denied }
    func requestAccess() async -> Bool { false }
    func read() async throws -> RemindersSnapshot { throw refusal }
    func markDone(ids: [String]) async throws { throw refusal }
    func read(includeLogbook: Bool, logbookDays: Int) async throws -> ThingsSnapshot { throw refusal }
    func text(at url: URL?) throws -> String { throw refusal }
}
#endif

// MARK: - TickTick

struct FileTickTickReader: TickTickFileReading {
    func text(at url: URL?) throws -> String {
        guard let url else { throw ImportProblemError(problem: .unreadableFile) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { throw ImportProblemError(problem: .unreadableFile) }
        if let text = String(data: data, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .utf16) { return text }
        throw ImportProblemError(problem: .unreadableFile)
    }
}

// MARK: - Reminders (EventKit, read only)

struct EventKitRemindersReader: RemindersReading {
    func access() -> RemindersAccess {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess, .authorized: return .allowed
        case .notDetermined: return .notDetermined
        default: return .denied
        }
    }
    func requestAccess() async -> Bool {
        (try? await EKEventStore().requestFullAccessToReminders()) ?? false
    }
    func read() async throws -> RemindersSnapshot {
        guard access() == .allowed else { throw ImportProblemError(problem: .remindersNotAllowed(canAsk: access() == .notDetermined)) }
        let store = EKEventStore()
        let calendars = store.calendars(for: .reminder)
        let lists = calendars.map { RemindersListValue(id: $0.calendarIdentifier, title: $0.title, colorHex: Self.hex($0.cgColor)) }
        let values: [RemindersReminderValue] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: store.predicateForReminders(in: calendars)) { found in
                continuation.resume(returning: (found ?? []).map(Self.value))
            }
        }
        return RemindersSnapshot(lists: lists, reminders: values)
    }
    func markDone(ids: [String]) async throws {
        guard access() == .allowed else { throw ImportProblemError(problem: .remindersNotAllowed(canAsk: false)) }
        let store = EKEventStore()
        let wanted = Set(ids)
        let reminders: [EKReminder] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: store.predicateForReminders(in: nil)) { continuation.resume(returning: ($0 ?? []).filter { wanted.contains($0.calendarItemIdentifier) && !$0.isCompleted }) }
        }
        for reminder in reminders { reminder.isCompleted = true; try store.save(reminder, commit: false) }
        try store.commit()
    }

    private static func hex(_ color: CGColor?) -> String? {
        guard let color, let rgb = NSColor(cgColor: color)?.usingColorSpace(.sRGB) else { return nil }
        return String(format: "#%02X%02X%02X", Int((rgb.redComponent * 255).rounded()), Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
    }
    private static func day(_ components: DateComponents?) -> String? {
        guard let components, let year = components.year, let month = components.month, let day = components.day else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }
    private static func value(_ item: EKReminder) -> RemindersReminderValue {
        var value = RemindersReminderValue(id: item.calendarItemIdentifier, listID: item.calendar.calendarIdentifier, title: item.title ?? "")
        value.notes = item.notes ?? ""
        if let due = item.dueDateComponents, let day = day(due) {
            value.due = ImportDateTime(day: day, time: due.hour.map { String(format: "%02d:%02d", $0, due.minute ?? 0) })
        }
        value.priority = item.priority
        value.isCompleted = item.isCompleted
        value.completionDay = item.completionDate.map(Dates.day)
        value.creationDay = item.creationDate.map(Dates.day)
        value.url = item.url?.absoluteString
        if let rule = item.recurrenceRules?.first { value.recurrence = recurrence(rule) }
        for alarm in item.alarms ?? [] {
            if let place = alarm.structuredLocation, let geo = place.geoLocation {
                value.alarms.append(.location(ImportLocation(title: place.title ?? "Place", latitude: geo.coordinate.latitude, longitude: geo.coordinate.longitude, radius: place.radius, arriving: alarm.proximity != .leave)))
            } else if let date = alarm.absoluteDate {
                let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                if let day = day(parts) { value.alarms.append(.absolute(ImportDateTime(day: day, time: String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)))) }
            } else {
                value.alarms.append(.relative(seconds: alarm.relativeOffset))
            }
        }
        return value
    }
    private static func recurrence(_ rule: EKRecurrenceRule) -> RemindersRecurrenceValue {
        let frequency: RemindersRecurrenceValue.Frequency
        switch rule.frequency { case .daily: frequency = .daily; case .weekly: frequency = .weekly; case .monthly: frequency = .monthly; default: frequency = .yearly }
        var value = RemindersRecurrenceValue(frequency: frequency, interval: max(1, rule.interval))
        value.daysOfWeek = (rule.daysOfTheWeek ?? []).map { RemindersWeekdayValue($0.dayOfTheWeek.rawValue, weekNumber: $0.weekNumber) }
        value.daysOfMonth = (rule.daysOfTheMonth ?? []).map(\.intValue)
        value.monthsOfYear = (rule.monthsOfTheYear ?? []).map(\.intValue)
        value.setPositions = (rule.setPositions ?? []).map(\.intValue)
        if let end = rule.recurrenceEnd {
            value.endDay = end.endDate.map(Dates.day)
            value.occurrenceCount = end.occurrenceCount
        }
        return value
    }
}

// MARK: - Things (Apple Events)

/// Reads the running Things 3 through its AppleScript dictionary. Things has to be open: the reader never launches it.
/// A sandboxed build needs `com.apple.security.temporary-exception.apple-events` for `com.culturedcode.ThingsMac` (see the PR
/// body); without it the system answers "not allowed" and the sheet says so.
struct AppleEventsThingsReader: ThingsReading {
    static let bundleID = "com.culturedcode.ThingsMac"
    private static let fieldSeparator = "\u{1F}", recordSeparator = "\u{1E}", itemSeparator = "\u{1D}"

    func read(includeLogbook: Bool, logbookDays: Int) async throws -> ThingsSnapshot {
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) != nil else { throw ImportProblemError(problem: .thingsNotInstalled) }
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty else { throw ImportProblemError(problem: .thingsNotRunning) }
        let source = Self.script(includeLogbook: includeLogbook, logbookDays: logbookDays)
        let output: String = try await withCheckedThrowingContinuation { continuation in
            // NSAppleScript is single-threaded: compile and run it on one dedicated thread.
            Thread.detachNewThread {
                var failure: NSDictionary?
                let script = NSAppleScript(source: source)
                let result = script?.executeAndReturnError(&failure)
                if let failure {
                    let number = (failure[NSAppleScript.errorNumber] as? Int) ?? 0
                    switch number {
                    case -1743: continuation.resume(throwing: ImportProblemError(problem: .thingsNotAllowed))
                    case -600, -609: continuation.resume(throwing: ImportProblemError(problem: .thingsNotRunning))
                    default: continuation.resume(throwing: ImportProblemError(problem: .unavailable("Things couldn’t be read (\(number)). Open Things and try again.")))
                    }
                } else { continuation.resume(returning: result?.stringValue ?? "") }
            }
        }
        return Self.parse(output)
    }

    private static func script(includeLogbook: Bool, logbookDays: Int) -> String {
        """
        on pad(n)
            return text -2 thru -1 of ("0" & n)
        end pad
        on iso(d)
            if d is missing value then return ""
            return ((year of d) as integer as text) & "-" & pad((month of d) as integer) & "-" & pad(day of d) & " " & pad(hours of d) & ":" & pad(minutes of d)
        end iso
        on optional(v)
            if v is missing value then return ""
            return v as text
        end optional
        set US to (ASCII character 31)
        set RS to (ASCII character 30)
        set GS to (ASCII character 29)
        set out to {}
        set seen to {}
        tell application id "\(bundleID)"
            set todayIDs to {}
            try
                set todayIDs to id of to dos of list "Today"
            end try
            set somedayIDs to {}
            try
                set somedayIDs to id of to dos of list "Someday"
            end try
            repeat with a in areas
                set tagText to ""
                try
                    set tagText to tag names of a
                end try
                set end of out to "A" & US & (id of a) & US & (name of a) & US & tagText
            end repeat
            repeat with p in projects
                set areaID to ""
                try
                    set areaID to id of area of p
                end try
                set end of out to "P" & US & (id of p) & US & (name of p) & US & (notes of p) & US & areaID & US & (tag names of p) & US & (status of p as text) & US & my iso(activation date of p) & US & my iso(due date of p)
            end repeat
            set sources to {"Inbox", "Today", "Upcoming", "Anytime", "Someday"}
            repeat with listName in sources
                try
                    set found to to dos of list (listName as text)
                    my collect(found, todayIDs, somedayIDs, US, GS, out, seen)
                end try
            end repeat
            \(includeLogbook ? """
            try
                set cutoff to (current date) - (\(logbookDays) * days)
                set found to to dos of list "Logbook" whose completion date is greater than cutoff
                my collect(found, todayIDs, somedayIDs, US, GS, out, seen)
            end try
            """ : "")
        end tell
        set AppleScript's text item delimiters to RS
        set joined to out as text
        set AppleScript's text item delimiters to ""
        return joined

        on collect(found, todayIDs, somedayIDs, US, GS, out, seen)
            tell application id "\(bundleID)"
                repeat with t in found
                    set tid to id of t
                    if seen does not contain tid then
                        set end of seen to tid
                        set projectID to ""
                        try
                            set projectID to id of project of t
                        end try
                        set areaID to ""
                        try
                            set areaID to id of area of t
                        end try
                        set checklist to ""
                        try
                            set bits to {}
                            repeat with c in (checklist items of t)
                                set end of bits to (name of c) & "|" & ((status of c as text) is "completed")
                            end repeat
                            set AppleScript's text item delimiters to GS
                            set checklist to bits as text
                            set AppleScript's text item delimiters to ""
                        end try
                        set inToday to "0"
                        if todayIDs contains tid then set inToday to "1"
                        set inSomeday to "0"
                        if somedayIDs contains tid then set inSomeday to "1"
                        set end of out to "T" & US & tid & US & (name of t) & US & (notes of t) & US & (status of t as text) & US & (tag names of t) & US & my iso(activation date of t) & US & my iso(due date of t) & US & my iso(completion date of t) & US & my iso(creation date of t) & US & projectID & US & areaID & US & inToday & US & inSomeday & US & checklist
                    end if
                end repeat
            end tell
        end collect
        """
    }

    static func parse(_ text: String) -> ThingsSnapshot {
        var areas: [ThingsAreaValue] = [], projects: [ThingsProjectValue] = [], todos: [ThingsTodoValue] = []
        func tags(_ value: String) -> [String] { value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        func datePart(_ value: String) -> (day: String?, time: String?) {
            guard value.count >= 16 else { return (nil, nil) }
            let day = String(value.prefix(10)), time = String(value.dropFirst(11).prefix(5))
            return (day, time == "00:00" ? nil : time)
        }
        func status(_ value: String) -> ThingsStatus { value.lowercased().contains("complet") ? .completed : value.lowercased().contains("cancel") ? .canceled : .open }
        for record in text.components(separatedBy: recordSeparator) where !record.isEmpty {
            let cells = record.components(separatedBy: fieldSeparator)
            switch cells.first ?? "" {
            case "A" where cells.count >= 3:
                var area = ThingsAreaValue(id: cells[1], name: cells[2]); area.tags = cells.count > 3 ? tags(cells[3]) : []; areas.append(area)
            case "P" where cells.count >= 9:
                var project = ThingsProjectValue(id: cells[1], name: cells[2]); project.notes = cells[3]; project.areaID = cells[4].isEmpty ? nil : cells[4]
                project.tags = tags(cells[5]); project.status = status(cells[6])
                project.deadline = datePart(cells[8]).day
                if let day = datePart(cells[7]).day { project.when = .date(day) }
                projects.append(project)
            case "T" where cells.count >= 15:
                var todo = ThingsTodoValue(id: cells[1], name: cells[2]); todo.notes = cells[3]; todo.status = status(cells[4]); todo.tags = tags(cells[5])
                let when = datePart(cells[6])
                todo.deadline = datePart(cells[7]).day
                todo.completionDay = datePart(cells[8]).day
                todo.creationDay = datePart(cells[9]).day
                todo.projectID = cells[10].isEmpty ? nil : cells[10]; todo.areaID = cells[11].isEmpty ? nil : cells[11]
                if cells[13] == "1" { todo.when = .someday }
                else if let day = when.day { todo.when = cells[12] == "1" ? .today : .date(day); todo.reminderTime = when.time }
                else if cells[12] == "1" { todo.when = .today }
                if cells.count > 14, !cells[14].isEmpty {
                    todo.checklist = cells[14].components(separatedBy: itemSeparator).compactMap { item in
                        let parts = item.components(separatedBy: "|")
                        guard let name = parts.first, !name.isEmpty else { return nil }
                        return ThingsChecklistItemValue(name: name, completed: parts.last == "true")
                    }
                }
                todos.append(todo)
            default: break
            }
        }
        return ThingsSnapshot(areas: areas, projects: projects, todos: todos)
    }
}

// MARK: - DEBUG fixtures (fictional data)

#if DEBUG
struct FixtureRemindersReader: RemindersReading {
    var failure: String?
    func access() -> RemindersAccess { failure == "denied" ? .denied : failure == "not-asked" ? .notDetermined : .allowed }
    func requestAccess() async -> Bool { failure != "denied" }
    func read() async throws -> RemindersSnapshot {
        if failure == "denied" { throw ImportProblemError(problem: .remindersNotAllowed(canAsk: false)) }
        if failure == "not-asked" { throw ImportProblemError(problem: .remindersNotAllowed(canAsk: true)) }
        let lists = [RemindersListValue(id: "L1", title: "Groceries", colorHex: "#34C759"), RemindersListValue(id: "L2", title: "Chores", colorHex: "#FF9500"), RemindersListValue(id: "L3", title: "Trip to Lisbon", colorHex: "#007AFF")]
        let today = Dates.day(Date())
        func due(_ offset: Int, _ time: String? = nil) -> ImportDateTime {
            let date = Calendar(identifier: .gregorian).date(byAdding: .day, value: offset, to: Date()) ?? Date()
            return ImportDateTime(day: Dates.day(date), time: time)
        }
        _ = today
        var milk = RemindersReminderValue(id: "R1", listID: "L1", title: "Milk and oat drink"); milk.due = due(1, "17:00"); milk.priority = 1; milk.isFlagged = true
        milk.notes = "The 1 L cartons."; milk.url = "https://example.com/shopping"; milk.alarms = [.relative(seconds: -900)]
        var skim = RemindersReminderValue(id: "R2", listID: "L1", title: "Skimmed, not whole"); skim.parentID = "R1"; skim.priority = 5
        var bread = RemindersReminderValue(id: "R3", listID: "L1", title: "Sourdough from the bakery"); bread.due = due(1)
        var eggs = RemindersReminderValue(id: "R4", listID: "L1", title: "Eggs"); eggs.priority = 9
        var vacuum = RemindersReminderValue(id: "R5", listID: "L2", title: "Vacuum the flat"); vacuum.due = due(2)
        var weekly = RemindersRecurrenceValue(frequency: .weekly); weekly.daysOfWeek = [RemindersWeekdayValue(7)]; vacuum.recurrence = weekly
        var bins = RemindersReminderValue(id: "R6", listID: "L2", title: "Put the bins out"); bins.due = due(3)
        var odd = RemindersRecurrenceValue(frequency: .monthly); odd.daysOfWeek = [RemindersWeekdayValue(2), RemindersWeekdayValue(3)]; bins.recurrence = odd
        var filter = RemindersReminderValue(id: "R7", listID: "L2", title: "Change the kettle filter"); filter.due = due(5, "09:00"); filter.priority = 5
        var old = RemindersReminderValue(id: "R8", listID: "L2", title: "Order light bulbs"); old.isCompleted = true
        var pharmacy = RemindersReminderValue(id: "R9", listID: "L2", title: "Collect the prescription"); pharmacy.due = due(1, "10:00")
        pharmacy.alarms = [.location(ImportLocation(title: "Harbour Pharmacy", latitude: 55.6761, longitude: 12.5683, radius: 150, arriving: true))]
        var passports = RemindersReminderValue(id: "R10", listID: "L3", title: "Check passports are valid"); passports.due = due(6); passports.priority = 1
        var hotel = RemindersReminderValue(id: "R11", listID: "L3", title: "Book the hotel"); hotel.due = due(8); hotel.url = "https://example.com/hotels"
        var transfer = RemindersReminderValue(id: "R12", listID: "L3", title: "Airport transfer"); transfer.parentID = "R11"
        var exchange = RemindersReminderValue(id: "R13", listID: "L3", title: "Pack the adapter"); exchange.due = due(9, "18:30"); exchange.alarms = [.absolute(due(9, "08:00"))]
        return RemindersSnapshot(lists: lists, reminders: [milk, skim, bread, eggs, vacuum, bins, filter, old, pharmacy, passports, hotel, transfer, exchange])
    }
    /// The fixture store only counts: no EventKit object exists, so nothing real can change.
    func markDone(ids: [String]) async throws { FixtureRemindersLog.markedDone += ids.count }
}
enum FixtureRemindersLog { nonisolated(unsafe) static var markedDone = 0 }

struct FixtureThingsReader: ThingsReading {
    var failure: String?
    func read(includeLogbook: Bool, logbookDays: Int) async throws -> ThingsSnapshot {
        switch failure {
        case "not-installed": throw ImportProblemError(problem: .thingsNotInstalled)
        case "not-running": throw ImportProblemError(problem: .thingsNotRunning)
        case "not-allowed": throw ImportProblemError(problem: .thingsNotAllowed)
        default: break
        }
        func day(_ offset: Int) -> String { Dates.day(Calendar(identifier: .gregorian).date(byAdding: .day, value: offset, to: Date()) ?? Date()) }
        var home = ThingsAreaValue(id: "A1", name: "Home"); home.tags = ["house"]
        let work = ThingsAreaValue(id: "A2", name: "Work")
        let health = ThingsAreaValue(id: "A3", name: "Health")
        var reno = ThingsProjectValue(id: "P1", name: "Kitchen renovation"); reno.areaID = "A1"; reno.deadline = day(90); reno.notes = "Quotes due before the holidays."
        var launch = ThingsProjectValue(id: "P2", name: "Spring launch"); launch.areaID = "A2"
        var side = ThingsProjectValue(id: "P3", name: "Learn the cello"); side.when = .someday
        var tiles = ThingsTodoValue(id: "T1", name: "Pick the tiles"); tiles.projectID = "P1"; tiles.tags = ["errand", "decide"]; tiles.when = .date(day(4)); tiles.reminderTime = "09:30"; tiles.deadline = day(12)
        tiles.checklist = [ThingsChecklistItemValue(name: "Measure the wall"), ThingsChecklistItemValue(name: "Order three samples", completed: true), ThingsChecklistItemValue(name: "Compare in daylight")]
        var plumber = ThingsTodoValue(id: "T2", name: "Call the plumber"); plumber.projectID = "P1"; plumber.when = .today
        var quote = ThingsTodoValue(id: "T3", name: "Ask for a second quote"); quote.projectID = "P1"; quote.tags = ["decide"]
        var read = ThingsTodoValue(id: "T4", name: "Read the book on small kitchens"); read.areaID = "A1"; read.when = .evening
        var piano = ThingsTodoValue(id: "T5", name: "Look at second-hand cellos"); piano.when = .someday
        var plants = ThingsTodoValue(id: "T6", name: "Water the plants"); plants.areaID = "A1"; plants.repeating = ThingsRepeatValue(text: "Every 2 weeks, after completion")
        var rent = ThingsTodoValue(id: "T7", name: "Pay the storage unit"); rent.areaID = "A2"; rent.repeating = ThingsRepeatValue(text: "Every month", rule: { var rule = ImportRecurrenceRule(frequency: .monthly); rule.monthDays = [1]; return rule }())
        var brief = ThingsTodoValue(id: "T8", name: "Write the launch brief"); brief.projectID = "P2"; brief.when = .today; brief.tags = ["writing"]; brief.deadline = day(6)
        var review = ThingsTodoValue(id: "T9", name: "Send the draft for review"); review.projectID = "P2"; review.when = .date(day(2)); review.tags = ["writing"]
        var checkup = ThingsTodoValue(id: "T10", name: "Book the dentist"); checkup.areaID = "A3"
        var run = ThingsTodoValue(id: "T11", name: "Go for a 5 km run"); run.areaID = "A3"; run.when = .today
        var logged = ThingsTodoValue(id: "T12", name: "Send the invoice"); logged.status = .completed; logged.completionDay = day(-5)
        var logged2 = ThingsTodoValue(id: "T13", name: "Renew the parking permit"); logged2.status = .completed; logged2.completionDay = day(-12); logged2.areaID = "A1"
        var todos = [tiles, plumber, quote, read, piano, plants, rent, brief, review, checkup, run]
        if includeLogbook { todos += [logged, logged2] }
        return ThingsSnapshot(areas: [home, work, health], projects: [reno, launch, side], todos: todos)
    }
}

struct FixtureTickTickReader: TickTickFileReading {
    var failure: String?
    func text(at url: URL?) throws -> String {
        switch failure {
        case "unreadable": throw ImportProblemError(problem: .unreadableFile)
        case "bad-csv": return "\"Date: 2026-11-30+0000\"\n\"Version: 7.1\"\n\"Folder Name\",\"List Name\",\"Status\"\n\"Work\",\"Launch\",\"0\"\n\"A task row that never closes,\"\"oops\n"
        default: return Self.csv
        }
    }
    static let csv = """
    "Date: 2026-11-30+0000"
    "Version: 7.1"
    "Status:
    0 Normal
    1 Completed
    2 Archived"
    "Folder Name","List Name","Title","Kind","Tags","Content","Is Check list","Start Date","Due Date","Reminder","Repeat","Priority","Status","Created Time","Completed Time","Order","Timezone","Is All Day","Is Floating","Column Name","Column Order","View Mode","taskId","parentId"
    "Work","Launch","Write the launch post","TEXT","blog, #writing","First draft, then a read-aloud pass.","N","2026-12-04T08:00:00+0000","2026-12-04T08:00:00+0000","TRIGGER:-PT30M","","5","0","2026-11-01T10:00:00+0000","","1024","Europe/Copenhagen","false","false","Doing","1","list","t1",""
    "Work","Launch","Review the copy","TEXT","","","N","","2026-12-05T23:00:00+0000","","","3","0","2026-11-02T10:00:00+0000","","2048","Europe/Copenhagen","true","false","Doing","1","list","t2","t1"
    "Work","Launch","Book the venue","TEXT","errand","","N","","2026-12-08T23:00:00+0000","","","3","0","2026-11-02T11:00:00+0000","","2560","Europe/Copenhagen","true","false","To do","0","list","t3",""
    "Work","Launch","Press list","TEXT","","","N","","","","","1","0","2026-11-02T12:00:00+0000","","2600","Europe/Copenhagen","true","false","To do","0","list","t4",""
    "Work","Retro","Old retro notes","TEXT","","","N","","","","","0","2","2026-10-01T10:00:00+0000","2026-10-02T10:00:00+0000","3072","Europe/Copenhagen","true","false","","","list","t5",""
    "","Personal","Pack for the trip","CHECKLIST","","▫Passport
    ▪Charger
    ▫Socks","Y","","2026-12-10T00:00:00+0000","","RRULE:FREQ=WEEKLY;INTERVAL=1;BYDAY=MO,WE","1","0","2026-11-03T10:00:00+0000","","4096","Europe/Copenhagen","true","false","","","list","t6",""
    "","Inbox","Call the dentist","TEXT","","","N","","","","","0","0","2026-11-04T10:00:00+0000","","5120","Europe/Copenhagen","true","false","","","list","t7",""
    "","Personal","Water the plants","TEXT","","","N","","2026-12-02T23:00:00+0000","","RRULE:FREQ=DAILY;INTERVAL=3;BYDAY=MO,TU,WE,TH,FR","0","0","2026-11-05T10:00:00+0000","","6144","Europe/Copenhagen","true","false","","","list","t8",""
    "Home","Garden","Order bulbs","TEXT","errand","","N","","2026-12-14T23:00:00+0000","","","0","0","2026-11-06T10:00:00+0000","","7168","Europe/Copenhagen","true","false","","","list","t9",""
    """
}
#endif
