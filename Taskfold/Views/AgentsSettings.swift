import SwiftUI
import AppKit

// Settings ▸ Agents (Phase 11.7, design review phase-11 §2, frames 4 and 5).
//
// The main switch, the connections, the Connect sheet and the safety settings. The honest sentence under the switch is
// verbatim from the design review: what an agent reads goes to that agent's own service.

// MARK: - Small parts

/// A neutral rounded square with a letter. Never a vendor logo.
struct AgentMonogram: View {
    let name: String
    var size: CGFloat = 28
    var muted = false
    var body: some View {
        Text(String(name.trimmingCharacters(in: .whitespaces).first.map(String.init)?.uppercased() ?? "A"))
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(muted ? DS.Palette.textTertiary : DS.Palette.textSecondary)
            .frame(width: size, height: size)
            .background(DS.Palette.surfaceSunken, in: RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// "Read", "Add", "Complete": 20 pt tall, 11 pt.
struct AgentPill: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 11)).foregroundStyle(DS.Palette.textPrimary)
            .padding(.horizontal, 8).frame(height: 20)
            .background(DS.Palette.chipFill, in: Capsule())
    }
}

extension AutomationScope {
    var agentPill: String {
        switch self {
        case .read: return "Read"
        case .create: return "Add"
        case .update: return "Change"
        case .complete: return "Complete"
        case .delete: return "Delete"
        }
    }
}

extension AgentConnection {
    /// Scopes in the order the pills read.
    var orderedScopes: [AutomationScope] { AgentConnection.grantableScopes.filter { scopes.contains($0) } }

    /// "Work, Writing · no notes", "All projects · no notes".
    @MainActor func summary(store: Store) -> String {
        var parts: [String] = []
        switch projectLimit {
        case .all: parts.append("All projects")
        case .only(let ids):
            var names = ids.contains(AgentProjectLimit.inboxID) ? ["Inbox"] : []
            names += store.projects.filter { ids.contains($0.id) }.map(\.name)
            parts.append(names.isEmpty ? "No projects" : names.joined(separator: ", "))
        }
        parts.append(includeNotes ? "notes" : "no notes")
        if includeShared { parts.append("shared projects") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Draft shared by the Connect and Edit sheets

/// What the sheets edit. Applying it never grants Delete: `AgentConnection` strips it again.
struct AgentDraft: Equatable {
    var kind: AgentKind
    var name: String
    var scopes: Set<AutomationScope>
    var projects: Set<String>
    var includeNotes: Bool
    var includeShared: Bool

    init(kind: AgentKind = .claudeDesktop, candidates: [String]) {
        self.kind = kind; name = kind.title; scopes = AgentConnection.defaultScopes
        projects = Set(candidates); includeNotes = false; includeShared = false
    }

    init(_ connection: AgentConnection, candidates: [String]) {
        kind = connection.kind; name = connection.displayName; scopes = connection.scopes
        switch connection.projectLimit {
        case .all: projects = Set(candidates)
        case .only(let ids): projects = ids
        }
        includeNotes = connection.includeNotes; includeShared = connection.includeShared
    }

    /// Everything ticked means “all projects”, so a project made later is covered too.
    func limit(candidates: [String]) -> AgentProjectLimit {
        projects.isSuperset(of: candidates) ? .all : .only(projects)
    }

    func connection(code: String, base: AgentConnection?, candidates: [String], now: Date) -> AgentConnection {
        var value = base ?? AgentConnection(id: code, displayName: name, kind: kind, createdAt: now)
        value = AgentConnection(id: value.id, displayName: name, kind: kind, scopes: scopes, projectLimit: limit(candidates: candidates),
                                includeNotes: includeNotes, includeShared: includeShared, createdAt: value.createdAt, lastUsedAt: value.lastUsedAt, paused: value.paused)
        return value
    }
}

// MARK: - “It can” and “In”

struct AgentPermissionsForm: View {
    @Environment(Store.self) private var store
    @Binding var draft: AgentDraft
    var showsShared = false

    static let rows: [(scope: AutomationScope, title: String, help: String?)] = [
        (.read, "Read tasks", "Titles, dates, projects, labels"),
        (.create, "Add tasks", nil),
        (.update, "Change details and dates", nil),
        (.complete, "Complete and reopen", nil)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("It can").font(.system(size: 11, weight: .semibold)).foregroundStyle(DS.Palette.textSecondary)
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow {
                    scopeToggle(Self.rows[0]); scopeToggle(Self.rows[1])
                }
                GridRow {
                    scopeToggle(Self.rows[2]); scopeToggle(Self.rows[3])
                }
                GridRow {
                    // Delete is never offered to agents. It is shown, off and disabled, so the person sees that it is a choice nobody gets.
                    Toggle(isOn: .constant(false)) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Delete")
                            Text("Not available to agents").font(.system(size: 11)).foregroundStyle(DS.Palette.textTertiary)
                        }
                    }
                    .toggleStyle(.checkbox).disabled(true).foregroundStyle(DS.Palette.textTertiary)
                    .accessibilityIdentifier("agentScope-delete")
                    Toggle(isOn: $draft.includeNotes) { Text("Include notes") }
                        .toggleStyle(.checkbox).accessibilityIdentifier("agentIncludeNotes")
                }
                if showsShared {
                    GridRow {
                        Toggle(isOn: $draft.includeShared) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text("Include shared projects")
                                Text("Other people write the tasks in them").font(.system(size: 11)).foregroundStyle(DS.Palette.textSecondary)
                            }
                        }
                        .toggleStyle(.checkbox).accessibilityIdentifier("agentIncludeShared")
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    }
                }
            }
            Text("In").font(.system(size: 11, weight: .semibold)).foregroundStyle(DS.Palette.textSecondary).padding(.top, 6)
            AgentProjectPills(selected: $draft.projects, includeShared: draft.includeShared)
        }
    }

    private func scopeToggle(_ row: (scope: AutomationScope, title: String, help: String?)) -> some View {
        Toggle(isOn: Binding(get: { draft.scopes.contains(row.scope) }, set: { on in if on { draft.scopes.insert(row.scope) } else { draft.scopes.remove(row.scope) } })) {
            VStack(alignment: .leading, spacing: 0) {
                Text(row.title)
                if let help = row.help { Text(help).font(.system(size: 11)).foregroundStyle(DS.Palette.textSecondary) }
            }
        }
        .toggleStyle(.checkbox)
        .accessibilityIdentifier("agentScope-" + row.scope.agentIdentifier)
    }
}

extension AutomationScope {
    var agentIdentifier: String {
        switch self {
        case .read: return "read"
        case .create: return "add"
        case .update: return "change"
        case .complete: return "complete"
        case .delete: return "delete"
        }
    }
}

/// Inbox and every project the agent may be limited to, as toggle pills. Shared projects are excluded, with the reason said.
struct AgentProjectPills: View {
    @Environment(Store.self) private var store
    @Binding var selected: Set<String>
    var includeShared = false

    static func candidates(store: Store, runtime: AgentRuntime = .shared) -> [String] {
        [AgentProjectLimit.inboxID] + store.projects.filter { !runtime.isShared($0.id, store: store) }.map(\.id)
    }

    var body: some View {
        let runtime = AgentRuntime.shared
        let projects = store.projects.filter { !runtime.isShared($0.id, store: store) }
        FlowLayout(spacing: 6) {
            pill(id: AgentProjectLimit.inboxID, title: "Inbox", hue: nil)
            ForEach(projects) { project in pill(id: project.id, title: project.name, hue: DS.Palette.project(project)) }
            Text(includeShared ? "Shared projects included" : "Shared projects excluded").font(.system(size: 11)).foregroundStyle(DS.Palette.textSecondary).padding(.leading, 4)
        }
    }

    private func pill(id: String, title: String, hue: ProjectHue?) -> some View {
        let on = selected.contains(id)
        return Button {
            if on { selected.remove(id) } else { selected.insert(id) }
        } label: {
            HStack(spacing: 5) {
                if let hue { Circle().fill(hue.color).frame(width: 6, height: 6) }
                Text(title).lineLimit(1)
            }
            .font(.system(size: 11)).foregroundStyle(on ? SystemAccent.color : DS.Palette.textPrimary)
            .padding(.horizontal, 8).frame(height: 20)
            .background(on ? SystemAccent.color.opacity(0.16) : DS.Palette.chipFill, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title).accessibilityValue(on ? "Included" : "Not included").accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("agentProject-" + id)
    }
}

/// Wraps its children onto new lines.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            x += size.width + spacing; rowHeight = max(rowHeight, size.height); maxX = max(maxX, x - spacing)
        }
        return CGSize(width: proposal.width ?? maxX, height: y + rowHeight)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { x = bounds.minX; y += rowHeight + spacing; rowHeight = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing; rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - The tab

struct AgentsSettings: View {
    @Environment(Store.self) private var store
    @Environment(Workspace.self) private var workspace
    @State private var connecting = false
    @State private var editing: AgentConnection?

    private var runtime: AgentRuntime { .shared }

    static let helpText = "Agents connect through a helper inside Taskfold. Taskfold sends nothing anywhere. What an agent reads is sent to that agent’s own service, for example its maker’s cloud model."

    static let thresholds = [5, 10, 25, 50]
    static let attributionChoices = [1, 6, 24, 72, 168]

    var body: some View {
        let on = runtime.settings.mainSwitch
        Form {
            Section {
                Toggle(isOn: Binding(get: { runtime.settings.mainSwitch }, set: { value in runtime.updateSettings { $0.mainSwitch = value } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Let AI agents use Taskfold on this Mac").fontWeight(.medium)
                        Text(Self.helpText).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch).accessibilityIdentifier("agentsMainSwitch")
            }
            if on {
                Section {
                    if runtime.connections.isEmpty {
                        Text("No agents connected. Connect one to let it read and add tasks.")
                            .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).accessibilityIdentifier("agentsEmpty")
                    }
                    ForEach(runtime.connections) { connection in AgentConnectionRow(connection: connection) { editing = connection } }
                } header: {
                    HStack {
                        Text("Connections")
                        Spacer()
                        Button("+ Connect an Agent…") { connecting = true }.buttonStyle(.bordered).controlSize(.small).accessibilityIdentifier("agentsConnect")
                    }
                }
                Section {
                    Picker("Ask me before an agent changes more than", selection: Binding(get: { runtime.settings.bulkThreshold }, set: { value in runtime.updateSettings { $0.bulkThreshold = value } })) {
                        ForEach(Self.options(Self.thresholds, including: runtime.settings.bulkThreshold), id: \.self) { Text("\($0) tasks").tag($0) }
                    }.accessibilityIdentifier("agentsBulkThreshold")
                    Picker("Show “added by” on tasks for", selection: Binding(get: { runtime.settings.attributionHours }, set: { value in runtime.updateSettings { $0.attributionHours = value } })) {
                        ForEach(Self.options(Self.attributionChoices, including: runtime.settings.attributionHours), id: \.self) { Text(Self.hours($0)).tag($0) }
                    }.accessibilityIdentifier("agentsAttributionHours")
                    LabeledContent("Activity log") {
                        HStack(spacing: 6) {
                            Text("Keep \(runtime.settings.retentionDays) days ·").foregroundStyle(.secondary)
                            Button("Open Log…") { AgentActivityWindow.show() }.buttonStyle(.link).accessibilityIdentifier("agentsOpenLog")
                        }
                    }
                } header: {
                    Text("Safety")
                } footer: {
                    Text("Agents can never delete tasks, change sharing, or see your account. Remove a connection and its helper stops working at once.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $connecting) { AgentConnectSheet() }
        .sheet(item: $editing) { connection in AgentEditSheet(connection: connection) }
        #if DEBUG
        .task { await debugOpenSheets() }
        #endif
    }

    static func hours(_ value: Int) -> String {
        if value % 24 == 0, value >= 24 { let days = value / 24; return days == 1 ? "24 hours" : "\(days) days" }
        return value == 1 ? "1 hour" : "\(value) hours"
    }
    static func options(_ base: [Int], including current: Int) -> [Int] { (base + [current]).reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }.sorted() }

    #if DEBUG
    /// `--agents-open-connect` and `--agents-edit=<code>` open the sheets for captures and UI tests.
    @MainActor private func debugOpenSheets() async {
        let arguments = ProcessInfo.processInfo.arguments
        guard AgentRuntime.isFixture else { return }
        if arguments.contains("--agents-open-connect") { try? await Task.sleep(for: .milliseconds(400)); connecting = true }
        if let code = arguments.first(where: { $0.hasPrefix("--agents-edit=") }).map({ String($0.dropFirst("--agents-edit=".count)) }),
           let connection = runtime.connection(id: code) { try? await Task.sleep(for: .milliseconds(400)); editing = connection }
    }
    #endif
}

private struct AgentConnectionRow: View {
    @Environment(Store.self) private var store
    let connection: AgentConnection
    let edit: () -> Void
    private var runtime: AgentRuntime { .shared }

    var body: some View {
        let waiting = !runtime.pairedIDs.contains(connection.id) && connection.lastUsedAt == nil
        HStack(alignment: .center, spacing: 12) {
            AgentMonogram(name: connection.displayName, muted: connection.paused)
            VStack(alignment: .leading, spacing: 4) {
                Text(connection.displayName).fontWeight(.medium).foregroundStyle(connection.paused ? Color.secondary : Color.primary).lineLimit(1)
                if connection.paused {
                    Text(pausedText).font(.caption).foregroundStyle(.secondary)
                } else if waiting {
                    Text("Waiting for its first connection").font(.caption).foregroundStyle(.secondary).accessibilityIdentifier("agentWaiting-" + connection.id)
                } else {
                    HStack(spacing: 4) {
                        ForEach(connection.orderedScopes, id: \.self) { AgentPill(text: $0.agentPill) }
                        Text(connection.summary(store: store)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                if connection.paused {
                    Button("Resume") { runtime.resume(connection.id) }.buttonStyle(.link).accessibilityIdentifier("agentResume-" + connection.id)
                } else {
                    Text(AgentUseText.lastUsed(connection.lastUsedAt, now: runtime.now())).font(.caption).foregroundStyle(.secondary)
                    Button("Edit…", action: edit).buttonStyle(.link).accessibilityIdentifier("agentEdit-" + connection.id)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agentRow-" + connection.id)
    }

    private var pausedText: String {
        let idle = runtime.now().timeIntervalSince(connection.lastUsedAt ?? connection.createdAt)
        return idle >= Double(AgentConnection.autoPauseDays) * 86_400 ? "Paused · not used for 30 days" : "Paused"
    }
}

// MARK: - Connect sheet

struct AgentConnectSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var draft: AgentDraft
    @State private var code: String
    @State private var registered = false
    private let candidates: [String]
    private var runtime: AgentRuntime { .shared }

    init() {
        let candidates = AgentProjectPills.candidates(store: Store.shared)
        self.candidates = candidates
        _draft = State(initialValue: AgentDraft(candidates: candidates))
        var generator = SystemRandomNumberGenerator()
        var fresh = AgentConnection.makePairingCode(using: &generator)
        while AgentRuntime.shared.connection(id: fresh) != nil { fresh = AgentConnection.makePairingCode(using: &generator) }
        _code = State(initialValue: fresh)
    }

    private var snippet: String { AgentSnippet.text(kind: draft.kind, code: code) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Connect an agent").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader).accessibilityIdentifier("agentConnectSheet")
            HStack(spacing: 8) {
                ForEach(AgentKind.allCases, id: \.self) { kind in
                    let selected = draft.kind == kind
                    Button {
                        // The name follows the kind until it was changed by hand elsewhere.
                        if draft.name == draft.kind.title { draft.name = kind.title }
                        draft.kind = kind
                    } label: {
                        Text(kind.title).font(.system(size: 13)).padding(.horizontal, 12).frame(height: 28)
                            .background(DS.Palette.chipFill, in: Capsule())
                            .overlay(Capsule().strokeBorder(selected ? SystemAccent.color : .clear, lineWidth: 1.5))
                            .foregroundStyle(selected ? SystemAccent.color : DS.Palette.textPrimary)
                    }
                    .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("agentKind-" + kind.rawValue)
                }
            }
            .padding(.top, 12)
            AgentPermissionsForm(draft: $draft).padding(.top, 14)
            Text(AgentSnippet.heading(draft.kind)).font(.system(size: 11, weight: .semibold)).foregroundStyle(DS.Palette.textSecondary).padding(.top, 14)
            Text(snippet)
                .font(.system(size: 11.5, design: .monospaced)).foregroundStyle(DS.Palette.textPrimary).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 8)
                .background(DS.Palette.surfaceSunken, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .padding(.top, 8).accessibilityIdentifier("agentSnippet")
            (Text("The first time it connects, Taskfold asks you to match the code ") + Text(code).bold().foregroundColor(DS.Palette.textPrimary) + Text(". The code alone can’t be used from another Mac."))
                .font(.system(size: 11)).foregroundStyle(DS.Palette.textSecondary).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
                .accessibilityIdentifier("agentPairingNote")
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { if registered { runtime.discardUnpaired(code) }; dismiss() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("agentConnectCancel")
                Button("Copy") { register(); NSPasteboard.general.clearContents(); NSPasteboard.general.setString(snippet, forType: .string) }.accessibilityIdentifier("agentConnectCopy")
                Button("Done") { register(); dismiss() }.keyboardShortcut(.defaultAction).accessibilityIdentifier("agentConnectDone")
            }
            .padding(.top, 16)
        }
        .padding(20)
        .frame(width: 520)
        .tint(SystemAccent.color)
    }

    /// The sheet registers the code, so the helper's first request finds a connection to pair. An unknown code is refused with no question.
    private func register() {
        let base = runtime.connection(id: code)
        runtime.upsert(draft.connection(code: code, base: base, candidates: candidates, now: runtime.now()))
        registered = true
    }
}

// MARK: - Edit sheet

struct AgentEditSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let connection: AgentConnection
    @State private var draft: AgentDraft
    @State private var confirmRemove = false
    private let candidates: [String]
    private var runtime: AgentRuntime { .shared }

    init(connection: AgentConnection) {
        self.connection = connection
        let candidates = AgentProjectPills.candidates(store: Store.shared)
        self.candidates = candidates
        _draft = State(initialValue: AgentDraft(connection, candidates: candidates))
    }

    private var live: AgentConnection { runtime.connection(id: connection.id) ?? connection }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                AgentMonogram(name: draft.name)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Edit connection").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader).accessibilityIdentifier("agentEditSheet")
                    Text("Code \(connection.id) · \(AgentUseText.lastUsed(live.lastUsedAt, now: runtime.now()))").font(.system(size: 11)).foregroundStyle(DS.Palette.textSecondary)
                }
            }
            TextField("Name", text: $draft.name).textFieldStyle(.roundedBorder).padding(.top, 12).accessibilityIdentifier("agentEditName")
            AgentPermissionsForm(draft: $draft, showsShared: true).padding(.top, 14)
            HStack(spacing: 8) {
                Button("Remove…", role: .destructive) { confirmRemove = true }.accessibilityIdentifier("agentEditRemove")
                if live.paused {
                    Button("Resume") { runtime.resume(connection.id); dismiss() }.accessibilityIdentifier("agentEditResume")
                } else {
                    Button("Pause") { runtime.pause(connection.id); dismiss() }.accessibilityIdentifier("agentEditPause")
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("agentEditCancel")
                Button("Done") { save(); dismiss() }.keyboardShortcut(.defaultAction).accessibilityIdentifier("agentEditDone")
            }
            .padding(.top, 16)
        }
        .padding(20)
        .frame(width: 520)
        .tint(SystemAccent.color)
        .confirmationDialog("Remove ‘\(connection.displayName)’?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { runtime.remove(connection: connection.id); dismiss() }.accessibilityIdentifier("agentEditConfirmRemove")
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It stops working at once, and the secret Taskfold kept for it in the Keychain is deleted. Tasks it added stay.")
        }
    }

    private func save() {
        runtime.upsert(draft.connection(code: connection.id, base: live, candidates: candidates, now: runtime.now()))
    }
}
