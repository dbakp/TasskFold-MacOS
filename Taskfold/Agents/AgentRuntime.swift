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

// MARK: - Runtime

/// What an Undo did.
enum AgentUndoResult: Equatable {
    case undone
    case unavailable(String)
}

@MainActor @Observable final class AgentRuntime {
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
    /// Connections that have a secret, so have been paired (a registered connection waits for its first helper until then).
    private(set) var pairedIDs = Set<String>()
    /// Row attribution: the agent writes of the last day (see `attribution(for:)`).
    private(set) var attributionByTask: [String: AgentAttribution] = [:]
    /// The Connect sheet registers a code before the helper uses it. An unknown code is refused with no prompt.
    @ObservationIgnored var allowsUnregisteredCodes = false

    @ObservationIgnored var limits = AgentRateLimits()
    @ObservationIgnored var now: () -> Date = { Date() }
    @ObservationIgnored var secrets: AgentSecretStoring = KeychainAgentSecrets()
    @ObservationIgnored var prompts: AgentPrompting = PanelAgentPrompts()
    /// How long a helper waits for the person to answer a pairing question before it is told to try again.
    @ObservationIgnored var approvalWait: TimeInterval = 45
    @ObservationIgnored private var state: AgentStateStoring = FileAgentState()
    @ObservationIgnored private var server: AgentSocketServer?
    @ObservationIgnored private var terminationSource: DispatchSourceSignal?
    @ObservationIgnored private(set) var socketPath: String?
    @ObservationIgnored weak var store: Store?
    @ObservationIgnored weak var workspace: Workspace?

    // Pairing questions are scarce: one at a time, a pause after a refusal, and a ceiling per ten minutes.
    @ObservationIgnored private var approvals: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var approved: [String: (secret: String, at: Date)] = [:]
    @ObservationIgnored private var declinedUntil: [String: Date] = [:]
    @ObservationIgnored private var promptTimes: [Date] = []
    static let declineCooldown: TimeInterval = 60
    static let promptCeiling = 5
    static let approvedSecretLifetime: TimeInterval = 600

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
            let pairing = value("--agents-pairing"), bulk = value("--agents-bulk")
            if pairing != nil || bulk != nil { prompts = AutomaticAgentPrompts(pairing: AutomaticAgentPrompts.answer(pairing), bulk: AutomaticAgentPrompts.answer(bulk)) }
            if let wait = value("--agents-approval-wait").flatMap(Double.init) { approvalWait = wait }
            if arguments.contains("--agents-allow-unregistered-codes") { allowsUnregisteredCodes = true }
            // `--agents-register=CODE[:scope+scope][,CODE…]`: what the Connect sheet does, without the sheet. Scopes: read, add, change, complete.
            let loaded = state.load()
            settings = loaded.settings
            for item in (value("--agents-register") ?? "").split(separator: ",") {
                let parts = item.split(separator: ":", maxSplits: 1).map(String.init)
                guard let code = parts.first.flatMap(AgentConnection.normalizedPairingCode) else { continue }
                var scopes = AgentConnection.defaultScopes
                if parts.count > 1 {
                    scopes = Set(parts[1].split(separator: "+").compactMap { name -> AutomationScope? in
                        switch name { case "read": return .read; case "add": return .create; case "change": return .update; case "complete": return .complete; default: return nil }
                    })
                }
                upsert(AgentConnection(id: code, displayName: "Claude Desktop", kind: .claudeDesktop, scopes: scopes, createdAt: now()))
            }
            if let threshold = value("--agents-bulk-threshold").flatMap(Int.init) { settings.bulkThreshold = threshold }
            refreshDerived()
            if arguments.contains("--agents-no-socket") { return }
        } else if arguments.contains("--uitesting") || arguments.contains("--preview") || arguments.contains(where: { $0.hasPrefix("--capture") }) {
            return   // other fixture launches never open a socket
        }
        #endif
        if !Self.isFixture {
            let loaded = state.load()
            settings = loaded.settings; connections = loaded.connections; log = loaded.log.pruned(now: now(), days: loaded.settings.retentionDays)
            refreshDerived()
        }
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

    /// Fixture launches that show the Agents tab without the socket (`--agents-no-socket`) and tests build a runtime from state.
    func load(_ persisted: AgentPersistedState, store: AgentStateStoring? = nil) {
        if let store { state = store }
        settings = persisted.settings; connections = persisted.connections; log = persisted.log
        refreshDerived()
    }

    // MARK: State

    private func refreshDerived() {
        pairedIDs = Set(connections.filter { secrets.secret(for: $0.secretReference) != nil }.map(\.id))
        attributionByTask = log.attributions(now: now(), windowHours: settings.attributionHours)
    }

    private func persist() {
        log = log.pruned(now: now(), days: settings.retentionDays)
        state.save(AgentPersistedState(settings: settings, connections: connections, log: log))
        refreshDerived()
    }

    func updateSettings(_ change: (inout AgentSettings) -> Void) { change(&settings); persist() }
    func connection(id: String) -> AgentConnection? { connections.first { $0.id == id } }

    /// Creates or replaces a connection the person set up (the Connect sheet, Edit…). A replaced one keeps its history.
    func upsert(_ connection: AgentConnection) {
        if let index = connections.firstIndex(where: { $0.id == connection.id }) {
            var merged = connection
            merged.lastUsedAt = connections[index].lastUsedAt
            merged.paused = connection.paused
            connections[index] = merged
        } else {
            connections.append(connection)
        }
        persist()
    }

    func update(connection id: String, _ change: (inout AgentConnection) -> Void) {
        guard let index = connections.firstIndex(where: { $0.id == id }) else { return }
        change(&connections[index]); persist()
    }

    func pause(_ id: String) { update(connection: id) { $0.paused = true } }
    func resume(_ id: String) { let date = now(); update(connection: id) { $0.resume(now: date) } }

    /// Removes the connection and its Keychain secret: the helper that held the secret is refused from now on.
    func remove(connection id: String) {
        guard let existing = connection(id: id) else { return }
        secrets.remove(existing.secretReference)
        connections.removeAll { $0.id == id }
        approved[id] = nil; approvals[id]?.cancel()
        persist()
    }

    /// Cancels a Connect sheet: a connection nobody has used yet disappears again.
    func discardUnpaired(_ id: String) {
        guard let existing = connection(id: id), !pairedIDs.contains(id), existing.lastUsedAt == nil else { return }
        remove(connection: id)
    }

    func append(_ entry: AgentActivityEntry) { log.append(entry); persist() }

    func markUndone(_ entryID: UUID) {
        guard let index = log.entries.firstIndex(where: { $0.id == entryID }) else { return }
        log.entries[index].undoneAt = now(); persist()
    }

    // MARK: Attribution

    /// The agent that wrote this task within the attribution window, for the row's meta line.
    func attribution(for taskID: String) -> AgentAttribution? {
        guard settings.attributionHours > 0, let value = attributionByTask[taskID],
              now().timeIntervalSince(value.time) <= Double(settings.attributionHours) * 3_600 else { return nil }
        return value
    }

    /// "Added by Claude Desktop" in the details popover: the entry that created the task, while it is still in the log.
    func addedBy(taskID: String) -> (entry: AgentActivityEntry, name: String)? {
        guard let entry = log.addedBy(taskID: taskID), entry.undoneAt == nil else { return nil }
        let name = connection(id: entry.connectionID)?.displayName ?? entry.connectionName
        return (entry, name)
    }

    // MARK: Requests

    func handle(session: AgentSocketSession, request: MCPObject) async -> MCPObject {
        switch request["op"] as? String {
        case "hello": return await hello(session: session, request: request)
        case "call": return await call(session: session, request: request)
        case "fixture_state" where Self.isFixture:
            // DEBUG fixtures only: lets an automated test read the activity log without touching the app's container.
            let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(AgentPersistedState(settings: settings, connections: connections, log: log)),
                  let object = MCPJSON.object(from: data) else { return AgentWire.refusal(AgentWire.Reason.failed, "No state.") }
            return ["ok": true, "state": object]
        case "fixture_undo" where Self.isFixture:
            // DEBUG fixtures only: Undo as the log window's button does it. `entry` is an entry id.
            guard let id = (request["entry"] as? String).flatMap(UUID.init(uuidString:)) else { return AgentWire.refusal(AgentWire.Reason.invalid, "No entry.") }
            switch undo(id) {
            case .undone: return ["ok": true, "undone": true]
            case .unavailable(let message): return ["ok": true, "undone": false, "message": message]
            }
        case "fixture_undo_all" where Self.isFixture:
            // The newest session of one connection, as “Undo All” does it.
            guard let code = request["connection"] as? String, let session = log.sessions().first(where: { $0.connectionID == code }) else { return AgentWire.refusal(AgentWire.Reason.invalid, "No session.") }
            let result = undoAll(sessionID: session.id)
            return ["ok": true, "undone": result.undone, "kept": result.kept]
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

    func hello(session: AgentSocketSession, request: MCPObject) async -> MCPObject {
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
            // No secret: the first time this connection is used, or the helper lost it (or this is another copy of the command).
            return await pair(code: code, client: client, session: session, existing: existing)
        }
        guard allowsUnregisteredCodes else {
            return AgentWire.refusal(AgentWire.Reason.unknownCode, "Taskfold doesn’t know this connection. Create it in Settings ▸ Agents.")
        }
        if presented != nil { return AgentWire.refusal(AgentWire.Reason.badSecret, "Taskfold couldn’t verify this connection. Remove it in Settings ▸ Agents and connect again.") }
        return await pair(code: code, client: client, session: session, existing: nil)
    }

    private func pair(code: String, client: String, session: AgentSocketSession, existing: AgentConnection?) async -> MCPObject {
        let date = now()
        let name = existing?.displayName ?? client
        // The person already said yes, but the helper that asked had given up waiting: hand over the secret now, without a second question.
        approved = approved.filter { date.timeIntervalSince($0.value.at) < Self.approvedSecretLifetime }
        if let granted = approved.removeValue(forKey: code) {
            session.connectionID = code
            return ["ok": true, "secret": granted.secret]
        }
        if let until = declinedUntil[code], until > date {
            return AgentWire.refusal(AgentWire.Reason.declined, "‘\(name)’ was declined in Taskfold a moment ago, so it was not approved.")
        }
        var question = approvals[code]
        if question == nil {
            promptTimes = promptTimes.filter { date.timeIntervalSince($0) < 600 }
            guard approvals.isEmpty, promptTimes.count < Self.promptCeiling else {
                return AgentWire.refusal(AgentWire.Reason.busy, "Taskfold is already asking about a connection. Try again in a minute.")
            }
            promptTimes.append(date)
            let isRepair = existing?.lastUsedAt != nil
            let task = Task { @MainActor [weak self] in
                guard let self else { return }
                let allowed = await self.prompts.allowPairing(client: name, code: code, isRepair: isRepair)
                self.finishPairing(code: code, allowed: allowed, client: client)
                self.approvals[code] = nil
            }
            approvals[code] = task
            question = task
        }
        // The helper waits here, not the main thread: the question is a panel, every window stays usable.
        let answered = await Self.race(question!, within: approvalWait)
        if !answered {
            return AgentWire.refusal(AgentWire.Reason.waiting, "Waiting for you to approve ‘\(name)’ in Taskfold. Open Taskfold, answer the question there, then try again.")
        }
        if let granted = approved.removeValue(forKey: code) {
            session.connectionID = code
            return ["ok": true, "secret": granted.secret]
        }
        return AgentWire.refusal(AgentWire.Reason.declined, "‘\(name)’ was declined in Taskfold, so it was not approved.")
    }

    /// True when `task` finished before `seconds` passed.
    private static func race(_ task: Task<Void, Never>, within seconds: TimeInterval) async -> Bool {
        // A task group would wait for the unfinished question before returning, so race two plain tasks on the main actor.
        final class Gate { var open = true }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let gate = Gate()
            Task { @MainActor in
                await task.value
                if gate.open { gate.open = false; continuation.resume(returning: true) }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(max(seconds, 0)))
                if gate.open { gate.open = false; continuation.resume(returning: false) }
            }
        }
    }

    private func finishPairing(code: String, allowed: Bool, client: String) {
        let date = now()
        guard allowed, settings.mainSwitch else {
            declinedUntil[code] = date.addingTimeInterval(Self.declineCooldown)
            return
        }
        let secret = newSecret()
        if let existing = connection(id: code) {
            secrets.set(secret, for: existing.secretReference)
            update(connection: code) { $0.markUsed(at: date) }
        } else {
            let kind: AgentKind = client.lowercased().contains("claude code") ? .claudeCode : client.lowercased().contains("claude") ? .claudeDesktop : .other
            let created = AgentConnection(id: code, displayName: client, kind: kind, createdAt: date, lastUsedAt: date)
            secrets.set(secret, for: created.secretReference)
            connections.append(created); persist()
        }
        refreshDerived()
        approved[code] = (secret, date)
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
        let outcome = await AgentToolRunner(runtime: self, connection: connection).run(tool, arguments: arguments)
        switch outcome {
        case .success(let text):
            update(connection: id) { $0.markUsed(at: now()) }
            return AgentWire.success(text: text)
        case .refused(let reason, let message):
            return AgentWire.refusal(reason, message)
        }
    }

    /// Asks the person when a request changes more tasks than the threshold. False means “Don’t Allow” (or no answer in time).
    func confirmBulk(connection: AgentConnection, summary: String, count: Int) async -> Bool {
        await prompts.allowBulk(name: connection.shortName, summary: summary, count: count)
    }
}
