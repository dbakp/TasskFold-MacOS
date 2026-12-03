import Foundation

// TickTick CSV backup -> Taskfold (Phase 11.8). Pure text in, plan out. The file starts with a few preamble lines
// (date, version, a multi-line status legend); the header row follows, then one row per task or checklist task.
// Unknown columns are ignored and missing ones default, because TickTick changes the column set between versions.

struct TickTickBackupError: Error, Equatable, Sendable {
    /// 1-based line of the first problem.
    var line: Int
    var message: String
}

enum TickTickImport {
    struct Options: Equatable, Sendable {
        var includeCompleted = false
        /// "from-ticktick"; nil turns the marker label off.
        var sourceLabel: String? = ImportSource.ticktick.sourceLabel
        init() {}
    }

    struct CSVRecord: Equatable, Sendable {
        /// 1-based line where the row starts.
        var line: Int
        var cells: [String]
    }

    // MARK: CSV

    /// RFC 4180 reader: quoted fields, doubled quotes, commas and line breaks inside quotes, CRLF or LF, BOM.
    static func parseCSV(_ text: String) throws -> [CSVRecord] {
        var records: [CSVRecord] = [], cells: [String] = [], field = String.UnicodeScalarView()
        var inQuotes = false, justClosed = false, line = 1, recordLine = 1, quoteLine = 1
        var scalars = Array(text.unicodeScalars)[...]
        if scalars.first == "\u{FEFF}" { scalars = scalars.dropFirst() }
        var index = scalars.startIndex
        func endRecord() {
            cells.append(String(field)); field = String.UnicodeScalarView()
            records.append(CSVRecord(line: recordLine, cells: cells)); cells = []
        }
        while index < scalars.endIndex {
            let c = scalars[index]
            if inQuotes {
                if c == "\"" {
                    if index + 1 < scalars.endIndex, scalars[index + 1] == "\"" { field.append("\""); index += 1 }
                    else { inQuotes = false; justClosed = true }
                } else {
                    if c == "\n" { line += 1 }
                    field.append(c)
                }
            } else {
                switch c {
                case "\"":
                    if field.isEmpty && !justClosed { inQuotes = true; quoteLine = line }
                    else { field.append(c) } // a stray quote inside an unquoted field is kept as text
                case ",": cells.append(String(field)); field = String.UnicodeScalarView(); justClosed = false
                case "\r":
                    if index + 1 < scalars.endIndex, scalars[index + 1] == "\n" { index += 1 }
                    endRecord(); justClosed = false; line += 1; recordLine = line
                case "\n": endRecord(); justClosed = false; line += 1; recordLine = line
                default: field.append(c); justClosed = false
                }
            }
            index += 1
        }
        if inQuotes { throw TickTickBackupError(line: quoteLine, message: "A quoted field starting on this line never closes.") }
        if !field.isEmpty || !cells.isEmpty { endRecord() }
        return records
    }

    // MARK: Plan

    /// Throws only when the text isn't a TickTick backup at all.
    static func plan(csv: String, options: Options = Options()) throws -> ImportPlan {
        let records = try parseCSV(csv)
        // Preamble rows have one cell. The first wider row has to be the header.
        guard let headerIndex = records.firstIndex(where: { $0.cells.count > 1 }) else {
            throw TickTickBackupError(line: max(1, (records.last?.line ?? 0)), message: "This isn't a TickTick backup file.")
        }
        let header = records[headerIndex]
        let names = header.cells.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        guard names.contains("title"), names.contains("list name") || names.contains("folder name") else {
            throw TickTickBackupError(line: header.line, message: "This isn't a TickTick backup file.")
        }
        func column(_ choices: String...) -> Int? { choices.lazy.compactMap { names.firstIndex(of: $0) }.first }
        let cFolder = column("folder name"), cList = column("list name"), cTitle = column("title"), cKind = column("kind")
        let cTags = column("tags"), cContent = column("content", "description"), cChecklist = column("is check list", "is checklist")
        let cStart = column("start date"), cDue = column("due date"), cReminder = column("reminder"), cRepeat = column("repeat")
        let cPriority = column("priority"), cStatus = column("status"), cCreated = column("created time"), cCompleted = column("completed time")
        let cZone = column("timezone"), cAllDay = column("is all day"), cFloating = column("is floating"), cColumn = column("column name")
        let cTask = column("taskid"), cParent = column("parentid")

        struct Row { var line: Int; var folder, list, title, kind, tags, content, start, due, reminder, repeating, priority, status, created, completedTime, zone, allDay, floating, column, id, parent: String; var checklist: Bool }
        var rows: [Row] = []
        var builder = ImportPlanBuilder(source: .ticktick, groupingNoun: "folder")
        builder.note("Habits aren't imported. TickTick leaves them out of the backup.")
        for record in records[(headerIndex + 1)...] {
            if record.cells.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { continue }
            func cell(_ i: Int?) -> String { guard let i, i < record.cells.count else { return "" }; return record.cells[i].trimmingCharacters(in: .whitespaces) }
            func raw(_ i: Int?) -> String { guard let i, i < record.cells.count else { return "" }; return record.cells[i] }
            if record.cells.count == 1 {
                builder.warn(nil, "", "Line \(record.line) isn't a task row and was skipped.")
                continue
            }
            let isChecklist = ["y", "yes", "true", "1"].contains(cell(cChecklist).lowercased()) || cell(cKind).uppercased() == "CHECKLIST"
            rows.append(Row(line: record.line, folder: cell(cFolder), list: cell(cList), title: cell(cTitle), kind: cell(cKind).uppercased(), tags: cell(cTags), content: raw(cContent),
                            start: cell(cStart), due: cell(cDue), reminder: cell(cReminder), repeating: cell(cRepeat), priority: cell(cPriority), status: cell(cStatus),
                            created: cell(cCreated), completedTime: cell(cCompleted), zone: cell(cZone), allDay: cell(cAllDay), floating: cell(cFloating), column: cell(cColumn),
                            id: cell(cTask), parent: cell(cParent), checklist: isChecklist))
        }

        // Stable ids: TickTick's taskId, or a hash of what identifies the row when the column is missing.
        func rowID(_ r: Row) -> String { r.id.isEmpty ? ImportText.stableID([r.folder, r.list, r.title, r.created, r.start, r.due, r.column]) : r.id }
        var firstByID: [String: Int] = [:]
        for (i, r) in rows.enumerated() where firstByID[rowID(r)] == nil { firstByID[rowID(r)] = i }
        func depth(_ i: Int) -> Int {
            var d = 0, current = i, seen: Set<Int> = [i]
            while !rows[current].parent.isEmpty, let next = firstByID[rows[current].parent], seen.insert(next).inserted { d += 1; current = next }
            return d
        }
        let order = rows.indices.sorted { (depth($0), $0) < (depth($1), $1) }

        var projectKeys: [String: ImportSourceKey] = [:], sectionKeys: [String: ImportSourceKey] = [:]
        var imported: [String: Int] = [:]
        func isDone(_ r: Row) -> Bool { ["1", "2"].contains(r.status) }
        func project(folder: String, list: String) -> ImportSourceKey? {
            if folder.isEmpty && (list.isEmpty || list.lowercased() == "inbox") { return nil }
            var parent: ImportSourceKey?
            if !folder.isEmpty {
                let id = "folder:" + folder.lowercased()
                parent = projectKeys[id]
                if parent == nil {
                    let key = ImportSourceKey(.ticktick, .project, id)
                    projectKeys[id] = key; parent = key
                    builder.add(ImportProject(key: key, name: folder, parentKey: nil, isGrouping: true, mapping: ImportMapping("Folders", "Projects")))
                }
                if list.isEmpty { return parent }
            }
            let name = list.isEmpty ? folder : list
            let id = "list:" + folder.lowercased() + "/" + name.lowercased()
            if let existing = projectKeys[id] { return existing }
            let key = ImportSourceKey(.ticktick, .project, id)
            projectKeys[id] = key
            builder.add(ImportProject(key: key, name: name, parentKey: parent, mapping: parent == nil ? ImportMapping("Lists", "Projects") : ImportMapping("Lists", "Sub-projects")))
            return key
        }

        for i in order {
            let r = rows[i]
            if isDone(r) && !options.includeCompleted { builder.skipCompleted(); continue }
            let id = rowID(r)
            guard imported[id] == nil else { builder.warn(nil, r.title, "Line \(r.line) repeats an earlier task id and was skipped."); continue }
            if r.title.isEmpty && ImportText.trimmed(r.content).isEmpty { builder.warn(nil, "", "Line \(r.line) has no title and was skipped."); continue }
            let key = ImportSourceKey(.ticktick, .task, id)
            var parentKey: ImportSourceKey?
            if !r.parent.isEmpty {
                if let p = firstByID[r.parent], imported[rowID(rows[p])] != nil { parentKey = ImportSourceKey(.ticktick, .task, rowID(rows[p])) }
                else { builder.warn(key, r.title, "Its parent task isn't in the backup (or was completed), so it is a task of its own.") }
            }
            imported[id] = i
            let title = r.title.isEmpty ? "Untitled" : r.title
            var task = ImportTask(key: key, title: title)
            if let parentKey { task.parentKey = parentKey }
            else {
                task.projectKey = project(folder: r.folder, list: r.list)
                if !r.column.isEmpty, let projectKey = task.projectKey {
                    let sid = projectKey.id + "#" + r.column.lowercased()
                    let section = ImportSourceKey(.ticktick, .section, sid)
                    if sectionKeys[sid] == nil {
                        sectionKeys[sid] = section
                        builder.add(ImportSection(key: section, projectKey: projectKey, name: r.column, mapping: ImportMapping("Kanban columns", "Sections")))
                    }
                    task.sectionKey = section
                }
            }
            task.mappings.append(task.isSubtask ? ImportMapping("Subtasks", "Subtasks") : ImportMapping("Tasks", "Tasks"))
            task.priority = priority(r.priority)
            if task.priority != 4 { task.mappings.append(ImportMapping("Priority", "P1\u{2013}P3")) }
            var items: [(title: String, done: Bool)] = []
            if r.checklist { items = checklistItems(r.content) } else { task.notes = ImportText.trimmed(r.content) }
            if r.checklist && items.isEmpty { task.notes = ImportText.trimmed(r.content) }
            var labels: [String] = []
            for tag in r.tags.split(whereSeparator: { $0 == "," || $0 == "\n" }) {
                var name = tag.trimmingCharacters(in: .whitespaces)
                if name.hasPrefix("#") { name.removeFirst() }
                if let l = builder.label(name, mapping: ImportMapping("Tags", "Labels")) { labels.append(l) }
            }
            if let marker = options.sourceLabel, let l = builder.label(marker, mapping: nil) { labels.append(l) }
            task.labels = ImportText.unique(labels)
            // Dates: the due date wins; a start date alone stands in for it.
            let allDay = ["true", "y", "yes", "1"].contains(r.allDay.lowercased())
            let floating = ["true", "y", "yes", "1"].contains(r.floating.lowercased())
            let due = parseDate(r.due, zone: r.zone, floating: floating, allDay: allDay), start = parseDate(r.start, zone: r.zone, floating: floating, allDay: allDay)
            if !r.due.isEmpty, due == nil { builder.warn(key, title, "Its due date can't be read and was left out.") }
            if let when = due ?? start {
                task.dueDate = when.day; task.dueTime = allDay ? nil : when.time
                task.mappings.append(ImportMapping("Due dates", "Due dates"))
                if due != nil, let start, start.day != when.day { builder.warn(key, title, "Its start date (\(start.day)) isn't kept; the due date is.") }
            }
            if !r.reminder.isEmpty {
                let minutes = r.reminder.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" }).compactMap { reminderMinutes(String($0)) }
                if minutes.isEmpty { builder.warn(key, title, "Its reminder (\(r.reminder)) can't be read and was left out.") }
                else if task.dueDate == nil { builder.warn(key, title, "It has a reminder but no date, so the reminder was left out.") }
                else { task.reminders = minutes.map { .before(minutes: $0) }; task.mappings.append(ImportMapping("Reminders", "Reminders")) }
            }
            task.createdAt = ImportText.validDay(parseDate(r.created, zone: r.zone, floating: false, allDay: true)?.day)
            if !r.repeating.isEmpty { builder.applyRecurrence(parseRepeat(r.repeating, due: task.dueDate), text: r.repeating, to: &task) }
            if isDone(r) { task.completed = true; task.completedAt = parseDate(r.completedTime, zone: r.zone, floating: false, allDay: true)?.day }
            builder.add(task)
            for (n, item) in items.enumerated() {
                var child = ImportTask(key: ImportSourceKey(.ticktick, .task, id + "#\(n)"), title: item.title, parentKey: key)
                child.completed = item.done
                child.mappings = [ImportMapping("Checklist items", "Subtasks")]
                builder.add(child)
            }
        }
        return builder.build()
    }

    // MARK: Fields

    /// 0 none, 1 low, 3 medium, 5 high -> P4, P3, P2, P1.
    static func priority(_ value: String) -> Int {
        switch Int(value.trimmingCharacters(in: .whitespaces)) ?? 0 {
        case 5...: return 1
        case 3, 4: return 2
        case 1, 2: return 3
        default: return 4
        }
    }

    /// Checklist tasks keep their items as lines: "\u{25AB}" open, "\u{25AA}" done (older exports use "- [ ]").
    static func checklistItems(_ content: String) -> [(title: String, done: Bool)] {
        var result: [(String, Bool)] = []
        for line in content.split(whereSeparator: \.isNewline) {
            var text = line.trimmingCharacters(in: .whitespaces), done = false
            for marker in ["\u{25AA}", "\u{2611}", "\u{2705}", "- [x]", "- [X]", "* [x]"] where text.hasPrefix(marker) { done = true; text = String(text.dropFirst(marker.count)); break }
            if !done { for marker in ["\u{25AB}", "\u{2610}", "- [ ]", "* [ ]", "- ", "* "] where text.hasPrefix(marker) { text = String(text.dropFirst(marker.count)); break } }
            text = text.trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { result.append((text, done)) }
        }
        return result
    }

    /// "2024-03-05T09:00:00+0000" read in the row's own zone, so an all-day task keeps the day the user picked.
    static func parseDate(_ text: String, zone: String, floating: Bool, allDay: Bool) -> ImportDateTime? {
        let value = text.trimmingCharacters(in: .whitespaces)
        guard value.count >= 10, let day = ImportText.validDay(value) else { return nil }
        guard value.count >= 16 else { return ImportDateTime(day: day) }
        let clock = String(value.dropFirst(11).prefix(5))
        let literal = ImportDateTime(day: day, time: ImportText.validTime(clock))
        if floating { return literal }
        // Offset suffix after the seconds: Z, +0000, +00:00, optionally after fractional seconds.
        let tail = value.dropFirst(16).drop(while: { $0 == ":" || $0 == "." || $0.isNumber })
        var seconds = 0
        if tail.first == "+" || tail.first == "-" {
            let digits = tail.dropFirst().filter(\.isNumber)
            guard digits.count == 4, let h = Int(digits.prefix(2)), let m = Int(digits.suffix(2)) else { return literal }
            seconds = (h * 3600 + m * 60) * (tail.first == "-" ? -1 : 1)
        } else if tail.first != "Z" { return literal }
        guard let source = TimeZone(secondsFromGMT: seconds), let target = TimeZone(identifier: zone) ?? Optional(source) else { return literal }
        var utc = Calendar(identifier: .gregorian); utc.timeZone = source
        let parts = day.split(separator: "-").compactMap { Int($0) }, time = clock.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 3, time.count == 2, let instant = utc.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: time[0], minute: time[1])) else { return literal }
        var local = Calendar(identifier: .gregorian); local.timeZone = target
        let c = local.dateComponents([.year, .month, .day, .hour, .minute], from: instant)
        return ImportDateTime(day: String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0), time: String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0))
    }

    /// "TRIGGER:-PT30M", "TRIGGER:PT0S", "-P1D", "TRIGGER:-P1DT9H". Minutes before the due time.
    static func reminderMinutes(_ text: String) -> Int? {
        var value = text.trimmingCharacters(in: .whitespaces).uppercased()
        if value.hasPrefix("TRIGGER:") { value = String(value.dropFirst(8)) }
        if value.hasPrefix("TRIGGER;") , let colon = value.firstIndex(of: ":") { value = String(value[value.index(after: colon)...]) }
        var negative = false
        if value.hasPrefix("-") { negative = true; value.removeFirst() } else if value.hasPrefix("+") { value.removeFirst() }
        guard value.hasPrefix("P") else { return nil }
        value.removeFirst()
        var total = 0, number = "", inTime = false, any = false
        for ch in value {
            if ch == "T" { inTime = true; continue }
            if ch.isNumber { number.append(ch); continue }
            guard let n = Int(number) else { return nil }
            number = ""; any = true
            switch (ch, inTime) {
            case ("W", false): total += n * 7 * 1440
            case ("D", false): total += n * 1440
            case ("H", true): total += n * 60
            case ("M", true): total += n
            case ("S", true): total += n / 60
            default: return nil
            }
        }
        guard any, number.isEmpty else { return nil }
        // A trigger after the due time (positive) can't be a "before" reminder.
        return negative || total == 0 ? total : nil
    }

    // MARK: Repeat

    /// TickTick writes RFC 5545 rules, sometimes prefixed "RRULE:" or "ERULE:" and sometimes carrying extra keys.
    static func parseRepeat(_ text: String, due: String?) -> ImportRecurrenceRule? {
        var body = text.trimmingCharacters(in: .whitespaces)
        for prefix in ["RRULE:", "ERULE:"] where body.uppercased().hasPrefix(prefix) { body = String(body.dropFirst(prefix.count)) }
        var fields: [String: String] = [:]
        for part in body.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2 { fields[pair[0].uppercased()] = pair[1] }
        }
        guard let freq = fields["FREQ"], let frequency = ["DAILY": ImportRecurrenceRule.Frequency.daily, "WEEKLY": .weekly, "MONTHLY": .monthly, "YEARLY": .yearly][freq.uppercased()] else { return nil }
        // Keys that change the meaning in ways Taskfold has no field for (skip holidays, from-completion variants, minutely).
        if fields.keys.contains(where: { $0.hasPrefix("TT_") || $0 == "BYHOUR" || $0 == "BYMINUTE" || $0 == "BYWEEKNO" || $0 == "BYYEARDAY" }) { return nil }
        var rule = ImportRecurrenceRule(frequency: frequency)
        if let interval = fields["INTERVAL"] { guard let n = Int(interval) else { return nil }; rule.interval = n }
        let codes = ["SU": 0, "MO": 1, "TU": 2, "WE": 3, "TH": 4, "FR": 5, "SA": 6]
        if let by = fields["BYDAY"] {
            for token in by.split(separator: ",") {
                let t = token.uppercased(), code = String(t.suffix(2)), ordinal = String(t.dropLast(2))
                guard let weekday = codes[code] else { return nil }
                rule.weekdays.append(ImportWeekday(weekday, ordinal: ordinal.isEmpty ? nil : Int(ordinal)))
                if !ordinal.isEmpty && Int(ordinal) == nil { return nil }
            }
        }
        if let by = fields["BYMONTHDAY"] { let days = by.split(separator: ",").compactMap { Int($0) }; guard days.count == by.split(separator: ",").count else { return nil }; rule.monthDays = days }
        if let by = fields["BYMONTH"] { let months = by.split(separator: ",").compactMap { Int($0) }; guard months.count == by.split(separator: ",").count else { return nil }; rule.months = months }
        if let pos = fields["BYSETPOS"] { guard let n = Int(pos) else { return nil }; rule.setPosition = n }
        if let count = fields["COUNT"] { guard let n = Int(count) else { return nil }; rule.count = n }
        if let until = fields["UNTIL"] {
            let digits = until.prefix(8)
            guard digits.count == 8, digits.allSatisfy(\.isNumber) else { return nil }
            rule.endDay = "\(digits.prefix(4))-\(digits.dropFirst(4).prefix(2))-\(digits.suffix(2))"
        }
        rule.anchorDay = due
        return rule
    }
}
