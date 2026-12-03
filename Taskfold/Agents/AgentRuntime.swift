import Foundation
import AppKit
import Security

// Taskfold for AI agents (Phase 11.6): the platform layer around `Core/AgentAccess.swift`.
//
// Core decides what a connection may do. This file owns the things Core leaves to the platform: the socket and who may open
// it, pairing (the native alert and the per-connection secret in the Keychain), the persisted connections, settings and
// activity log, the bulk-change prompt, and the dispatch of each tool call. The tools themselves are in `AgentTools.swift`.

// MARK: - Secrets

protocol AgentSecretStoring: AnyObject {
    func secret(for reference: String) -> String?
    func set(_ secret: String, for reference: String)
    func remove(_ reference: String)
}

/// Fixture runs and unit tests: nothing is written anywhere.
final class MemoryAgentSecrets: AgentSecretStoring {
    private var values: [String: String] = [:]
    func secret(for reference: String) -> String? { values[reference] }
    func set(_ secret: String, for reference: String) { values[reference] = secret }
    func remove(_ reference: String) { values[reference] = nil }
}

/// The per-connection secret lives in the Keychain, as the session does: the data-protection keychain when the build has a
/// keychain access group, otherwise the login keychain (an unsigned or ad hoc build).
final class KeychainAgentSecrets: AgentSecretStoring {
    private let service: String
    init(service: String = "com.dbakp.taskfold.agent." + (Bundle.main.bundleIdentifier ?? "app")) { self.service = service }

    private func query(_ reference: String, protected: Bool) -> [String: Any] {
        var value: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: reference]
        if protected { value[kSecUseDataProtectionKeychain as String] = true }
        return value
    }
    func secret(for reference: String) -> String? {
        for protected in [true, false] {
            var q = query(reference, protected: protected); q[kSecReturnData as String] = true
            var result: CFTypeRef?
            if SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data, let text = String(data: data, encoding: .utf8) { return text }
        }
        return nil
    }
    func set(_ secret: String, for reference: String) {
        remove(reference)
        let data = Data(secret.utf8)
        for protected in [true, false] {
            var q = query(reference, protected: protected)
            q[kSecValueData as String] = data
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            if SecItemAdd(q as CFDictionary, nil) == errSecSuccess { return }
        }
    }
    func remove(_ reference: String) {
        for protected in [true, false] { SecItemDelete(query(reference, protected: protected) as CFDictionary) }
    }
}

// MARK: - Persistence

struct AgentPersistedState: Codable, Equatable {
    var settings = AgentSettings()
    var connections: [AgentConnection] = []
    var log = AgentActivityLog()
}

protocol AgentStateStoring: AnyObject {
    func load() -> AgentPersistedState
    func save(_ state: AgentPersistedState)
}

final class MemoryAgentState: AgentStateStoring {
    var state: AgentPersistedState
    init(_ state: AgentPersistedState = AgentPersistedState()) { self.state = state }
    func load() -> AgentPersistedState { state }
    func save(_ state: AgentPersistedState) { self.state = state }
}

/// One JSON file in Application Support, readable by this user only. The log stays on this Mac.
final class FileAgentState: AgentStateStoring {
    let url: URL
    init(url: URL? = nil) {
        self.url = url ?? (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Taskfold", isDirectory: true).appendingPathComponent("Agents.json"))
    }
    func load() -> AgentPersistedState {
        guard let data = try? Data(contentsOf: url), let state = try? Self.decoder.decode(AgentPersistedState.self, from: data) else { return AgentPersistedState() }
        return state
    }
    func save(_ state: AgentPersistedState) {
        guard let data = try? Self.encoder.encode(state) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        chmod(url.path, 0o600)
    }
    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }()
    private static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()
}

// MARK: - Prompts

/// The two questions Taskfold asks the user on an agent's behalf. A fixture run can answer them without a person.
@MainActor protocol AgentPrompting {
    func allowPairing(client: String, code: String, isRepair: Bool) -> Bool
    func allowBulk(name: String, summary: String, count: Int) -> Bool
}

@MainActor struct AlertAgentPrompts: AgentPrompting {
    func allowPairing(client: String, code: String, isRepair: Bool) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "‘\(client)’ wants to use Taskfold"
        alert.informativeText = "Code \(code)\n\nIt will be able to read your tasks and add new ones, in every project except shared ones. What an agent reads is sent to that agent’s own service. You can change this, or remove it, in Settings ▸ Agents."
            + (isRepair ? "\n\nThis connection was set up before. Allow it again only if you started it." : "")
        // The first button answers Return, so the safe answer is the default: a keystroke can never allow a connection.
        alert.addButton(withTitle: "Don’t Allow")
        alert.addButton(withTitle: "Allow")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    func allowBulk(name: String, summary: String, count: Int) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "‘\(name)’ wants to \(summary)"
        alert.informativeText = "That is \(count) tasks in one request. You can undo it from Edit ▸ Undo."
        alert.addButton(withTitle: "Don’t Allow")
        alert.addButton(withTitle: "Allow")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }
}

/// DEBUG fixtures only (`--agents-pairing=allow|deny`, `--agents-bulk=allow|deny`): an automated test answers for the user.
@MainActor struct AutomaticAgentPrompts: AgentPrompting {
    let pairing: Bool?
    let bulk: Bool?
    let fallback = AlertAgentPrompts()
    func allowPairing(client: String, code: String, isRepair: Bool) -> Bool { pairing ?? fallback.allowPairing(client: client, code: code, isRepair: isRepair) }
    func allowBulk(name: String, summary: String, count: Int) -> Bool { bulk ?? fallback.allowBulk(name: name, summary: summary, count: count) }
}

// MARK: - Runtime

@MainActor final class AgentRuntime {
    static let shared = AgentRuntime()

    /// Isolated test launches (`--agents-fixture`) keep everything in memory and have the switch on.
    nonisolated static var isFixture: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--agents-fixture")
        #else
        return false
        #endif
    }

    private(set) var settings = AgentSettings()
    private(set) var connections: [AgentConnection] = []
    private(set) var log = AgentActivityLog()
    /// Step 11.7's Connect sheet creates a code before the helper uses it and registers it here. Until that sheet exists,
    /// any well-formed code may ask for a connection: the user still has to press Allow.
    var allowsUnregisteredCodes = true
    private(set) var pendingCodes = Set<String>()

    var limits = AgentRateLimits()
    var now: () -> Date = { Date() }
    var secrets: AgentSecretStoring = KeychainAgentSecrets()
    var prompts: AgentPrompting = AlertAgentPrompts()
    private var state: AgentStateStoring = FileAgentState()
    private var server: AgentSocketServer?
    private var terminationSource: DispatchSourceSignal?
    private(set) var socketPath: String?
    weak var store: Store?
    weak var workspace: Workspace?

    // Pairing prompts are scarce: one at a time, a pause after a refusal, and a ceiling per ten minutes.
    private var pairingInProgress = false
    private var declinedUntil: [String: Date] = [:]
    private var promptTimes: [Date] = []
    static let declineCooldown: TimeInterval = 60
    static let promptCeiling = 5

    init() {}

    // MARK: Start

    /// Starts the socket. Safe to call once, from app launch.
    func start(store: Store, workspace: Workspace) {
        self.store = store; self.workspace = workspace
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        func value(_ name: String) -> String? { arguments.first { $0.hasPrefix(name + "=") }.map { String($0.dropFirst(name.count + 1)) } }
        if Self.isFixture {
            let on = value("--agents-main-switch") != "off"
            self.state = MemoryAgentState(AgentPersistedState(settings: AgentSettings(mainSwitch: on), connections: [], log: AgentActivityLog()))
            // A probe stopped with `kill -TERM` takes its socket file with it.
            signal(SIGTERM, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.server?.stop() }; exit(0) }
            source.resume()
            terminationSource = source
            secrets = MemoryAgentSecrets()
            let pairing = value("--agents-pairing").map { $0 == "allow" }, bulk = value("--agents-bulk").map { $0 == "allow" }
            if pairing != nil || bulk != nil { prompts = AutomaticAgentPrompts(pairing: pairing, bulk: bulk) }
            if arguments.contains("--agents-require-registered-codes") { allowsUnregisteredCodes = false }
            if let pending = value("--agents-pending-code").flatMap(AgentConnection.normalizedPairingCode) { registerPendingCode(pending) }
        } else if arguments.contains("--uitesting") || arguments.contains("--preview") || arguments.contains(where: { $0.hasPrefix("--capture") }) {
            return   // other fixture launches never open a socket
        }
        #endif
        let loaded = state.load()
        settings = loaded.settings; connections = loaded.connections; log = loaded.log.pruned(now: now(), days: loaded.settings.retentionDays)
        let bundleID = Bundle.main.bundleIdentifier ?? "com.dbakp.taskfold.mac"
        let sandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
        let path = AgentSocketPath.listeningPath(bundleID: bundleID, sandboxed: sandboxed)
        let server = AgentSocketServer(path: path) { [weak self] session, request in
            return await self?.handle(session: session, request: request) ?? AgentWire.refusal(AgentWire.Reason.failed, "Taskfold is shutting down.")
        }
        do {
            try server.start()
            self.server = server; socketPath = path
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.server?.stop() }
            }
        } catch {
            NSLog("Taskfold agents: could not open the helper socket: \(error)")
        }
    }

    // MARK: State

    private func persist() {
        log = log.pruned(now: now(), days: settings.retentionDays)
        state.save(AgentPersistedState(settings: settings, connections: connections, log: log))
    }

    func updateSettings(_ change: (inout AgentSettings) -> Void) { change(&settings); persist() }
    func connection(id: String) -> AgentConnection? { connections.first { $0.id == id } }
    func registerPendingCode(_ code: String) { pendingCodes.insert(code) }

    func update(connection id: String, _ change: (inout AgentConnection) -> Void) {
        guard let index = connections.firstIndex(where: { $0.id == id }) else { return }
        change(&connections[index]); persist()
    }
    func remove(connection id: String) {
        guard let existing = connection(id: id) else { return }
        secrets.remove(existing.secretReference)
        connections.removeAll { $0.id == id }; persist()
    }
    func append(_ entry: AgentActivityEntry) { log.append(entry); persist() }

    // MARK: Requests

    func handle(session: AgentSocketSession, request: MCPObject) async -> MCPObject {
        switch request["op"] as? String {
        case "hello": return hello(session: session, request: request)
        case "call": return await call(session: session, request: request)
        case "fixture_state" where Self.isFixture:
            // DEBUG fixtures only: lets an automated test read the activity log without touching the app's container.
            let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(AgentPersistedState(settings: settings, connections: connections, log: log)),
                  let object = MCPJSON.object(from: data) else { return AgentWire.refusal(AgentWire.Reason.failed, "No state.") }
            return ["ok": true, "state": object]
        default: return AgentWire.refusal(AgentWire.Reason.invalid, "Taskfold didn’t understand that request.")
        }
    }

    // MARK: Pairing

    private func newSecret() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess { bytes = (0..<32).map { _ in UInt8.random(in: 0...255) } }
        return Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private func sameSecret(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var difference = x.count ^ y.count
        for index in 0..<max(x.count, y.count) { difference |= Int((index < x.count ? x[index] : 0) ^ (index < y.count ? y[index] : 0)) }
        return difference == 0
    }

    func hello(session: AgentSocketSession, request: MCPObject) -> MCPObject {
        session.connectionID = nil
        // Switch off: no prompt, no detail. The agent is told why.
        guard settings.mainSwitch else { return AgentWire.refusal(AgentWire.Reason.switchOff, AgentDenial.mainSwitchOff.message) }
        guard let code = (request["code"] as? String).flatMap(AgentConnection.normalizedPairingCode) else {
            return AgentWire.refusal(AgentWire.Reason.badCode, "That connection code isn’t valid. Copy the command again from Taskfold Settings ▸ Agents.")
        }
        let client = AgentWire.cleanClientName((request["client"] as? String) ?? "")
        let presented = (request["secret"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let date = now()

        if var existing = connection(id: code) {
            if existing.shouldAutoPause(now: date) { update(connection: code) { $0.paused = true }; existing.paused = true }
            if existing.paused { return AgentWire.refusal(AgentWire.Reason.paused, AgentDenial.paused.message) }
            if let presented {
                guard let stored = secrets.secret(for: existing.secretReference), sameSecret(presented, stored) else {
                    return AgentWire.refusal(AgentWire.Reason.badSecret, "Taskfold couldn’t verify this connection. Remove it in Settings ▸ Agents and connect again.")
                }
                session.connectionID = code
                return ["ok": true]
            }
            // A known code with no secret: the helper lost it (or this is another copy of the command). Ask again.
            return pair(code: code, client: client, session: session, existing: existing)
        }
        guard allowsUnregisteredCodes || pendingCodes.contains(code) else {
            return AgentWire.refusal(AgentWire.Reason.unknownCode, "Taskfold doesn’t know this connection. Create it in Settings ▸ Agents.")
        }
        if presented != nil { return AgentWire.refusal(AgentWire.Reason.badSecret, "Taskfold couldn’t verify this connection. Remove it in Settings ▸ Agents and connect again.") }
        return pair(code: code, client: client, session: session, existing: nil)
    }

    private func pair(code: String, client: String, session: AgentSocketSession, existing: AgentConnection?) -> MCPObject {
        let date = now()
        if let until = declinedUntil[code], until > date {
            return AgentWire.refusal(AgentWire.Reason.declined, "This connection was declined in Taskfold a moment ago.")
        }
        promptTimes = promptTimes.filter { date.timeIntervalSince($0) < 600 }
        guard !pairingInProgress, promptTimes.count < Self.promptCeiling else {
            return AgentWire.refusal(AgentWire.Reason.busy, "Taskfold is already asking about a connection. Try again in a minute.")
        }
        pairingInProgress = true; promptTimes.append(date)
        defer { pairingInProgress = false }
        guard prompts.allowPairing(client: client, code: code, isRepair: existing != nil) else {
            declinedUntil[code] = now().addingTimeInterval(Self.declineCooldown)
            return AgentWire.refusal(AgentWire.Reason.declined, "You declined this connection in Taskfold.")
        }
        let secret = newSecret()
        if let existing {
            secrets.set(secret, for: existing.secretReference)
            update(connection: code) { $0.markUsed(at: date) }
        } else {
            let kind: AgentKind = client.lowercased().contains("claude code") ? .claudeCode : client.lowercased().contains("claude") ? .claudeDesktop : .other
            let created = AgentConnection(id: code, displayName: client, kind: kind, createdAt: date, lastUsedAt: date)
            secrets.set(secret, for: created.secretReference)
            connections.append(created); persist()
        }
        pendingCodes.remove(code)
        session.connectionID = code
        return ["ok": true, "secret": secret]
    }

    // MARK: Calls

    private func call(session: AgentSocketSession, request: MCPObject) async -> MCPObject {
        guard let id = session.connectionID, let current = connection(id: id) else {
            return AgentWire.refusal(AgentWire.Reason.notPaired, "This connection isn’t paired yet.")
        }
        guard let name = request["tool"] as? String, let tool = AgentTool(rawValue: name), MCPToolCatalog.names.contains(name) else {
            return AgentWire.refusal(AgentWire.Reason.invalid, "Unknown tool.")
        }
        var connection = current
        connection.applyAutoPause(now: now())
        if connection.paused != current.paused { update(connection: id) { $0.paused = true } }
        let arguments = request["arguments"] as? MCPObject ?? [:]
        let outcome = AgentToolRunner(runtime: self, connection: connection).run(tool, arguments: arguments)
        switch outcome {
        case .success(let text):
            update(connection: id) { $0.markUsed(at: now()) }
            return AgentWire.success(text: text)
        case .refused(let reason, let message):
            return AgentWire.refusal(reason, message)
        }
    }

    /// Asks the person when a request changes more tasks than the threshold. False means "Don’t Allow".
    func confirmBulk(connection: AgentConnection, summary: String, count: Int) -> Bool {
        prompts.allowBulk(name: connection.shortName, summary: summary, count: count)
    }
}
