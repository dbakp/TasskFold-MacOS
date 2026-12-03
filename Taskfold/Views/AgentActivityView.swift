import SwiftUI
import AppKit

// The “Agent Activity” window (Phase 11.7, design review phase-11 §2, frame 6): what agents did, by session, with Undo.
// The log is local to this Mac and kept for the retention setting (30 days).

// MARK: - Window

/// One shared window. Closing it never quits anything.
@MainActor enum AgentActivityWindow {
    private static var window: NSWindow?

    static func show() {
        guard let store = AgentRuntime.shared.store, let workspace = AgentRuntime.shared.workspace else { NSSound.beep(); return }
        if let window { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let host = NSHostingController(rootView: AgentActivityView().environment(store).environment(workspace))
        let created = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 470), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        created.contentViewController = host
        created.title = "Agent Activity"
        created.isReleasedWhenClosed = false
        created.setContentSize(NSSize(width: 640, height: 470))
        created.contentMinSize = NSSize(width: 640, height: 300)
        created.contentMaxSize = NSSize(width: 640, height: 4000)
        created.setAccessibilityIdentifier("agentActivityWindow")
        created.center()
        window = created
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: created, queue: .main) { _ in MainActor.assumeIsolated { window = nil } }
        created.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - Content

struct AgentActivityView: View {
    @Environment(Store.self) private var store
    @State private var filter: String?   // a connection id; nil is every agent
    private var runtime: AgentRuntime { .shared }

    private var sessions: [AgentSession] {
        runtime.log.sessions().filter { filter == nil || $0.connectionID == filter }
    }

    private var agents: [(id: String, name: String)] {
        var seen = Set<String>(); var result: [(String, String)] = []
        for entry in runtime.log.entries.reversed() where seen.insert(entry.connectionID).inserted {
            result.append((entry.connectionID, runtime.connection(id: entry.connectionID)?.displayName ?? entry.connectionName))
        }
        return result
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Agent Activity").font(.system(size: 13, weight: .semibold))
                Spacer()
                Menu {
                    Button("All agents") { filter = nil }
                    if !agents.isEmpty { Divider() }
                    ForEach(agents, id: \.id) { agent in Button(agent.name) { filter = agent.id } }
                } label: {
                    Text(filter.flatMap { id in agents.first { $0.id == id }?.name } ?? "All agents")
                }
                .menuStyle(.button).fixedSize().accessibilityIdentifier("agentActivityFilter")
            }
            .padding(.horizontal, 16).frame(height: 38)
            Divider()
            if sessions.isEmpty {
                VStack(spacing: 6) {
                    Text("No agent activity yet").font(.headline)
                    Text("What agents read and change appears here for \(runtime.settings.retentionDays) days. It stays on this Mac.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).padding(24).accessibilityIdentifier("agentActivityEmpty")
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        ForEach(sessions) { session in AgentSessionCard(session: session) }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                }
            }
        }
        .frame(width: 640)
        .frame(minHeight: 300)
        .background(DS.Palette.surface)
        .tint(SystemAccent.color)
    }
}

private struct AgentSessionCard: View {
    @Environment(Store.self) private var store
    let session: AgentSession
    private var runtime: AgentRuntime { .shared }

    private var undoable: Bool {
        session.changes.contains { if case .available = runtime.undoPlan(for: $0) { return true }; return false }
    }

    var body: some View {
        let name = runtime.connection(id: session.connectionID)?.displayName ?? session.connectionName
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                AgentMonogram(name: name, size: 22)
                Text(name).fontWeight(.semibold).lineLimit(1)
                Text(AgentSessionText.span(session, now: runtime.now())).foregroundStyle(DS.Palette.textSecondary).lineLimit(1)
                Spacer()
                if session.changeCount > 0 {
                    Button("Undo All") { runtime.undoAll(sessionID: session.id) }
                        .buttonStyle(.link).disabled(!undoable).accessibilityIdentifier("agentUndoAll-" + session.connectionID)
                }
            }
            .font(.system(size: 13)).padding(.horizontal, 12).frame(height: 36)
            .background(DS.Palette.surfaceSunken)
            ForEach(session.changes) { entry in AgentEntryRow(entry: entry) }
            if let line = session.readSummaries.first {
                let more = session.readSummaries.count - 1
                HStack(spacing: 8) {
                    Text(session.entries.first { $0.kind == .read }?.time.formatted(.dateTime.hour().minute()) ?? "").frame(width: 40, alignment: .leading)
                    Text("◌").frame(width: 14)
                    Text(line + (more > 0 ? " · and \(more) more \(more == 1 ? "read" : "reads")" : "")).lineLimit(1)
                    Spacer()
                }
                .font(.system(size: 13)).monospacedDigit().foregroundStyle(DS.Palette.textSecondary)
                .padding(.horizontal, 12).frame(minHeight: 30)
                .accessibilityIdentifier("agentReadSummary-" + session.connectionID)
            }
        }
        .background(DS.Palette.card, in: RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous).strokeBorder(DS.Palette.separator, lineWidth: 0.5))
    }
}

private struct AgentEntryRow: View {
    @Environment(Store.self) private var store
    let entry: AgentActivityEntry
    private var runtime: AgentRuntime { .shared }

    var body: some View {
        let line = AgentActivityLine.make(entry, projectName: { store.record("projects", id: $0)?.name ?? "a project" }, now: runtime.now())
        let plan = runtime.undoPlan(for: entry)
        HStack(spacing: 8) {
            Text(entry.time.formatted(.dateTime.hour().minute())).foregroundStyle(DS.Palette.textSecondary).monospacedDigit().frame(width: 40, alignment: .leading)
            Text(line.glyph).frame(width: 14).foregroundStyle(DS.Palette.textSecondary)
            sentence(line).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            trailing(plan)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 12).frame(minHeight: 34)
        .overlay(alignment: .top) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agentEntry-" + entry.id.uuidString)
    }

    private func sentence(_ line: AgentActivityLine) -> Text {
        line.pieces.reduce(Text("")) { result, piece in result + (piece.isTitle ? Text(piece.text).fontWeight(.medium) : Text(piece.text)) }
    }

    @ViewBuilder private func trailing(_ plan: AgentUndoPlan) -> some View {
        switch plan {
        case .available:
            Button("Undo") { runtime.undo(entry.id) }.buttonStyle(.link).accessibilityIdentifier("agentUndo-" + entry.id.uuidString)
        case .changedSince:
            Text("Changed since").foregroundStyle(DS.Palette.textTertiary).accessibilityIdentifier("agentChangedSince-" + entry.id.uuidString)
        case .taskGone:
            Text("Task gone").foregroundStyle(DS.Palette.textTertiary)
        case .alreadyUndone:
            Text("Undone").foregroundStyle(DS.Palette.textTertiary).accessibilityIdentifier("agentUndone-" + entry.id.uuidString)
        case .notUndoable:
            EmptyView()
        }
    }
}

// MARK: - Popover header

/// “Added by Claude Desktop · 10:41 · Undo”, in 11 pt secondary at the top of the details popover, for as long as the log entry exists.
struct AgentAddedByLine: View {
    @Environment(Workspace.self) private var workspace
    let taskID: String
    private var runtime: AgentRuntime { .shared }

    var body: some View {
        if let added = runtime.addedBy(taskID: taskID) {
            let available: Bool = { if case .available = runtime.undoPlan(for: added.entry) { return true }; return false }()
            HStack(spacing: 4) {
                Image(systemName: "powerplug").font(.system(size: 10)).accessibilityHidden(true)
                Text("Added by \(added.name) · \(added.entry.time.formatted(.dateTime.hour().minute()))" + (available ? " ·" : ""))
                if available {
                    Button("Undo") {
                        if runtime.undo(added.entry.id) == .undone { workspace.details.close() }
                    }
                    .buttonStyle(.plain).foregroundStyle(DS.Palette.accent).pointerStyle(.link).accessibilityIdentifier("agentAddedByUndo")
                }
            }
            .font(.system(size: 11)).foregroundStyle(DS.Palette.textSecondary)
            .accessibilityElement(children: .contain).accessibilityIdentifier("agentAddedBy")
        }
    }
}
