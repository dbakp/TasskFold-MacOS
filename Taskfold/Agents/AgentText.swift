import Foundation
#if canImport(TaskfoldCore)
@testable import TaskfoldCore
#endif

// The text a person copies into another app (Phase 11.7). Taskfold never writes another app's configuration: a sandboxed
// app can't, and a copied line is something the person can read first.

enum AgentSnippet {
    /// `Taskfold.app/Contents/MacOS/taskfold-mcp` of the app that is running now, so the line works for this copy of the app.
    static func helperPath(bundleURL: URL = Bundle.main.bundleURL) -> String {
        #if DEBUG
        // Demo captures must not show the developer's own folders.
        if ProcessInfo.processInfo.arguments.contains("--agents-demo") { return "/Applications/Taskfold.app/Contents/MacOS/taskfold-mcp" }
        #endif
        return bundleURL.appendingPathComponent("Contents/MacOS/taskfold-mcp").path
    }

    /// The heading above the snippet.
    static func heading(_ kind: AgentKind) -> String {
        switch kind {
        case .claudeDesktop: return "Add this to Claude Desktop’s MCP settings"
        case .claudeCode: return "Run this in Terminal"
        case .other: return "Use this command in the app’s MCP settings"
        }
    }

    static func text(kind: AgentKind, code: String, helperPath: String = AgentSnippet.helperPath()) -> String {
        switch kind {
        case .claudeDesktop:
            return "\"taskfold\": { \"command\": \(jsonString(helperPath)), \"args\": [\"--connection\", \"\(code)\"] }"
        case .claudeCode:
            return "claude mcp add taskfold -- \(shellQuoted(helperPath)) --connection \(code)"
        case .other:
            return "\(shellQuoted(helperPath)) --connection \(code)"
        }
    }

    private static func jsonString(_ text: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes]), var array = String(data: data, encoding: .utf8) else { return "\"\(text)\"" }
        array.removeFirst(); array.removeLast()
        return array
    }

    /// Double quotes, as the design shows. A quote, backslash, dollar sign or backtick in the path is escaped so the line stays one command.
    private static func shellQuoted(_ text: String) -> String {
        var escaped = ""
        for character in text {
            if "\"\\$`".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return "\"" + escaped + "\""
    }
}

/// "Used 10:43", "Used yesterday", "Used 28 Nov", "Not used yet".
enum AgentUseText {
    static func lastUsed(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date else { return "Not used yet" }
        if calendar.isDate(date, inSameDayAs: now) { return "Used " + date.formatted(.dateTime.hour().minute()) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Used yesterday" }
        return "Used " + date.formatted(.dateTime.day().month(.abbreviated))
    }
}

// MARK: - Activity log wording

/// The sentence for a log entry. Pure, so the wording is testable. `title` pieces are shown in medium weight.
struct AgentActivityLine: Equatable {
    var glyph: String
    /// Text and whether it is a task title (medium weight).
    var pieces: [(text: String, isTitle: Bool)]

    static func == (lhs: AgentActivityLine, rhs: AgentActivityLine) -> Bool {
        lhs.glyph == rhs.glyph && lhs.pieces.count == rhs.pieces.count && zip(lhs.pieces, rhs.pieces).allSatisfy { $0.text == $1.text && $0.isTitle == $1.isTitle }
    }

    var plain: String { pieces.map(\.text).joined() }

    static func make(_ entry: AgentActivityEntry, projectName: (String) -> String, calendar: Calendar = .current, now: Date = Date()) -> AgentActivityLine {
        let title = entry.taskTitle?.isEmpty == false ? entry.taskTitle! : "a task"
        func day(_ seconds: String?) -> String? {
            guard let seconds, let value = Double(seconds) else { return nil }
            return dayText(Date(timeIntervalSince1970: value), calendar: calendar, now: now)
        }
        switch entry.kind {
        case .read: return AgentActivityLine(glyph: "◌", pieces: [(entry.summary ?? "Read tasks", false)])
        case .completed: return AgentActivityLine(glyph: "✓", pieces: [("Completed ", false), (title, true)])
        case .reopened: return AgentActivityLine(glyph: "↺", pieces: [("Reopened ", false), (title, true)])
        case .added:
            var pieces: [(String, Bool)] = [("Added ", false), (title, true)]
            let project = entry.after[AgentField.project.rawValue].map { $0 == AgentProjectLimit.inboxID ? "Inbox" : projectName($0) } ?? "Inbox"
            pieces.append((" to " + project, false))
            if let due = day(entry.after[AgentField.due.rawValue]) { pieces.append((", due " + due, false)) }
            return AgentActivityLine(glyph: "+", pieces: pieces)
        case .changed:
            let before = entry.before, after = entry.after
            if let old = before[AgentField.title.rawValue], let new = after[AgentField.title.rawValue], before.count == 1 {
                return AgentActivityLine(glyph: "✎", pieces: [("Renamed ", false), (old, true), (" to ", false), (new, true)])
            }
            if let new = after[AgentField.due.rawValue], after.count == 1 {
                let from = day(before[AgentField.due.rawValue])
                let to = new.isEmpty ? nil : day(new)
                switch (from, to) {
                case (let from?, let to?): return AgentActivityLine(glyph: "↦", pieces: [("Moved ", false), (title, true), (" from \(from) to \(to)", false)])
                case (nil, let to?): return AgentActivityLine(glyph: "↦", pieces: [("Set ", false), (title, true), (" to \(to)", false)])
                default: return AgentActivityLine(glyph: "↦", pieces: [("Removed the date from ", false), (title, true)])
                }
            }
            if let new = after[AgentField.priority.rawValue], after.count == 1 {
                return AgentActivityLine(glyph: "✎", pieces: [("Set ", false), (title, true), (" to P\(new)", false)])
            }
            if let new = after[AgentField.project.rawValue], after.count == 1 {
                return AgentActivityLine(glyph: "↦", pieces: [("Moved ", false), (title, true), (" to " + (new == AgentProjectLimit.inboxID ? "Inbox" : projectName(new)), false)])
            }
            if after.count == 1, after[AgentField.notes.rawValue] != nil {
                return AgentActivityLine(glyph: "✎", pieces: [("Edited the notes of ", false), (title, true)])
            }
            let names = [AgentField.title, .notes, .due, .priority, .project].filter { after[$0.rawValue] != nil }.map { field -> String in
                switch field { case .title: return "title"; case .notes: return "notes"; case .due: return "date"; case .priority: return "priority"; case .project: return "project"; case .done: return "status" }
            }
            return AgentActivityLine(glyph: "✎", pieces: [("Changed ", false), (title, true), (names.isEmpty ? "" : " (" + names.joined(separator: ", ") + ")", false)])
        }
    }

    /// “Fri”, “Fri 4 Dec” (next week or later), “today”.
    static func dayText(_ date: Date, calendar: Calendar = .current, now: Date = Date()) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "today" }
        let gap = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 99
        if (1...6).contains(gap) { return date.formatted(.dateTime.weekday(.abbreviated)) }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }
}

/// One session’s header: “Today 10:41–10:43 · 5 changes”.
enum AgentSessionText {
    static func span(_ session: AgentSession, calendar: Calendar = .current, now: Date = Date()) -> String {
        let day: String
        if calendar.isDate(session.start, inSameDayAs: now) { day = "Today" }
        else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(session.start, inSameDayAs: yesterday) { day = "Yesterday" }
        else { day = session.start.formatted(.dateTime.day().month(.abbreviated)) }
        let start = session.start.formatted(.dateTime.hour().minute())
        let end = session.end.formatted(.dateTime.hour().minute())
        let time = start == end ? start : "\(start)–\(end)"
        let count = session.changeCount
        return "\(day) \(time) · " + (count == 0 ? "no changes" : count == 1 ? "1 change" : "\(count) changes")
    }
}

