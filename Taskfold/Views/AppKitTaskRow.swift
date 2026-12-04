import SwiftUI
import AppKit

/// Which engine draws the task list. AppKit draws the task rows (`AppKitTaskList`) unless `mac.taskListEngine` holds
/// another value: `defaults write com.dbakp.taskfold.mac mac.taskListEngine list` brings back the SwiftUI List.
enum TaskListEngine {
    static let key = "mac.taskListEngine"
    static let appkit = "appkit"
    static let list = "list"
    static var usesAppKit: Bool { (UserDefaults.standard.string(forKey: key) ?? appkit) == appkit }
}

/// What a row needs besides its task: the stores, the list it sits in and the actions it can start.
@MainActor final class AppKitRowContext {
    let store: Store
    let workspace: Workspace
    var scope: TaskScope
    var compactDate: Bool
    var flight: FoldFlight?
    var somedayMuted: Set<String>
    var swipe: MacRowSwipeController?
    var reduceMotion = false
    /// At accessibility text sizes a row shows its whole note, as `TaskRowView` does.
    var fullNotes = false
    /// A row gesture (swipe button, VoiceOver action) for a task; nil when the task cannot take one now.
    var gesture: (Record) -> ((RowGestureCommand) -> Void)? = { _ in nil }
    init(store: Store, workspace: Workspace, scope: TaskScope, compactDate: Bool) {
        self.store = store; self.workspace = workspace; self.scope = scope; self.compactDate = compactDate; somedayMuted = []
    }
    var compact: Bool { (UserDefaults.standard.string(forKey: "mac.taskDensity") ?? DS.Size.densityDefault) == "compact" }
}

// MARK: - Colours and fonts

/// The row's colours as AppKit colours that follow light and dark (the same values as `DS.Palette`).
@MainActor enum AKPalette {
    static func brand(_ pair: BrandPair, _ opacity: Double = 1, dark darkOpacity: Double? = nil) -> NSColor {
        NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = pair.value(dark: dark)
            return NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: dark ? (darkOpacity ?? opacity) : opacity)
        }
    }
    static let primary = brand(Brand.ink)
    static let secondary = brand(Brand.secondary)
    static let tertiary = brand(Brand.ink, 0.4, dark: 0.45)
    static let overdue = brand(Brand.crimson)
    static let selectedSecondary = brand(Brand.ink, 0.9)
    static let hover = brand(Brand.ink, 0.05, dark: 0.06)
    static let p1Fill = brand(Brand.crimson, 0.1, dark: 0.16)
    static let p2Ring = brand(Brand.crimson, 0.55, dark: 0.6)
    static let quietRing = brand(Brand.ink, 0.35, dark: 0.4)
    static func priority(_ value: Int) -> NSColor { NSColor(Color.priority(value)) }
    static func hue(_ hue: ProjectHue) -> NSColor { brand(hue.pair) }
    static var accent: NSColor { NSColor(Color.taskfold) }
}

@MainActor enum AKFont {
    static let title = NSFont.preferredFont(forTextStyle: .body)
    static let heading = NSFont.systemFont(ofSize: title.pointSize, weight: .semibold)
    static let note = NSFont.preferredFont(forTextStyle: .subheadline)
    static let meta = NSFont.monospacedDigitSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .regular)
    static let chevron = NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .medium)
    private static let measurer = NSLayoutManager()
    private static var lineHeights: [NSFont: (height: CGFloat, baseline: CGFloat)] = [:]
    /// The height of one line and the baseline's distance from its top, as AppKit's text system lays them out.
    static func line(_ font: NSFont) -> (height: CGFloat, baseline: CGFloat) {
        if let known = lineHeights[font] { return known }
        let value = (measurer.defaultLineHeight(for: font), measurer.defaultBaselineOffset(for: font))
        lineHeights[font] = value
        return value
    }
}

@MainActor enum AKSymbol {
    private static var cache: [String: NSImage] = [:]
    static func image(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular) -> NSImage? {
        let key = "\(name)|\(size)|\(weight.rawValue)"
        if let image = cache[key] { return image }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: weight))
        cache[key] = image
        return image
    }
    /// Draws a template symbol in `color`.
    static func draw(_ image: NSImage, in rect: NSRect, color: NSColor) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.beginTransparencyLayer(in: rect.insetBy(dx: -1, dy: -1), auxiliaryInfo: nil)
        image.draw(in: rect)
        color.set()
        rect.fill(using: .sourceAtop)
        context.endTransparencyLayer()
        context.restoreGState()
    }
}

// MARK: - Row content

/// Everything a row shows, read once from the store and workspace. Width-independent; `AppKitRowLayout` places it.
@MainActor struct AppKitRowContent {
    struct Meta {
        var icon: NSImage?
        var text: NSAttributedString?
        var pip: NSColor?
        var accessibilityLabel: String?
        var identifier: String?
        var help: String?
        var isDate = false
    }
    var id: String
    var task: Record
    var title: NSAttributedString
    var titleLinks: Linkify.Reading?
    var labels: NSAttributedString?
    var meta: [Meta] = []
    var note: NSAttributedString?
    var noteLinks: Linkify.Reading?
    /// The note shows in full (accessibility text sizes) rather than on one line.
    var fullNote = false
    var parentLine: NSAttributedString?
    var parentLineID: String?
    var indent: CGFloat = 0
    var disclosure: Bool? = nil
    var reservesDisclosure = false
    var mayComplete = true
    var heading = false
    var checked = false
    var priority = 4
    var doneColor: NSColor = AKPalette.overdue
    var dot: NSColor?
    var dotHelp = ""
    var reservesDot = false
    var assigned = false
    var muted = false
    var lingering = false
    /// The last part of the exit (Phase 11.15): the row folds up along its top edge, or fades with Reduce Motion.
    var folding = false
    var highlighted = false
    var todayRow = false
    var summary = ""
    var autoFetch = false
    var dateText: String?

    init(task: Record, context: AppKitRowContext, fullNote full: (text: String, reading: Linkify.Reading)? = nil) {
        let store = context.store, workspace = context.workspace
        id = task.id; self.task = task
        let planning = TaskRowPlanningRead(task: task, compactDate: context.compactDate)
        let kind = TaskKind(task)
        heading = kind == .heading
        mayComplete = TaskKind.mayComplete(task)
        let lingeringDone = workspace.isLingering(task.id)
        checked = task.completed || lingeringDone
        lingering = workspace.lingering[task.id] != nil
        folding = workspace.folding.contains(task.id)
        priority = task.priority
        let project = store.record("projects", id: task.string("project_id"))
        doneColor = AKPalette.hue(DS.Palette.project(project))
        autoFetch = store.mayAutoFetchLinkTitles(task)
        // Indent, disclosure and the project dot, as `TaskRowView` lays them out for a list row.
        let steps = workspace.rowIndent(task)
        if !workspace.hierarchyFilter && (workspace.nestedRowsList || !workspace.independentWorkRow(task)) && steps > 0 { indent = CGFloat(min(steps, 5)) * 24 - 10 }
        if workspace.canExpandTask(task) { disclosure = workspace.expandedTasks.contains(task.id) }
        else if workspace.nestedListReservesDisclosure { reservesDisclosure = true }
        let mixes: Bool = { switch context.scope { case .project, .inbox: return false; default: return true } }()
        if mixes {
            if let project { dot = AKPalette.hue(DS.Palette.project(project)); dotHelp = project.name }
            reservesDot = true
        }
        todayRow = context.scope == .today
        assigned = !task.string("assigned_to").isEmpty
        muted = context.somedayMuted.contains(task.id) && !task.completed && task.string("due_date").isEmpty
        highlighted = store.remoteHighlightIDs.contains(task.id)

        // Title.
        let titleText = task.title.isEmpty ? "Untitled task" : task.title
        let titleColor = lingeringDone ? AKPalette.tertiary : checked ? AKPalette.secondary : AKPalette.primary
        let reading = Linkify.reading(task.title)
        if reading.matches.isEmpty {
            var attributes: [NSAttributedString.Key: Any] = [.font: heading ? AKFont.heading : AKFont.title, .foregroundColor: titleColor]
            if checked { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue; attributes[.strikethroughColor] = NSColor.secondaryLabelColor }
            title = NSAttributedString(string: titleText, attributes: attributes)
        } else {
            titleLinks = reading
            title = LinkText.attributed(task.title, font: heading ? AKFont.heading : AKFont.title, color: checked ? .secondaryLabelColor : .labelColor,
                                        linkColor: AKPalette.accent, strikethrough: checked, preparedLinks: reading, autoFetchTitles: autoFetch)
        }
        // Labels: quiet "#deep work" after the title.
        let labelNames = task["labels"].list.map(\.text).filter { !$0.isEmpty }.map { store.record("labels", id: $0)?.name ?? $0 }
        if !labelNames.isEmpty {
            let text = labelNames.prefix(2).map { "#" + $0 }.joined(separator: " ") + (labelNames.count > 2 ? " +\(labelNames.count - 2)" : "")
            labels = NSAttributedString(string: text, attributes: [.font: AKFont.title, .foregroundColor: AKPalette.secondary])
        }
        // Metadata, date last.
        func text(_ value: String, _ color: NSColor = AKPalette.secondary, font: NSFont = AKFont.meta) -> NSAttributedString {
            NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: color])
        }
        let size = AKFont.meta.pointSize
        if let deadline = planning.deadline {
            let label = deadline.formatted(.dateTime.day().month(.abbreviated))
            let color = planning.deadlineOverdue ? AKPalette.overdue : AKPalette.secondary
            meta.append(Meta(icon: AKSymbol.image("flag.checkered", size: size), text: text(label, color), accessibilityLabel: "Deadline " + label, identifier: "deadline-" + task.id))
        }
        if task["is_recurring"].flag { meta.append(Meta(icon: AKSymbol.image("repeat", size: size), accessibilityLabel: "Repeats")) }
        let marker = store.dependencyIndicator(for: task)
        if let marker { meta.append(Meta(icon: AKSymbol.image(marker.symbol, size: size), accessibilityLabel: marker.label, identifier: "dependency-" + task.id, help: marker.label)) }
        let progress = store.childProgress(of: task.id)
        if progress.total > 0 {
            meta.append(Meta(icon: AKSymbol.image("list.bullet", size: size), text: text("\(progress.completed)/\(progress.total)"),
                             accessibilityLabel: "\(progress.completed) of \(progress.total) subtasks completed", identifier: "childSummary-" + task.id))
        }
        let comments = task["comments"].list.count
        if comments > 0 { meta.append(Meta(icon: AKSymbol.image("bubble.left", size: size), text: text("\(comments)"), accessibilityLabel: comments == 1 ? "1 comment" : "\(comments) comments")) }
        if mayComplete, let minutes = task.durationMinutes {
            if todayRow {
                let hue = DS.Palette.project(project)
                meta.append(Meta(text: text(DayPlan.duration(minutes), font: AKFont.meta),
                                 pip: AKPalette.brand(hue.pair, task.completed ? 1 : DS.Size.estimatePipOpenOpacity, dark: task.completed ? 1 : DS.Size.estimatePipOpenOpacity),
                                 accessibilityLabel: DayPlan.spoken(minutes) + " estimated", identifier: "duration-" + task.id))
            } else {
                meta.append(Meta(icon: AKSymbol.image("hourglass", size: size), text: text("\(minutes) min"), accessibilityLabel: "\(minutes) min", identifier: "duration-" + task.id))
            }
        }
        let attachments = task["attachments"].list.count
        if attachments > 0 { meta.append(Meta(icon: AKSymbol.image("paperclip", size: size), accessibilityLabel: attachments == 1 ? "1 attachment" : "\(attachments) attachments")) }
        // An agent wrote this task in the last day (Phase 11.7): a 10 pt plug and its short name in tertiary ink.
        if let agent = AgentRuntime.shared.attribution(for: task.id) {
            meta.append(Meta(icon: AKSymbol.image("powerplug", size: 10), text: text(agent.shortName, AKPalette.tertiary),
                             accessibilityLabel: "Added by " + agent.shortName, identifier: "agentAttribution-" + task.id))
        }
        if let date = Self.dateText(planning, task: task, compact: context.compactDate) {
            dateText = date
            meta.append(Meta(text: text(date, planning.overdue && Self.role(planning, task: task) == .overdue ? AKPalette.overdue : AKPalette.secondary),
                             accessibilityLabel: date, identifier: "date-" + task.id, help: "Change date", isDate: true))
        }
        // Note and parent lines.
        let preview = full?.text ?? store.taskNotePreview(task)
        fullNote = full != nil
        if !preview.isEmpty {
            let noteReading = full?.reading ?? Linkify.reading(preview)
            if noteReading.matches.isEmpty {
                note = NSAttributedString(string: full != nil ? preview : Self.oneLine(preview), attributes: [.font: AKFont.note, .foregroundColor: AKPalette.secondary])
            } else {
                noteLinks = noteReading
                note = LinkText.attributed(preview, font: AKFont.note, color: .secondaryLabelColor, linkColor: AKPalette.accent, strikethrough: false, preparedLinks: noteReading, autoFetchTitles: autoFetch)
            }
        }
        var parentSummary: String?
        if !workspace.nestedRowsList {
            let trail = store.breadcrumb(of: task.id)
            if !trail.isEmpty {
                let flat: Bool
                switch context.scope { case .label, .saved, .all, .completed: flat = true; default: flat = !workspace.search.isEmpty }
                let line = "↳ " + (flat ? trail.map { $0.title.isEmpty ? "Untitled task" : $0.title }.joined(separator: " › ") : (trail.last?.title ?? ""))
                parentLine = text(line); parentLineID = "parentLine-" + task.id
                parentSummary = String(line.dropFirst(2))
            }
        }
        // A nested list shows a child under its parent, so it needs neither the indent opt-out nor a parent line.
        if parentLine == nil, !workspace.nestedRowsList, workspace.section == .assigned || workspace.hierarchyPresentation, let parent = workspace.parentTitle(task.id) {
            parentLine = text(parent)
        }
        // VoiceOver: title, priority, date, project, labels, then note or subtask state.
        var parts = [task.title]
        if heading { parts.append("heading, stays open") }
        if kind == .unsupported { parts.append("task type unavailable") }
        if checked { parts.append("completed") }
        if task.priority < 4 { parts.append("priority \(task.priority)") }
        if let due = planning.day { parts.append(planning.overdue ? "overdue since \(due.formatted(date: .abbreviated, time: .omitted))" : "due \(due.formatted(date: .abbreviated, time: .omitted))" + (planning.clock.isEmpty ? "" : " at " + TaskRowView.timeText(planning.clock))) }
        if let project { parts.append("in \(project.name)") }
        if let marker { parts.append(marker.label) }
        if !labelNames.isEmpty { parts.append("labels " + labelNames.joined(separator: ", ")) }
        if progress.total > 0 { parts.append("\(progress.completed) of \(progress.total) subtasks done") } else if !preview.isEmpty { parts.append("has note") }
        if !workspace.nestedRowsList, workspace.hierarchyPresentation, let parent = workspace.parentTitle(task.id) { parts.append("Subtask of " + parent) }
        else if let parentSummary { parts.append("Subtask of " + parentSummary) }
        summary = parts.joined(separator: ", ")
    }

    /// Only what decides the height of a row whose title fits on one line: the title font, the note and parent lines.
    init(light task: Record, context: AppKitRowContext) {
        let store = context.store, workspace = context.workspace
        id = task.id; self.task = task
        heading = TaskKind(task) == .heading
        mayComplete = TaskKind.mayComplete(task)
        title = NSAttributedString(string: task.title, attributes: [.font: heading ? AKFont.heading : AKFont.title])
        if !store.taskNotePreview(task).isEmpty { note = NSAttributedString(string: " ") }
        if !workspace.nestedRowsList, !store.breadcrumb(of: task.id).isEmpty { parentLine = NSAttributedString(string: " ") }
        else if !workspace.nestedRowsList, workspace.section == .assigned || workspace.hierarchyPresentation, workspace.parentTitle(task.id) != nil { parentLine = NSAttributedString(string: " ") }
        // A symbol in the metadata makes a taller row half a point taller still.
        if note != nil || parentLine != nil {
            let symbol = !task.string("deadline_date").isEmpty || task["is_recurring"].flag || !task["comments"].list.isEmpty || !task["attachments"].list.isEmpty
                || (mayComplete && task.durationMinutes != nil && context.scope != .today) || store.childProgress(of: task.id).total > 0 || store.dependencyIndicator(for: task) != nil
                || AgentRuntime.shared.attribution(for: task.id) != nil
            if symbol { meta = [Meta(icon: NSImage())] }
        }
    }

    private static func oneLine(_ text: String) -> String {
        guard let index = text.firstIndex(where: \.isNewline) else { return text }
        return String(text[..<index])
    }
    enum DateRole { case overdue, today, tomorrow, thisWeek, later }
    static func role(_ planning: TaskRowPlanningRead, task: Record) -> DateRole {
        guard let day = planning.day else { return .later }
        if planning.overdue { return .overdue }
        if task.completed { return .later }
        let calendar = Calendar.current
        let gap = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: day)).day ?? 0
        switch gap { case 0: return .today; case 1: return .tomorrow; case 2...6: return .thisWeek; default: return .later }
    }
    /// The same text as `TaskRowView.dateText`.
    static func dateText(_ planning: TaskRowPlanningRead, task: Record, compact: Bool) -> String? {
        guard planning.showsDate, let due = planning.day else { return nil }
        let time = planning.clock.isEmpty ? "" : TaskRowView.timeText(planning.clock)
        let zone = planning.zone.isEmpty || time.isEmpty ? "" : " " + planning.zone
        let day: String
        if compact && !planning.overdue { day = "" }
        else {
            switch role(planning, task: task) {
            case .today: day = "Today"
            case .tomorrow: day = "Tomorrow"
            case .thisWeek: day = due.formatted(.dateTime.weekday(.wide))
            case .overdue, .later: day = due.formatted(.dateTime.day().month(.abbreviated))
            }
        }
        let text = [day, time + zone].filter { !$0.isEmpty }.joined(separator: " ")
        return text.isEmpty ? nil : text
    }
}

// MARK: - Layout

/// Where everything in a row goes, for one width. Mirrors `TaskRowView`'s list-row stacks: a first-baseline HStack
/// (indent, disclosure, check, project dot, text column, assignee) with 8 pt spacing, 4 pt horizontal padding inside
/// the list's 8 pt insets, 4 pt (compact) or 6 pt vertical padding and a 32 pt minimum height.
@MainActor struct AppKitRowLayout {
    struct Placed { var rect: NSRect; var index: Int }
    var height: CGFloat = 32
    var disclosure: NSRect?
    var check: NSRect?
    var icon: NSRect?
    var dot: NSRect?
    var title: NSRect = .zero
    var titleLines = 1
    var labels: NSRect?
    var meta: [(icon: NSRect?, text: NSRect?, pip: NSRect?, frame: NSRect)] = []
    var note: NSRect?
    var parent: NSRect?
    var assignee: NSRect?
    var content: NSRect = .zero

    static let inset: CGFloat = DS.Space.s
    static let padding: CGFloat = DS.Space.xs
    static let gap: CGFloat = DS.Space.s
    /// Between a metadata symbol and its text, as a SwiftUI `Label` spaces them at this size.
    static let labelGap: CGFloat = 7
    static let pipGap: CGFloat = 6
    static let noteHeight: CGFloat = 13.55
    static let parentHeight: CGFloat = 12.6

    init() {}
    /// Rounds a text width up to the next pixel on a 2x display, as SwiftUI lays text out.
    static func pixel(_ width: CGFloat) -> CGFloat { (width * 2).rounded(.up) / 2 }
    /// The row height only; skips placing anything when the title cannot wrap.
    static func height(_ content: AppKitRowContent, width: CGFloat, compact: Bool, assigneeWidth: CGFloat) -> CGFloat {
        AppKitRowLayout(content, width: width, compact: compact, assigneeWidth: assigneeWidth).height
    }

    init(_ c: AppKitRowContent, width: CGFloat, compact: Bool, assigneeWidth: CGFloat) {
        let titleLine = AKFont.line(c.heading ? AKFont.heading : AKFont.title)
        let noteLine = AKFont.line(AKFont.note), metaLine = AKFont.line(AKFont.meta)
        let baseline = titleLine.baseline
        // Horizontal pass, in the text column's own coordinates (y relative to the column top).
        var x = Self.inset + Self.padding
        let right = width - Self.inset - Self.padding
        if c.indent > 0 { x += c.indent + Self.gap }
        // The disclosure sits on the title's line without growing the row (its glyph is centred a little below the x-height).
        if c.disclosure != nil { disclosure = NSRect(x: x + 0.5, y: baseline - 14, width: DS.Space.l, height: 20); x += DS.Space.l + Self.gap }
        else if c.reservesDisclosure { x += DS.Space.l + Self.gap }
        if c.mayComplete {
            check = NSRect(x: x, y: baseline - 5 - (DS.Size.checkbox + DS.Space.xs) / 2, width: DS.Space.xxxl, height: DS.Size.checkbox + DS.Space.xs)
            x += DS.Space.xxxl + Self.gap
        } else {
            icon = NSRect(x: x, y: baseline - 4 - DS.Space.xxl / 2, width: DS.Space.xxl, height: DS.Space.xxl)
            x += DS.Space.xxl + Self.gap
        }
        if c.dot != nil { dot = NSRect(x: x, y: baseline - 4 - 3.5, width: 7, height: 7) }
        if c.reservesDot { x += 7 + Self.gap }
        var columnRight = right
        if assigneeWidth > 0 { assignee = NSRect(x: right - assigneeWidth, y: baseline - 15, width: assigneeWidth, height: 20); columnRight = right - assigneeWidth - Self.gap }
        let column = max(40, columnRight - x)

        // Metadata, right-aligned on the title's baseline.
        var metaWidth: CGFloat = 0
        var metaItems: [(icon: CGSize?, text: CGSize?, pip: Bool)] = []
        for item in c.meta {
            let icon = item.icon?.size
            let text = item.text.map { CGSize(width: Self.pixel($0.size().width), height: metaLine.height) }
            var w: CGFloat = 0
            if let icon { w += ceil(icon.width) }
            if let text { w += (icon == nil ? 0 : Self.labelGap) + text.width }
            if item.pip != nil { w += Self.pipGap + DS.Size.estimatePip.width }
            metaItems.append((icon, text, item.pip != nil))
            metaWidth += w
        }
        if !metaItems.isEmpty { metaWidth += CGFloat(metaItems.count - 1) * Self.gap }
        // title [8] labels [8] spacer(>=8) [8] metadata
        let tail: CGFloat = metaItems.isEmpty ? Self.gap * 2 : Self.gap * 3 + metaWidth
        let titleRoom = max(20, column - tail - (c.labels == nil ? 0 : Self.gap))
        let font = c.heading ? AKFont.heading : AKFont.title
        let ideal = Self.pixel(c.title.size().width)
        var titleWidth = ideal, titleHeight = titleLine.height
        if ideal > titleRoom || c.title.string.contains(where: \.isNewline) {
            let bounds = c.title.boundingRect(with: NSSize(width: titleRoom, height: titleLine.height * 3 + 1), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            titleWidth = min(titleRoom, Self.pixel(bounds.width))
            titleLines = max(1, min(3, Int((ceil(bounds.height) / titleLine.height).rounded())))
            titleHeight = CGFloat(titleLines) * titleLine.height
        }
        _ = font
        title = NSRect(x: x, y: 0, width: titleWidth, height: titleHeight)
        if let labelText = c.labels {
            let start = x + titleWidth + Self.gap
            let room = x + column - tail - start
            let w = min(Self.pixel(labelText.size().width), room)
            if w > 12 { labels = NSRect(x: start, y: 0, width: w, height: titleLine.height) }
        }
        var mx = x + column - metaWidth
        for (index, item) in metaItems.enumerated() {
            let start = mx
            var iconRect: NSRect?, textRect: NSRect?, pipRect: NSRect?
            if let icon = item.icon {
                // Symbols sit on the text's x-height, centred where a Label centres them.
                let capCentre = baseline - AKFont.meta.capHeight / 2
                iconRect = NSRect(x: mx, y: (capCentre - icon.height / 2).rounded(), width: ceil(icon.width), height: icon.height)
                mx += ceil(icon.width)
            }
            if let text = item.text {
                if item.icon != nil { mx += Self.labelGap }
                textRect = NSRect(x: mx, y: baseline - metaLine.baseline, width: text.width, height: text.height)
                mx += text.width
            }
            if item.pip {
                mx += Self.pipGap
                let capCentre = baseline - AKFont.meta.capHeight / 2
                pipRect = NSRect(x: mx, y: capCentre - DS.Size.estimatePip.height / 2, width: DS.Size.estimatePip.width, height: DS.Size.estimatePip.height)
                mx += DS.Size.estimatePip.width
            }
            meta.append((iconRect, textRect, pipRect, NSRect(x: start, y: baseline - metaLine.baseline - 2, width: mx - start, height: metaLine.height + 4)))
            if index < metaItems.count - 1 { mx += Self.gap }
        }
        // Lines under the title, at the heights SwiftUI gives them (measured against the List: a note line takes
        // 13.55 pt, a parent line 12.6 pt, and a symbol in the metadata adds half a point to the first line).
        let iconMeta = c.meta.contains { $0.icon != nil }
        // With a symbol among them, the List centres the metadata half a point lower on the title's line.
        if iconMeta && (c.note != nil || c.parentLine != nil) { meta = meta.map { ($0.icon?.offsetBy(dx: 0, dy: 0.5), $0.text?.offsetBy(dx: 0, dy: 0.5), $0.pip?.offsetBy(dx: 0, dy: 0.5), $0.frame) } }
        var y = titleHeight + (iconMeta ? 0.5 : 0)
        var noteExtra: CGFloat = 0
        if let noteText = c.note {
            y += DS.Space.xxs
            var noteHeight = noteLine.height
            if c.fullNote {
                let bounds = noteText.boundingRect(with: NSSize(width: column, height: 100_000), options: [.usesLineFragmentOrigin])
                let lines = max(1, Int((ceil(bounds.height) / noteLine.height).rounded()))
                noteHeight = CGFloat(lines) * noteLine.height
                noteExtra = noteHeight - noteLine.height
            }
            note = NSRect(x: x, y: y, width: column, height: noteHeight)
            y += Self.noteHeight + noteExtra
        }
        if c.parentLine != nil {
            y += DS.Space.xxs
            parent = NSRect(x: x, y: y, width: column, height: metaLine.height)
            y += Self.parentHeight
        }
        // Vertical: the stack spans the text column and the 22 pt check (centred 5 pt above the first baseline). A
        // one-line row is centred in the 32 pt minimum; a taller row starts at its padding, as the List's rows do.
        var top: CGFloat = 0, bottom = y
        for rect in [check, icon, assignee].compactMap({ $0 }) { top = min(top, rect.minY); bottom = max(bottom, rect.maxY) }
        // The disclosure button reaches 1 pt below the check, which lifts a one-line row's content by half a point.
        if let check, disclosure != nil { bottom = max(bottom, check.maxY + 1) }
        let stack = bottom - top
        let padding = DS.Size.rowVerticalPadding(compact: compact) - DS.Space.xxs
        let natural = stack + padding * 2
        // The List's heights for rows with a note, a parent line or both (one title line); they are fractions of a
        // point that AppKit's text metrics do not reproduce exactly, so they are taken as measured.
        if c.note != nil || c.parentLine != nil {
            let measured: CGFloat = c.note != nil && c.parentLine != nil ? 58 : c.note != nil ? 43 : 42
            height = measured + noteExtra + (iconMeta ? 0.5 : 0) + titleHeight - titleLine.height + (padding - (DS.Size.rowVerticalPaddingCompact - DS.Space.xxs)) * 2
        } else {
            height = max(DS.Size.rowMinHeight, Self.pixel(natural))
        }
        let shift = natural > DS.Size.rowMinHeight ? padding - top : (height - stack).rounded() / 2 - top
        func move(_ r: NSRect?) -> NSRect? { r.map { $0.offsetBy(dx: 0, dy: shift) } }
        disclosure = move(disclosure); check = move(check); icon = move(icon); dot = move(dot); assignee = move(assignee)
        title = title.offsetBy(dx: 0, dy: shift); labels = move(labels); note = move(note); parent = move(parent)
        meta = meta.map { (move($0.icon), move($0.text), move($0.pip), $0.frame.offsetBy(dx: 0, dy: shift)) }
        content = NSRect(x: Self.inset, y: 0, width: width - Self.inset * 2, height: height)
    }
}

// MARK: - Heights

/// Row heights by task, context and width. They survive section switches, so a revisit lays out without measuring.
@MainActor final class AppKitRowHeights {
    static let shared = AppKitRowHeights()
    private struct Entry { var task: Record; var signature: String; var width: CGFloat; var height: CGFloat }
    private var values: [String: Entry] = [:]
    func height(for task: Record, signature: String, width: CGFloat) -> CGFloat? {
        guard let entry = values[task.id], entry.width == width, entry.signature == signature, entry.task == task else { return nil }
        return entry.height
    }
    func store(_ height: CGFloat, for task: Record, signature: String, width: CGFloat) {
        if values.count > 30_000 { values.removeAll(keepingCapacity: true) }
        values[task.id] = Entry(task: task, signature: signature, width: width, height: height)
    }
    func forget(_ id: String) { values.removeValue(forKey: id) }
}

// MARK: - Hot spots

/// A clickable part of a drawn row (the check, the disclosure, the date). It takes the click itself, so the table does
/// not select the row, and it is the button VoiceOver and UI tests see.
final class AppKitRowHotspot: NSView {
    var action: () -> Void = {}
    var onHover: ((Bool) -> Void)?
    var pointer = false
    private var pressed = false
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseDragged(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        defer { pressed = false }
        guard pressed, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        action()
    }
    override func rightMouseDown(with event: NSEvent) { nextResponder?.rightMouseDown(with: event) }
    override func resetCursorRects() { if pointer { addCursorRect(bounds, cursor: .pointingHand) } }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        guard onHover != nil else { return }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    /// A row scrolled out of view has no frame on screen, as the List's rows did not, so it is not offered as clickable.
    override func accessibilityFrame() -> NSRect { visibleRect.isEmpty ? .zero : super.accessibilityFrame() }
    override func accessibilityPerformPress() -> Bool { action(); return true }
}

/// A drawn piece of text as VoiceOver and UI tests see it.
final class AppKitTextElement: NSAccessibilityElement {
    var role: NSAccessibility.Role = .staticText
    /// The drawn text's rectangle in its view's (flipped) coordinates.
    var rect: NSRect = .zero
    weak var view: NSView?
    override func accessibilityRole() -> NSAccessibility.Role? { role }
    /// Screen coordinates, converted through the view: the parent-space default does not account for a flipped view.
    override func accessibilityFrame() -> NSRect {
        guard let view, let window = view.window, !view.visibleRect.intersection(rect).isEmpty else { return .zero }
        return window.convertToScreen(view.convert(rect, to: nil))
    }
}

// MARK: - The cell

/// One task row, drawn with AppKit. Reused by the table; `configure` swaps the task.
final class AppKitTaskCell: NSTableCellView {
    static let reuse = NSUserInterfaceItemIdentifier("taskfold.appkitTaskRow")
    private(set) var taskID = ""
    private(set) var task: Record?
    private(set) var signature = ""
    weak var context: AppKitRowContext?
    private var content: AppKitRowContent?
    private var layoutCache: AppKitRowLayout?
    private var layoutWidth: CGFloat = -1
    /// Reports a height that differs from the one the table has (a note appeared, a label was renamed).
    var heightChanged: ((String, CGFloat) -> Void)?
    var selected = false { didSet { if selected != oldValue { inkChanged(); if content?.lingering == false { updateMute() } } } }
    /// Someday work in a project list reads quieter, except while selected.
    private func updateMute() { alphaValue = content?.muted == true && !selected ? 0.62 : 1 }
    /// The list has focus in the key window: a selected row is crimson with white ink. Otherwise the selection is the
    /// system's grey with the row's own ink.
    var emphasized = false { didSet { if emphasized != oldValue && selected { inkChanged() } } }
    private var prominent: Bool { selected && emphasized }
    /// A context menu acts on this row: an outline, white on the crimson selection.
    var menuTarget = false { didSet { if menuTarget != oldValue { needsDisplay = true } } }
    private func inkChanged() {
        needsDisplay = true
        guard let content else { return }
        titleText?.updateContent(prominent ? Self.inked(content.title, .white) : content.title)
        if let noteText, let note = content.note { noteText.updateContent(prominent ? Self.inked(note, NSColor.white.withAlphaComponent(0.9)) : note) }
        let link = prominent ? NSColor.white : AKPalette.accent
        for view in [titleText, noteText].compactMap({ $0 }) { view.linkTextAttributes = [.foregroundColor: link, .cursor: NSCursor.pointingHand] }
    }
    private var hovering = false
    private var checkHover = false
    private var observation = 0
    private let check = AppKitRowHotspot()
    private let disclosureSpot = AppKitRowHotspot()
    private let dateSpot = AppKitRowHotspot()
    private var titleText: LinkAwareTextView?
    private var noteText: LinkAwareTextView?
    private var assignee: NSHostingView<AnyView>?
    private var assigneeTask: Record?
    private let titleElement = AppKitTextElement()
    private let noteElement = AppKitTextElement()
    private let parentElement = AppKitTextElement()
    private var metaElements: [AppKitTextElement] = []
    private let dateLabel = AppKitTextElement()
    private let highlight = NSView()
    private var tracking: NSTrackingArea?
    private let marker: ListScrollRowMarker.Marker
    private let swipeAnchor: MacSwipeAnchor.View?
    private var swipeOffset: CGFloat = 0
    private var swipeButtons: [AppKitRowHotspot] = []
    private var lingerTicket = 0
    private var popover: NSPopover?

    init(handle: ListNativeHandle, swipe: MacRowSwipeController?) {
        marker = ListScrollRowMarker.Marker(id: "", handle: handle)
        swipeAnchor = swipe.map { MacSwipeAnchor.View(id: UUID(), controller: $0, prepare: { nil }) }
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: 32))
        identifier = Self.reuse
        wantsLayer = true
        highlight.wantsLayer = true
        highlight.alphaValue = 0
        addSubview(highlight)
        addSubview(marker)
        if let swipeAnchor { swipeAnchor.frame = bounds; swipeAnchor.autoresizingMask = [.width, .height]; addSubview(swipeAnchor) }
        for spot in [check, disclosureSpot, dateSpot] { addSubview(spot) }
        check.pointer = true
        check.onHover = { [weak self] over in self?.checkHover = over; self?.needsDisplay = true }
        check.action = { [weak self] in self?.toggleComplete() }
        disclosureSpot.action = { [weak self] in
            guard let self, let workspace = self.context?.workspace else { return }
            if !workspace.expandedTasks.insert(self.taskID).inserted { workspace.expandedTasks.remove(self.taskID) }
        }
        dateSpot.action = { [weak self] in self?.chooseDate() }
        dateLabel.role = .staticText
        dateSpot.setAccessibilityChildren([dateLabel])
        dateLabel.setAccessibilityParent(dateSpot)
        for element in [titleElement, noteElement, parentElement] { element.setAccessibilityParent(self); element.view = self }
        dateLabel.view = dateSpot
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }

    // MARK: Configuration

    /// Shows `task`. The row reads its content under observation, so a change the list does not pass in (a project
    /// renamed, a remote edit highlighted, a subtask expanded) redraws it, as a SwiftUI row would.
    func configure(_ task: Record, signature: String, context: AppKitRowContext) {
        let changed = task.id != taskID
        self.context = context
        self.task = task; self.signature = signature
        if changed { taskID = task.id; hovering = false; checkHover = false; closeSwipe(); lingerTicket += 1; resetFold(); alphaValue = 1 }
        marker.taskID = task.id
        refresh()
    }

    private func refresh() {
        guard let task, let context else { return }
        observation += 1
        let ticket = observation
        let request = context.fullNotes ? context.store.fullTaskNotePreviewRequest(task) : nil
        if noteRequest != request { noteRequest = request; fullNote = nil; loadFullNote(request) }
        let full = fullNote.map { (text: $0.text, reading: $0.reading) }
        let made = withObservationTracking { AppKitRowContent(task: task, context: context, fullNote: full) } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { guard let self, self.observation == ticket else { return }; self.refresh() } }
        }
        let previous = content
        content = made
        layoutWidth = -1
        apply(previous: previous)
        reportedHeight = nil
        needsDisplay = true
        needsLayout = true
    }

    private var fullNote: (request: TaskNotePreviewReadCache.Request, text: String, reading: Linkify.Reading)?
    private var noteLoad: Task<Void, Never>?
    private var noteRequest: TaskNotePreviewReadCache.Request?
    /// Prepares the whole note off the interface actor, as `TaskRowView` does at accessibility sizes, then redraws.
    private func loadFullNote(_ request: TaskNotePreviewReadCache.Request?) {
        noteLoad?.cancel(); noteLoad = nil
        guard let request, !request.source.text.isEmpty, let store = context?.store else { return }
        noteLoad = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    let text = try await store.prepareFullTaskNotePreview(request)
                    let reading = try await Linkify.prepareReading(text)
                    guard !Task.isCancelled, let self, let task = self.task, store.fullTaskNotePreviewRequest(task) == request else { return }
                    self.fullNote = (request, text, reading)
                    self.refresh()
                    return
                } catch is CancellationError {
                    if Task.isCancelled { return }
                    await Task.yield()
                } catch { return }
            }
        }
    }

    private var reportedHeight: CGFloat?
    /// Once the table has placed the row, a height that differs from the one it was given (the quick estimate, or
    /// content that changed) is stored and reported, so the table can correct it.
    private func checkHeight(_ layout: AppKitRowLayout) {
        guard let task, bounds.width > 50, bounds.height > 0, abs(layout.height - bounds.height) > 0.01, reportedHeight != layout.height else { return }
        reportedHeight = layout.height
        AppKitRowHeights.shared.store(layout.height, for: task, signature: signature, width: bounds.width)
        heightChanged?(task.id, layout.height)
    }

    private func apply(previous: AppKitRowContent?) {
        guard let content, let context else { return }
        // Someday mute, lingering fold, remote highlight.
        let lingeringStarted = content.lingering && previous?.lingering != true && previous?.id == content.id
        if !content.lingering { resetFold(); updateMute() } else if !lingeringStarted, previous?.id != content.id { alphaValue = 0 }
        if lingeringStarted { foldAway() }
        if content.folding && previous?.folding != true { foldUp() }
        if content.highlighted {
            highlight.layer?.backgroundColor = AKPalette.accent.withAlphaComponent(0.10).cgColor
            NSAnimationContext.runAnimationGroup { $0.duration = 0.12; highlight.animator().alphaValue = 1 }
        } else if highlight.alphaValue > 0 {
            NSAnimationContext.runAnimationGroup { $0.duration = SyncTiming.remoteHighlightFade; highlight.animator().alphaValue = 0 }
        }
        // Accessibility.
        setAccessibilityIdentifier("task-" + content.id)
        check.setAccessibilityLabel(content.checked ? "Reopen \(content.task.title)" : "Complete \(content.task.title)")
        check.setAccessibilityIdentifier((content.checked ? "reopen-" : "complete-") + content.id)
        check.isHidden = !content.mayComplete
        disclosureSpot.isHidden = content.disclosure == nil
        disclosureSpot.setAccessibilityLabel("Subtasks of \(content.task.title)")
        disclosureSpot.setAccessibilityValue(content.disclosure == true ? "Expanded" : "Collapsed")
        disclosureSpot.setAccessibilityIdentifier("expand-" + content.id)
        titleElement.setAccessibilityLabel(content.summary)
        titleElement.setAccessibilityIdentifier("title-" + content.id)
        if content.heading { titleElement.role = .staticText }
        noteElement.setAccessibilityLabel(content.note?.string)
        noteElement.setAccessibilityIdentifier("notes-" + content.id)
        parentElement.setAccessibilityLabel(content.parentLine?.string)
        parentElement.setAccessibilityIdentifier(content.parentLineID)
        let date = content.meta.first(where: \.isDate)
        dateSpot.isHidden = date == nil
        dateSpot.setAccessibilityLabel(date?.accessibilityLabel)
        dateSpot.setAccessibilityIdentifier("date-" + content.id)
        dateSpot.toolTip = date == nil ? nil : "Change date"
        dateLabel.setAccessibilityLabel(date?.accessibilityLabel)
        dateLabel.setAccessibilityIdentifier("plannedDate-" + content.id)
        let metaItems = content.meta.filter { !$0.isDate }
        while metaElements.count < metaItems.count { let element = AppKitTextElement(); element.setAccessibilityParent(self); element.view = self; metaElements.append(element) }
        for (index, item) in metaItems.enumerated() {
            metaElements[index].setAccessibilityLabel(item.accessibilityLabel ?? item.text?.string)
            metaElements[index].setAccessibilityIdentifier(item.identifier)
        }
        setAccessibilityCustomActions(customActions(content))
        // Links: a text view that opens them, in place of the drawn text.
        titleText = linkView(titleText, show: content.titleLinks != nil, text: content.title, lines: 3, identifier: "title-" + content.id, label: content.summary)
        noteText = linkView(noteText, show: content.noteLinks != nil && content.note != nil, text: content.note ?? NSAttributedString(), lines: content.fullNote ? 0 : 1, identifier: "notes-" + content.id, label: nil)
        if prominent { inkChanged() }
        // The assignee keeps its SwiftUI menu (rare in lists; it owns a popover and photo loading).
        if content.assigned {
            if assignee == nil || assigneeTask != content.task {
                let view = AnyView(AssigneeMenu(task: content.task, selected: false) { [weak context] id in context?.workspace.assign(content.id, to: id) }
                    .environment(context.store).environment(context.workspace))
                if let assignee { assignee.rootView = view } else { let host = NSHostingView(rootView: view); assignee = host; addSubview(host) }
                assigneeTask = content.task
            }
        } else if let assignee { assignee.removeFromSuperview(); self.assignee = nil; assigneeTask = nil }
        if let swipeAnchor {
            swipeAnchor.completed = content.task.completed
            swipeAnchor.canComplete = content.mayComplete
            let task = content.task
            swipeAnchor.prepare = { [weak context] in context?.gesture(task) }
            watchSwipe()
        }
    }

    private func linkView(_ existing: LinkAwareTextView?, show: Bool, text: NSAttributedString, lines: Int, identifier: String, label: String?) -> LinkAwareTextView? {
        guard show else { existing?.removeFromSuperview(); return nil }
        let view: LinkAwareTextView
        if let existing { view = existing; view.updateContent(text) }
        else {
            view = LinkAwareTextView(frame: .zero)
            view.isEditable = false; view.isSelectable = false; view.drawsBackground = false
            view.textContainerInset = .zero
            view.textContainer?.lineFragmentPadding = 0
            view.textContainer?.widthTracksTextView = true
            view.isVerticallyResizable = false; view.isHorizontallyResizable = false
            view.setAccessibilityRole(.staticText)
            view.setInitialContent(text)
            addSubview(view)
        }
        view.workspace = context?.workspace
        view.autoFetchTitles = content?.autoFetch ?? false
        view.textContainer?.maximumNumberOfLines = lines
        view.textContainer?.lineBreakMode = .byTruncatingTail
        view.linkTextAttributes = [.foregroundColor: AKPalette.accent, .cursor: NSCursor.pointingHand]
        view.setAccessibilityIdentifier(identifier)
        view.setAccessibilityLabel(label ?? text.string)
        view.setAccessibilityValue(text.string)
        return view
    }

    private var assigneeWidth: CGFloat { assignee.map { ceil($0.fittingSize.width) } ?? 0 }

    private func currentLayout() -> AppKitRowLayout {
        if let layoutCache, layoutWidth == bounds.width { return layoutCache }
        guard let content else { return AppKitRowLayout() }
        let made = AppKitRowLayout(content, width: bounds.width, compact: context?.compact ?? true, assigneeWidth: assigneeWidth)
        layoutCache = made; layoutWidth = bounds.width
        return made
    }

    /// The row's height at `width` for `task`, measured without a view (the table asks for every row).
    @MainActor static func measure(_ task: Record, context: AppKitRowContext, width: CGFloat) -> CGFloat {
        // A title that surely fits on one line (at most 9 pt a character beside a generous metadata column) needs no
        // full read; the cell corrects the rare row whose height differs once it is shown.
        let title = task.title
        if CGFloat(title.count) * 9 < width - 380, !title.contains(where: \.isNewline) {
            return AppKitRowLayout(AppKitRowContent(light: task, context: context), width: width, compact: context.compact, assigneeWidth: 0).height
        }
        let content = AppKitRowContent(task: task, context: context)
        return AppKitRowLayout(content, width: width, compact: context.compact, assigneeWidth: content.assigned ? 32 : 0).height
    }

    override func layout() {
        super.layout()
        let l = currentLayout()
        checkHeight(l)
        let dx = swipeOffset
        highlight.frame = l.content
        // The marker spans the row, as the List's row background did, so the scroll memory anchors on a row that is
        // partly scrolled under the top edge as the List did.
        marker.frame = NSRect(x: 0, y: 0, width: 1, height: bounds.height)
        check.frame = (l.check ?? .zero).offsetBy(dx: dx, dy: 0)
        disclosureSpot.frame = (l.disclosure ?? .zero).offsetBy(dx: dx, dy: 0)
        if let date = content?.meta.firstIndex(where: \.isDate), l.meta.indices.contains(date) { dateSpot.frame = l.meta[date].frame.offsetBy(dx: dx, dy: 0) } else { dateSpot.frame = .zero }
        titleText?.frame = l.title.offsetBy(dx: dx, dy: 0)
        if let note = l.note { noteText?.frame = note.offsetBy(dx: dx, dy: 0) }
        if let rect = l.assignee, let assignee { assignee.frame = NSRect(x: rect.minX + dx, y: rect.midY - assignee.fittingSize.height / 2, width: rect.width, height: assignee.fittingSize.height) }
        // Accessibility frames, in this view's coordinates.
        titleElement.rect = l.title.offsetBy(dx: dx, dy: 0)
        if let note = l.note { noteElement.rect = note.offsetBy(dx: dx, dy: 0) }
        if let parent = l.parent { parentElement.rect = parent.offsetBy(dx: dx, dy: 0) }
        dateLabel.rect = dateSpot.bounds
        var metaIndex = 0
        for (index, item) in (content?.meta ?? []).enumerated() where !item.isDate {
            if metaElements.indices.contains(metaIndex), l.meta.indices.contains(index) { metaElements[metaIndex].rect = l.meta[index].frame.offsetBy(dx: dx, dy: 0) }
            metaIndex += 1
        }
        layoutSwipeButtons()
    }

    override func accessibilityChildren() -> [Any]? {
        guard let content else { return [] }
        var children: [Any] = []
        if content.disclosure != nil { children.append(disclosureSpot) }
        if content.mayComplete { children.append(check) }
        children.append(titleText ?? titleElement)
        children.append(contentsOf: Array(metaElements.prefix(content.meta.filter { !$0.isDate }.count)) as [Any])
        if content.meta.contains(where: \.isDate) { children.append(dateSpot) }
        if content.note != nil { children.append(noteText ?? noteElement) }
        if content.parentLine != nil { children.append(parentElement) }
        if let assignee { children.append(assignee) }
        // Revealed swipe actions are buttons, as the List's were.
        children.append(contentsOf: swipeButtons as [Any])
        return children
    }

    private func customActions(_ content: AppKitRowContent) -> [NSAccessibilityCustomAction] {
        guard let context else { return [] }
        let task = content.task, store = context.store, workspace = context.workspace
        var actions: [NSAccessibilityCustomAction] = []
        func add(_ name: String, _ run: @escaping () -> Void) { actions.append(NSAccessibilityCustomAction(name: name) { run(); return true }) }
        let gesture = { [weak context] (command: RowGestureCommand) in context?.gesture(task)?(command) }
        if content.mayComplete { add(task.completed ? "Reopen" : "Complete") { gesture(.complete) } }
        add("Move to tomorrow") { gesture(.tomorrow) }
        let evening = store.isInEvening(task)
        add(evening ? "Back to Today" : "Move to This Evening") {
            if store.isInEvening(task) { workspace.removeFromEvening([task.id]) } else if store.canMoveToEvening([task.id]) { workspace.moveToEvening([task.id]) }
        }
        add("Move to Someday") { if store.canMoveToSomeday([task.id]) { workspace.moveToSomeday([task.id]) } }
        add("Edit") { gesture(.edit) }
        add("Delete") { gesture(.delete) }
        add("Schedule") { [weak self] in self?.chooseDate() }
        add("More") { workspace.open(task.id) }
        return actions
    }

    // MARK: Actions

    private func toggleComplete() {
        guard let task, let context else { return }
        context.workspace.complete(task)
    }

    private func chooseDate() {
        guard let task, let context else { return }
        popover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        let host = NSHostingController(rootView: AnyView(TaskDatePopover(task: task, onDone: { [weak popover] in popover?.close() })
            .environment(context.store).environment(context.workspace)))
        popover.contentViewController = host
        let anchor: NSView = dateSpot.isHidden || dateSpot.frame.isEmpty ? self : dateSpot
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        self.popover = popover
    }

    /// A completed row that has a segment on Today's ring folds as `FoldAway` folds a List row: its halves crease flat about the
    /// midline, then the strip flies to its ring segment. Every other row keeps its completed look for the linger and is folded up
    /// along its top edge afterwards (`foldUp`); the workspace is told so, because it times that phase.
    private func foldAway() {
        lingerTicket += 1
        let ticket = lingerTicket
        resetFold()
        guard let context else { alphaValue = 0; return }
        let flight = context.scope == .today ? context.flight : nil
        guard !context.reduceMotion, let flight, flight.flies(taskID), let fold = makeFold() else {
            context.workspace.foldRows.insert(taskID)
            return
        }
        let crease = FoldMotion.creaseDuration
        fold.crease(duration: crease)
        let id = taskID, hue = DS.Palette.project(context.store.record("projects", id: task?.string("project_id") ?? ""))
        DispatchQueue.main.asyncAfter(deadline: .now() + crease * 0.92) { [weak self] in
            guard let self, self.lingerTicket == ticket, let window = self.window, let root = window.contentView else { return }
            let rect = self.convert(self.currentLayout().content, to: nil)
            let global = CGRect(x: rect.minX, y: root.bounds.height - rect.maxY, width: rect.width, height: rect.height)
            if flight.launch(id: id, from: global, hue: hue) { self.resetFold(); self.alphaValue = 0 }
            else { self.foldLayers?.travel(duration: FoldMotion.flightDuration, delay: crease * 0.8 - crease * 0.92) }
        }
    }

    /// The fold (Phase 11.15): once the linger is over the row folds up along its top edge (perspective 400, rotateX 0 to -90 degrees,
    /// 260 ms, ease-in) and then leaves, so the rows below rise. Reduce Motion: a 150 ms fade. The data was written at tap.
    private func foldUp() {
        lingerTicket += 1
        guard let context else { alphaValue = 0; return }
        let plan = CraftMoments.foldPlan(reduceMotion: context.reduceMotion)
        let duration = plan.duration * FoldMotion.slowFactor
        if plan.kind == .rotate, let (image, box) = foldSnapshot() {
            let fold = AppKitTopFoldLayers(image: image, frame: box, scale: window?.backingScaleFactor ?? 2, perspective: plan.perspective)
            layer?.addSublayer(fold.host)
            topFold = fold
            hideForFold()
            fold.run(angle: plan.endAngle, duration: duration)
        } else {
            NSAnimationContext.runAnimationGroup { animation in
                animation.duration = duration
                animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
                self.animator().alphaValue = 0
            }
        }
    }

    private var foldLayers: AppKitFoldLayers?
    private var topFold: AppKitTopFoldLayers?
    /// While the halves show, the row's own drawing and text views are hidden behind them.
    private var folding: Bool { foldLayers != nil || topFold != nil }
    /// The row's content as a picture, for the layers that animate in its place.
    private func foldSnapshot() -> (CGImage, CGRect)? {
        guard layer != nil, window != nil else { return nil }
        let box = currentLayout().content
        guard box.width > 1, box.height > 1, let rep = bitmapImageRepForCachingDisplay(in: box) else { return nil }
        cacheDisplay(in: box, to: rep)
        guard let image = rep.cgImage else { return nil }
        return (image, box)
    }
    private func hideForFold() {
        for view in [titleText, noteText, assignee] as [NSView?] { view?.isHidden = true }
        highlight.isHidden = true
        needsDisplay = true
    }
    private func makeFold() -> AppKitFoldLayers? {
        guard let layer, let (image, box) = foldSnapshot() else { return nil }
        let fold = AppKitFoldLayers(image: image, frame: box, scale: window?.backingScaleFactor ?? 2)
        layer.addSublayer(fold.host)
        foldLayers = fold
        hideForFold()
        return fold
    }
    private func resetFold() {
        guard foldLayers != nil || topFold != nil else { return }
        foldLayers?.host.removeFromSuperlayer(); topFold?.host.removeFromSuperlayer()
        foldLayers = nil; topFold = nil
        for view in [titleText, noteText, assignee] as [NSView?] { view?.isHidden = false }
        highlight.isHidden = false
        needsDisplay = true
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) {
        hovering = true
        guard content?.todayRow == true, let flight = context?.flight else { return }
        flight.hoveredID = taskID; needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        guard let flight = context?.flight, flight.hoveredID == taskID else { return }
        flight.hoveredID = nil; needsDisplay = true
    }
    override func prepareForReuse() {
        super.prepareForReuse()
        if let flight = context?.flight, flight.hoveredID == taskID { flight.hoveredID = nil }
        popover?.close(); popover = nil
        observation += 1
        lingerTicket += 1; resetFold()
        noteLoad?.cancel(); noteLoad = nil; fullNote = nil; noteRequest = nil
        // A cell waiting for reuse must not be taken for its last task by the scroll memory.
        marker.taskID = ""
    }
    /// The row this cell sat in left the table (scrolled away or removed): the scroll memory must not find it.
    func leftTable() { marker.taskID = "" }
    /// The cell is shown in a row again (possibly without new content).
    func enteredTable() { marker.taskID = taskID }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

    // MARK: Swipe

    private func watchSwipe() {
        guard let swipe = context?.swipe, let swipeAnchor else { return }
        let offset = withObservationTracking { swipe.surface == swipeAnchor.id ? swipe.motion.offset : 0 } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.watchSwipe() } }
        }
        if abs(CGFloat(offset) - swipeOffset) > 0.01 || (offset != 0) != !swipeButtons.isEmpty {
            swipeOffset = CGFloat(offset) * (swipe.motion.rightToLeft ? -1 : 1)
            rebuildSwipeButtons()
            needsLayout = true; needsDisplay = true
        }
    }
    private func closeSwipe() { swipeOffset = 0; swipeButtons.forEach { $0.removeFromSuperview() }; swipeButtons = [] }
    private struct SwipeAction { var title: String; var symbol: String; var color: NSColor; var command: RowGestureCommand }
    private var swipeActions: [(SwipeAction, CGFloat)] = []
    private func rebuildSwipeButtons() {
        swipeButtons.forEach { $0.removeFromSuperview() }; swipeButtons = []; swipeActions = []
        guard let swipe = context?.swipe, let swipeAnchor, swipeOffset != 0 else { return }
        let motion = swipe.motion, completed = task?.completed ?? false
        func primary(_ action: RowGestureAction) -> SwipeAction? {
            switch action {
            case .complete: return SwipeAction(title: completed ? "Reopen" : "Complete", symbol: completed ? "arrow.uturn.backward" : "checkmark", color: NSColor(red: 0.12, green: 0.45, blue: 0.28, alpha: 1), command: .complete)
            case .tomorrow: return SwipeAction(title: "Tomorrow", symbol: "sunrise", color: NSColor(red: 0.6, green: 0.32, blue: 0.04, alpha: 1), command: .tomorrow)
            case .edit: return SwipeAction(title: "Edit", symbol: "pencil", color: NSColor(red: 0.12, green: 0.35, blue: 0.68, alpha: 1), command: .edit)
            case .none: return nil
            }
        }
        let magnitude = abs(swipeOffset)
        if motion.offset > 0 {
            if let action = primary(motion.leading) { swipeActions = [(action, max(magnitude, RowGestureMotion.leadingWidth))] }
        } else if motion.armed {
            if let action = primary(motion.trailing) { swipeActions = [(action, magnitude)] }
        } else {
            let half = RowGestureMotion.trailingWidth / 2
            swipeActions = [(SwipeAction(title: "Delete", symbol: "trash", color: NSColor(red: 0.68, green: 0.14, blue: 0.2, alpha: 1), command: .delete), half)]
            if let action = primary(motion.trailing) { swipeActions.append((action, half)) }
        }
        let id = swipeAnchor.id
        for (action, _) in swipeActions {
            let button = AppKitRowHotspot()
            button.setAccessibilityLabel(action.title)
            button.action = { [weak swipe] in swipe?.perform(action.command, on: id) }
            addSubview(button, positioned: .below, relativeTo: check)
            swipeButtons.append(button)
        }
    }
    private func swipeButtonFrames() -> [NSRect] {
        let content = currentLayout().content
        var frames: [NSRect] = []
        if swipeOffset > 0 {
            var x = content.minX
            for (_, width) in swipeActions { frames.append(NSRect(x: x, y: 0, width: width, height: content.height)); x += width }
        } else {
            var x = content.maxX
            for (_, width) in swipeActions.reversed() { x -= width; frames.insert(NSRect(x: x, y: 0, width: width, height: content.height), at: 0) }
        }
        return frames
    }
    private func layoutSwipeButtons() { for (button, frame) in zip(swipeButtons, swipeButtonFrames()) { button.frame = frame } }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let content, !folding else { return }
        let l = currentLayout()
        let box = l.content
        // Swipe actions behind the row, clipped to its 6 pt corners.
        if swipeOffset != 0 {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).addClip()
            for ((action, _), frame) in zip(swipeActions, swipeButtonFrames()) {
                action.color.setFill(); frame.fill()
                let label = NSAttributedString(string: action.title, attributes: [.font: NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium), .foregroundColor: NSColor.white])
                let symbol = AKSymbol.image(action.symbol, size: 12, weight: .medium)
                let size = label.size(), iconWidth = (symbol?.size.width ?? 0) + 6
                let start = frame.midX - (size.width + iconWidth) / 2
                if let symbol { AKSymbol.draw(symbol, in: NSRect(x: start, y: frame.midY - symbol.size.height / 2, width: symbol.size.width, height: symbol.size.height), color: .white) }
                label.draw(at: NSPoint(x: start + iconWidth, y: frame.midY - size.height / 2))
            }
            NSColor.textBackgroundColor.setFill()
            NSBezierPath(roundedRect: box.offsetBy(dx: swipeOffset, dy: 0), xRadius: 6, yRadius: 6).fill()
            NSGraphicsContext.restoreGraphicsState()
        }
        let transform = NSAffineTransform(); transform.translateX(by: swipeOffset, yBy: 0)
        NSGraphicsContext.saveGraphicsState()
        if swipeOffset != 0 { NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).addClip(); transform.concat() }
        // Selection (crimson while the list has focus, else the system's unemphasized grey), or Today's hover wash.
        let white = NSColor.white, softWhite = NSColor.white.withAlphaComponent(0.9)
        if selected {
            (prominent ? AKPalette.accent : NSColor.unemphasizedSelectedContentBackgroundColor).setFill()
            NSBezierPath(roundedRect: box, xRadius: DS.Radius.s, yRadius: DS.Radius.s).fill()
        }
        else if content.todayRow, let flight = context?.flight, flight.hoveredID == taskID {
            AKPalette.hover.setFill(); NSBezierPath(roundedRect: box, xRadius: DS.Radius.s, yRadius: DS.Radius.s).fill()
        }
        if let rect = l.disclosure, let expanded = content.disclosure, let image = AKSymbol.image(expanded ? "chevron.down" : "chevron.right", size: AKFont.chevron.pointSize, weight: .medium) {
            let size = image.size
            AKSymbol.draw(image, in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height), color: prominent ? white : selected ? AKPalette.primary : AKPalette.secondary)
        }
        if let rect = l.check { drawCheck(in: rect, content: content) }
        if let rect = l.icon, let image = AKSymbol.image(content.heading ? "textformat" : "questionmark.square", size: AKFont.title.pointSize) {
            let size = image.size
            AKSymbol.draw(image, in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height), color: prominent ? white : selected ? AKPalette.primary : AKPalette.secondary)
        }
        if let rect = l.dot, let color = content.dot { color.setFill(); NSBezierPath(ovalIn: rect).fill() }
        if titleText == nil { (prominent ? Self.inked(content.title, white) : selected && content.checked ? Self.recolored(content.title, AKPalette.primary) : content.title).draw(with: l.title, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]) }
        if let rect = l.labels, let labels = content.labels { (prominent ? Self.inked(labels, NSColor.white.withAlphaComponent(0.85)) : labels).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]) }
        for (index, item) in content.meta.enumerated() where l.meta.indices.contains(index) {
            let placed = l.meta[index]
            // A deadline reads in ink on a selected row.
            let deadline = selected && item.identifier?.hasPrefix("deadline-") == true
            if let rect = placed.icon, let icon = item.icon { AKSymbol.draw(icon, in: rect, color: prominent ? softWhite : deadline ? AKPalette.primary : item.identifier?.hasPrefix("agentAttribution-") == true ? AKPalette.tertiary : AKPalette.secondary) }
            if let rect = placed.text, let text = item.text { (prominent ? Self.inked(text, item.isDate ? white : softWhite) : deadline ? Self.recolored(text, AKPalette.primary) : text).draw(with: rect, options: [.usesLineFragmentOrigin]) }
            if let rect = placed.pip, let color = item.pip { color.setFill(); NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill() }
        }
        // A selected row keeps ink: its note and parent lines read at 90% ink, its title in full ink.
        if noteText == nil, let rect = l.note, let note = content.note { (prominent ? Self.inked(note, softWhite) : selected ? Self.recolored(note, AKPalette.selectedSecondary) : note).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]) }
        if let rect = l.parent, let parent = content.parentLine { (prominent ? Self.inked(parent, softWhite) : selected ? Self.recolored(parent, AKPalette.selectedSecondary) : parent).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]) }
        if menuTarget {
            (prominent ? white : AKPalette.accent).setStroke()
            let outline = NSBezierPath(roundedRect: box.insetBy(dx: 1, dy: 1), xRadius: DS.Radius.s, yRadius: DS.Radius.s)
            outline.lineWidth = 2
            outline.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    /// Every run in `color`, links included, for a row on the crimson selection.
    static func inked(_ text: NSAttributedString, _ color: NSColor) -> NSAttributedString {
        let copy = NSMutableAttributedString(attributedString: text)
        let all = NSRange(location: 0, length: copy.length)
        copy.addAttribute(.foregroundColor, value: color, range: all)
        copy.enumerateAttribute(.strikethroughStyle, in: all) { value, range, _ in if value != nil { copy.addAttribute(.strikethroughColor, value: color, range: range) } }
        return copy
    }

    static func recolored(_ text: NSAttributedString, _ color: NSColor) -> NSAttributedString {
        let copy = NSMutableAttributedString(attributedString: text)
        copy.enumerateAttribute(.link, in: NSRange(location: 0, length: copy.length)) { value, range, _ in
            if value == nil { copy.addAttribute(.foregroundColor, value: color, range: range) }
        }
        return copy
    }

    /// `PriorityCheck` at 18 pt: P1 a crimson ring with a faint fill, P2 the ring at 55%, P3 and P4 a quiet ink ring;
    /// done, a disc in the project colour with a white check. Hover previews the tick.
    private func drawCheck(in frame: NSRect, content: AppKitRowContent) {
        let size = DS.Size.checkbox
        let circle = NSRect(x: frame.midX - size / 2, y: frame.midY - size / 2, width: size, height: size)
        if content.checked {
            content.doneColor.setFill(); NSBezierPath(ovalIn: circle).fill()
            if let mark = AKSymbol.image("checkmark", size: size * 0.45, weight: .bold) {
                let s = mark.size
                AKSymbol.draw(mark, in: NSRect(x: circle.midX - s.width / 2, y: circle.midY - s.height / 2, width: s.width, height: s.height), color: .white)
            }
            return
        }
        let p = content.priority
        if p == 1 && !prominent { AKPalette.p1Fill.setFill(); NSBezierPath(ovalIn: circle).fill() }
        let width: CGFloat = p == 1 ? 1.6 : 1.3
        let ring = NSBezierPath(ovalIn: circle.insetBy(dx: width / 2, dy: width / 2))
        ring.lineWidth = width
        (prominent ? NSColor.white : p == 1 ? AKPalette.overdue : p == 2 ? AKPalette.p2Ring : AKPalette.quietRing).setStroke()
        ring.stroke()
        if checkHover {
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: circle.minX + size * 0.22, y: circle.minY + size * 0.53))
            tick.line(to: NSPoint(x: circle.minX + size * 0.42, y: circle.minY + size * 0.72))
            tick.line(to: NSPoint(x: circle.minX + size * 0.78, y: circle.minY + size * 0.32))
            tick.lineWidth = max(1.6, size * 0.11); tick.lineCapStyle = .round; tick.lineJoinStyle = .round
            (prominent ? NSColor.white : p < 4 ? AKPalette.priority(p) : AKPalette.tertiary).withAlphaComponent(prominent ? 0.7 : 0.5).setStroke()
            tick.stroke()
        }
    }
}

/// The table's row: the cell draws its own selection, so the row passes its selected state down.
final class AppKitTaskRowView: NSTableRowView {
    override var isSelected: Bool {
        didSet { for case let cell as AppKitTaskCell in subviews { cell.selected = isSelected } }
    }
    /// Set by the table's coordinator: the list is first responder in the key window.
    var listEmphasized = false {
        didSet { for case let cell as AppKitTaskCell in subviews { cell.emphasized = listEmphasized } }
    }
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        (subview as? AppKitTaskCell)?.selected = isSelected
        (subview as? AppKitTaskCell)?.emphasized = listEmphasized
        (subview as? AppKitTaskCell)?.menuTarget = menuTarget
    }
    /// The rows a context menu acts on carry the outline the List drew around them while the menu is open.
    var menuTarget = false {
        didSet { for case let cell as AppKitTaskCell in subviews { cell.menuTarget = menuTarget } }
    }
    override func drawSelection(in dirtyRect: NSRect) {}
    override func drawBackground(in dirtyRect: NSRect) {}
}

/// The two halves of a folding row (see `FoldHalves`): the top half turns about its bottom edge and the bottom half about
/// its top edge, each shaded as it turns, then the folded strip shrinks toward the leading edge and fades.
@MainActor final class AppKitFoldLayers {
    let host = CALayer()
    private let top = CALayer(), bottom = CALayer()
    private let topShade = CAGradientLayer(), bottomShade = CAGradientLayer()
    init(image: CGImage, frame: CGRect, scale: CGFloat) {
        host.frame = frame
        host.anchorPoint = CGPoint(x: 0, y: 0.5)
        host.position = CGPoint(x: frame.minX, y: frame.midY)
        let w = frame.width, h = frame.height
        let pixelsHigh = image.height, half = pixelsHigh / 2
        let upper = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: half))
        let lower = image.cropping(to: CGRect(x: 0, y: half, width: image.width, height: pixelsHigh - half))
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / max(w, 1) * 0.85
        host.sublayerTransform = perspective
        for (layer, contents, anchorY, y) in [(top, upper, CGFloat(1), CGFloat(0)), (bottom, lower, CGFloat(0), h / 2)] {
            layer.contents = contents
            layer.contentsScale = scale
            layer.contentsGravity = .resize
            layer.anchorPoint = CGPoint(x: 0.5, y: anchorY)
            layer.bounds = CGRect(x: 0, y: 0, width: w, height: h / 2)
            layer.position = CGPoint(x: w / 2, y: y + anchorY * h / 2)
            host.addSublayer(layer)
        }
        for (shade, layer, colors) in [(topShade, top, [0.0, 0.10]), (bottomShade, bottom, [0.28, 0.12])] {
            shade.frame = layer.bounds
            shade.colors = colors.map { NSColor.black.withAlphaComponent($0).cgColor }
            shade.opacity = 0
            layer.addSublayer(shade)
        }
    }
    private static func rotation(_ degrees: CGFloat) -> CATransform3D { CATransform3DMakeRotation(degrees * .pi / 180, 1, 0, 0) }
    func crease(duration: Double) {
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        for (layer, degrees) in [(top, CGFloat(-84)), (bottom, CGFloat(84))] {
            let turn = CASpringAnimation(perceptualDuration: duration, bounce: 0.08)
            turn.keyPath = "transform"
            turn.fromValue = CATransform3DIdentity
            turn.toValue = Self.rotation(degrees)
            layer.transform = Self.rotation(degrees)
            layer.add(turn, forKey: "crease")
        }
        for shade in [topShade, bottomShade] {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0; fade.toValue = 1; fade.duration = duration
            shade.opacity = 1
            shade.add(fade, forKey: "shade")
        }
    }
    func travel(duration: Double, delay: Double) {
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        let start = CACurrentMediaTime() + max(0, delay)
        let shrink = CASpringAnimation(perceptualDuration: duration, bounce: 0.05)
        shrink.keyPath = "transform.scale.x"
        shrink.fromValue = 1; shrink.toValue = 0.4
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1; fade.toValue = 0; fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        for animation in [shrink, fade] as [CABasicAnimation] { animation.beginTime = start; animation.fillMode = .backwards }
        host.transform = CATransform3DMakeScale(0.4, 1, 1)
        host.opacity = 0
        host.add(shrink, forKey: "shrink")
        host.add(fade, forKey: "fade")
    }
}

/// A folding row as one piece (Phase 11.15): it turns about its top edge, away from the viewer, under a perspective of 400 points,
/// shaded as it turns, and ends edge-on. The row is a picture of itself, so nothing about it can change while it moves.
@MainActor final class AppKitTopFoldLayers {
    let host = CALayer()
    private let piece = CALayer(), shade = CAGradientLayer()
    init(image: CGImage, frame: CGRect, scale: CGFloat, perspective: Double) {
        let w = frame.width, h = frame.height
        host.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        host.position = CGPoint(x: frame.midX, y: frame.midY)
        var projection = CATransform3DIdentity
        projection.m34 = -1 / CGFloat(max(perspective, 1))
        host.sublayerTransform = projection
        piece.contents = image
        piece.contentsScale = scale
        piece.contentsGravity = .resize
        // The row's view is flipped, so a layer's y grows downward: anchor y 0 is its top edge, which stays put.
        piece.anchorPoint = CGPoint(x: 0.5, y: 0)
        piece.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        piece.position = CGPoint(x: w / 2, y: 0)
        host.addSublayer(piece)
        shade.frame = piece.bounds
        shade.colors = [NSColor.black.withAlphaComponent(0.0).cgColor, NSColor.black.withAlphaComponent(0.22).cgColor]
        shade.opacity = 0
        piece.addSublayer(shade)
    }
    func run(angle degrees: Double, duration: Double) {
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        let turn = CABasicAnimation(keyPath: "transform")
        turn.fromValue = CATransform3DIdentity
        let end = CATransform3DMakeRotation(CGFloat(degrees) * .pi / 180, 1, 0, 0)
        turn.toValue = end
        turn.duration = duration
        turn.timingFunction = CAMediaTimingFunction(name: .easeIn)
        piece.transform = end
        piece.add(turn, forKey: "fold")
        let dim = CABasicAnimation(keyPath: "opacity")
        dim.fromValue = 0; dim.toValue = 1; dim.duration = duration
        dim.timingFunction = CAMediaTimingFunction(name: .easeIn)
        shade.opacity = 1
        shade.add(dim, forKey: "shade")
    }
}
