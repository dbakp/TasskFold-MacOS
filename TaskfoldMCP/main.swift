import Foundation
import AppKit
import Security

// taskfold-mcp: the helper an AI agent starts to talk to Taskfold (Phase 11.6).
//
//   taskfold-mcp --connection 7Q4-K2M
//
// Speaks MCP (JSON-RPC 2.0, one JSON object per line) on stdin/stdout and forwards tool calls to the running
// Taskfold over a Unix domain socket the app owns. It has no network access of its own and no third-party code.
// stderr carries diagnostics; stdout carries only protocol messages.

setvbuf(Darwin.stdout, nil, _IOLBF, 0)

func note(_ text: String) { FileHandle.standardError.write(Data(("taskfold-mcp: " + text + "\n").utf8)) }

// MARK: Arguments

var connectionArgument: String?
do {
    var iterator = CommandLine.arguments.dropFirst().makeIterator()
    while let argument = iterator.next() {
        if argument == "--connection" { connectionArgument = iterator.next() }
        else if argument.hasPrefix("--connection=") { connectionArgument = String(argument.dropFirst("--connection=".count)) }
        else if argument == "--help" || argument == "-h" {
            print("usage: taskfold-mcp --connection <code>\nAn MCP server (stdio) for the Taskfold app on this Mac. Create a connection in Taskfold Settings > Agents.")
            exit(0)
        }
    }
}
guard let rawCode = connectionArgument, let code = AgentCodeInput.normalized(rawCode) else {
    note("missing or invalid --connection code. Create a connection in Taskfold Settings > Agents and copy its command.")
    exit(2)
}

// MARK: The app this helper belongs to

struct HostApp {
    var url: URL
    var bundleID: String
    var version: String

    /// The helper lives at ‹App›.app/Contents/MacOS/taskfold-mcp, so the app it talks to is the one around it.
    static func locate() -> HostApp? {
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size) + 1)
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        let executable = URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath()
        let macOS = executable.deletingLastPathComponent(), contents = macOS.deletingLastPathComponent(), app = contents.deletingLastPathComponent()
        guard macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents", app.pathExtension == "app",
              let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")),
              let bundleID = info["CFBundleIdentifier"] as? String else { return nil }
        return HostApp(url: app, bundleID: bundleID, version: (info["CFBundleShortVersionString"] as? String) ?? "0")
    }
}

guard let host = HostApp.locate() else {
    note("taskfold-mcp must run from inside Taskfold.app (Contents/MacOS).")
    exit(2)
}

// MARK: Secret kept by the helper (the app keeps its own copy in the Keychain)

protocol HelperSecretStore {
    func read() -> String?
    func write(_ secret: String)
}

/// The login keychain item the helper presents on later connects. The service is per app, so an isolated test app and the
/// everyday app never share one.
struct KeychainHelperSecret: HelperSecretStore {
    let service: String, account: String
    private var query: [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account] }
    func read() -> String? {
        var q = query; q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    func write(_ secret: String) {
        let data = Data(secret.utf8)
        if SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
            var q = query; q[kSecValueData as String] = data
            q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            if SecItemAdd(q as CFDictionary, nil) != errSecSuccess { note("could not keep the pairing secret in the Keychain; Taskfold will ask again next time.") }
        }
    }
}

/// Used only when TASKFOLD_MCP_STATE_DIR is set (automated tests): a 0600 file in that folder instead of the Keychain.
struct FileHelperSecret: HelperSecretStore {
    let directory: URL, name: String
    private var file: URL { directory.appendingPathComponent(name + ".secret") }
    func read() -> String? { (try? String(contentsOf: file, encoding: .utf8)).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }
    func write(_ secret: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        FileManager.default.createFile(atPath: file.path, contents: Data(secret.utf8), attributes: [.posixPermissions: 0o600])
    }
}

let secretStore: HelperSecretStore = {
    let name = host.bundleID + "." + code
    if let directory = ProcessInfo.processInfo.environment["TASKFOLD_MCP_STATE_DIR"], !directory.isEmpty {
        return FileHelperSecret(directory: URL(fileURLWithPath: directory), name: name)
    }
    return KeychainHelperSecret(service: "com.dbakp.taskfold.mcp-helper", account: name)
}()

// MARK: Socket client

enum LinkFailure: Error { case notRunning, closed, refused(String), protocolError(String) }

final class AppLink {
    private let host: HostApp
    init(host: HostApp) { self.host = host }
    private var fd: Int32 = -1
    private var framer = MCPLineFramer()
    private var pending: [String] = []
    private var launched = false
    private let launchTimeout: TimeInterval = Double(ProcessInfo.processInfo.environment["TASKFOLD_MCP_LAUNCH_TIMEOUT"] ?? "") ?? 10
    private let mayLaunch = ProcessInfo.processInfo.environment["TASKFOLD_MCP_NO_LAUNCH"] != "1"

    var connected: Bool { fd >= 0 }

    func close() { if fd >= 0 { Darwin.close(fd); fd = -1 }; framer = MCPLineFramer(); pending = [] }

    private func connectOnce() -> Bool {
        for path in AgentSocketPath.candidates(bundleID: host.bundleID) {
            guard FileManager.default.fileExists(atPath: path), let (address, length) = AgentSocketPath.address(path) else { continue }
            let socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
            guard socketFD >= 0 else { continue }
            var noSigPipe: Int32 = 1
            setsockopt(socketFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            var copy = address
            let status = withUnsafePointer(to: &copy) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(socketFD, $0, length) } }
            if status == 0 { fd = socketFD; return true }
            Darwin.close(socketFD)
        }
        return false
    }

    /// Opens the app hidden (never activated) if it is not running, then retries for up to `launchTimeout` seconds.
    func connect() throws {
        if connected { return }
        if connectOnce() { return }
        guard mayLaunch else { throw LinkFailure.notRunning }
        if !launched {
            launched = true
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.hides = true
            configuration.addsToRecentItems = false
            let done = DispatchSemaphore(value: 0)
            NSWorkspace.shared.openApplication(at: host.url, configuration: configuration) { _, error in
                if let error { note("could not open Taskfold: \(error.localizedDescription)") }
                done.signal()
            }
            _ = done.wait(timeout: .now() + 5)
        }
        let deadline = Date().addingTimeInterval(launchTimeout)
        while Date() < deadline {
            if connectOnce() { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
        throw LinkFailure.notRunning
    }

    private func send(_ object: MCPObject) throws {
        let data = Data((MCPJSON.line(object) + "\n").utf8)
        var offset = 0
        try data.withUnsafeBytes { raw in
            while offset < data.count {
                let written = Darwin.write(fd, raw.baseAddress! + offset, data.count - offset)
                if written <= 0 { if written < 0 && errno == EINTR { continue }; throw LinkFailure.closed }
                offset += written
            }
        }
    }

    private func receive() throws -> MCPObject {
        while pending.isEmpty {
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count < 0 && errno == EINTR { continue }
            if count <= 0 { throw LinkFailure.closed }
            pending.append(contentsOf: framer.append(Data(chunk[0..<count])))
            if framer.overflowed { throw LinkFailure.protocolError("The reply from Taskfold was too large.") }
        }
        guard let reply = MCPJSON.object(from: pending.removeFirst()) else { throw LinkFailure.protocolError("Taskfold sent an unreadable reply.") }
        return reply
    }

    func request(_ object: MCPObject) throws -> MCPObject { try send(object); return try receive() }
}

let link = AppLink(host: host)
var paired = false

func message(from reply: MCPObject) -> String { (reply["message"] as? String) ?? "Taskfold refused the request." }

/// Connects, launches Taskfold if needed, and presents the code (and the secret, once there is one).
func pair(clientName: String) throws {
    try link.connect()
    let reply = try link.request(AgentWire.hello(code: code, secret: secretStore.read(), client: clientName))
    guard reply["ok"] as? Bool == true else { link.close(); throw LinkFailure.refused(message(from: reply)) }
    if let secret = reply["secret"] as? String, !secret.isEmpty { secretStore.write(secret) }
    paired = true
}

func callApp(tool: String, arguments: MCPObject, client: MCPServer.ClientInfo) -> MCPToolOutcome {
    for attempt in 0..<2 {
        do {
            if !paired { try pair(clientName: client.name) }
            let reply = try link.request(AgentWire.call(tool: tool, arguments: arguments))
            if reply["ok"] as? Bool == true { return .text((reply["text"] as? String) ?? "") }
            if let reason = reply["reason"] as? String, reason == AgentWire.Reason.notPaired { paired = false; if attempt == 0 { continue } }
            return .failure(message(from: reply))
        } catch LinkFailure.notRunning {
            return .failure("Taskfold isn't running. Open Taskfold and try again.")
        } catch LinkFailure.refused(let text) {
            return .failure(text)
        } catch LinkFailure.protocolError(let text) {
            link.close(); paired = false
            return .failure(text)
        } catch {
            // The app quit or the socket dropped: start again once.
            link.close(); paired = false
            if attempt == 1 { return .failure("Taskfold isn't running. Open Taskfold and try again.") }
        }
    }
    return .failure("Taskfold isn't running. Open Taskfold and try again.")
}

// MARK: MCP over stdio

let server = MCPServer(serverVersion: host.version) { tool, arguments, client in callApp(tool: tool, arguments: arguments, client: client) }
var inputFramer = MCPLineFramer()
let input = FileHandle.standardInput
let output = FileHandle.standardOutput

while true {
    let data = input.availableData
    if data.isEmpty { break }
    for line in inputFramer.append(data) {
        if let response = server.handle(line: line) { output.write(Data((response + "\n").utf8)) }
    }
    if inputFramer.overflowed { note("a message was too large and was dropped."); break }
}
link.close()
