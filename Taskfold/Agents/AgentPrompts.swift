import SwiftUI
import AppKit

// The two questions Taskfold asks the person on an agent's behalf (Phase 11.7).
//
// They are never `NSAlert.runModal()`: that blocks the main thread, and with it every window, until someone answers. Each
// question is a small floating panel instead. The app keeps running, the helper that asked waits on the main actor
// (not blocking it) and is told "waiting for approval" if the person is away, and "Don’t Allow" is the default button,
// so a stray Return can never allow anything.

@MainActor protocol AgentPrompting {
    /// Resolves when the person answers. The panel stays up until then, so a helper that timed out can ask again.
    func allowPairing(client: String, code: String, isRepair: Bool) async -> Bool
    /// Resolves false on its own after `AgentPromptPanel.bulkTimeout`, so a prompt nobody sees never changes anything.
    func allowBulk(name: String, summary: String, count: Int) async -> Bool
}

/// The question a panel shows. Pure data, so the wording is testable.
struct AgentPromptContent: Equatable {
    var title: String
    var message: String
    var code: String?
    var allowTitle: String
    var denyTitle = "Don’t Allow"
    var identifier: String

    static func pairing(client: String, code: String, isRepair: Bool) -> AgentPromptContent {
        AgentPromptContent(
            title: "‘\(client)’ wants to use Taskfold",
            message: "It will be able to do what you chose in Settings ▸ Agents, and only in the projects you chose. What an agent reads is sent to that agent’s own service."
                + (isRepair ? "\n\nThis connection was set up before. Allow it again only if you started it." : ""),
            code: code, allowTitle: "Allow", identifier: "agentPairingPrompt")
    }

    static func bulk(name: String, summary: String, count: Int) -> AgentPromptContent {
        AgentPromptContent(
            title: "‘\(name)’ wants to \(summary)",
            message: "That is \(count) tasks in one request. You can undo it from Edit ▸ Undo, or from the Agent Activity log.",
            code: nil, allowTitle: "Allow", identifier: "agentBulkPrompt")
    }
}

private struct AgentPromptView: View {
    let content: AgentPromptContent
    let answer: (Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "powerplug").font(.system(size: 22)).foregroundStyle(.secondary).frame(width: 32, height: 32).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(content.title).font(.headline).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("agentPromptTitle")
                    if let code = content.code {
                        Text("Code \(code)").font(.system(.body, design: .monospaced).weight(.medium)).textSelection(.enabled).accessibilityIdentifier("agentPromptCode")
                    }
                    Text(content.message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                // The safe answer is the default: Return means “Don’t Allow”.
                Button(content.denyTitle) { answer(false) }.keyboardShortcut(.defaultAction).accessibilityIdentifier("agentPromptDeny")
                Button(content.allowTitle) { answer(true) }.accessibilityIdentifier("agentPromptAllow")
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

/// One floating, non-modal panel per question.
@MainActor final class AgentPromptPanel: NSObject, NSWindowDelegate {
    static let bulkTimeout: TimeInterval = 45
    private static var open: [ObjectIdentifier: AgentPromptPanel] = [:]

    private var window: NSPanel?
    private var continuation: CheckedContinuation<Bool, Never>?
    private var timer: Timer?

    /// Shows the panel and returns the answer. Closing the panel with its close button means “Don’t Allow”.
    static func ask(_ content: AgentPromptContent, timeout: TimeInterval?) async -> Bool {
        let panel = AgentPromptPanel()
        return await withCheckedContinuation { continuation in
            panel.continuation = continuation
            panel.present(content, timeout: timeout)
        }
    }

    private func present(_ content: AgentPromptContent, timeout: TimeInterval?) {
        Self.open[ObjectIdentifier(self)] = self
        let host = NSHostingController(rootView: AgentPromptView(content: content) { [weak self] allowed in self?.resolve(allowed) })
        host.sizingOptions = [.preferredContentSize]
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 160), styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
        panel.contentViewController = host
        panel.title = "Taskfold"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.delegate = self
        panel.setAccessibilityIdentifier(content.identifier)
        panel.center()
        window = panel
        // An agent may have started the app hidden: bring the question forward without waiting for a click.
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        if let timeout {
            timer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.resolve(false) } }
        }
    }

    private func resolve(_ allowed: Bool) {
        guard let continuation else { return }
        self.continuation = nil
        timer?.invalidate(); timer = nil
        let panel = window; window = nil
        panel?.delegate = nil
        panel?.orderOut(nil)
        Self.open[ObjectIdentifier(self)] = nil
        continuation.resume(returning: allowed)
    }

    func windowWillClose(_ notification: Notification) { resolve(false) }
}

/// The prompts people see.
@MainActor struct PanelAgentPrompts: AgentPrompting {
    func allowPairing(client: String, code: String, isRepair: Bool) async -> Bool {
        await AgentPromptPanel.ask(.pairing(client: client, code: code, isRepair: isRepair), timeout: nil)
    }
    func allowBulk(name: String, summary: String, count: Int) async -> Bool {
        await AgentPromptPanel.ask(.bulk(name: name, summary: summary, count: count), timeout: AgentPromptPanel.bulkTimeout)
    }
}

#if DEBUG
/// DEBUG fixtures only (`--agents-pairing=allow|deny|hold`, `--agents-bulk=allow|deny|hold`): an automated test answers for the
/// person. `hold` never answers, which is how a test proves the app stays responsive and the helper gets "waiting for approval".
@MainActor struct AutomaticAgentPrompts: AgentPrompting {
    enum Answer { case allow, deny, hold, panel }
    let pairing: Answer
    let bulk: Answer
    private let fallback = PanelAgentPrompts()
    init(pairing: Answer, bulk: Answer) { self.pairing = pairing; self.bulk = bulk }

    static func answer(_ text: String?) -> Answer {
        switch text { case "allow": return .allow; case "deny": return .deny; case "hold": return .hold; default: return .panel }
    }
    private func settle(_ answer: Answer) async -> Bool? {
        switch answer {
        case .allow: return true
        case .deny: return false
        case .hold: try? await Task.sleep(for: .seconds(3600)); return false
        case .panel: return nil
        }
    }
    func allowPairing(client: String, code: String, isRepair: Bool) async -> Bool {
        if let value = await settle(pairing) { return value }
        return await fallback.allowPairing(client: client, code: code, isRepair: isRepair)
    }
    func allowBulk(name: String, summary: String, count: Int) async -> Bool {
        if let value = await settle(bulk) { return value }
        return await fallback.allowBulk(name: name, summary: summary, count: count)
    }
}
#endif
