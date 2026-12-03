import Foundation

// The Unix domain socket the running Taskfold owns for the `taskfold-mcp` helper (Phase 11.6).
//
// - The socket file is mode 0600 inside a folder only this user can enter, and every peer's user id is checked, so another
//   macOS user can never reach it.
// - One thread per helper connection reads newline-delimited JSON and asks `handler` (which hops to the main actor) for the reply.
// - Nothing here knows about tasks. Pairing, scopes and tools are in `AgentRuntime`.

/// Per-socket state the handler can read and write between requests.
final class AgentSocketSession: @unchecked Sendable {
    var connectionID: String?
    let id = UUID()
}

final class AgentSocketServer: @unchecked Sendable {
    typealias Handler = @Sendable (AgentSocketSession, MCPObject) async -> MCPObject

    static let maxClients = 8

    let path: String
    private let handler: Handler
    private var listener: Int32 = -1
    private let lock = NSLock()
    private var clients = Set<Int32>()
    private var stopping = false

    init(path: String, handler: @escaping Handler) { self.path = path; self.handler = handler }

    enum StartFailure: Error, CustomStringConvertible {
        case pathTooLong(String), inUse(String), system(String)
        var description: String {
            switch self {
            case .pathTooLong(let path): return "Socket path is too long (\(path.utf8.count) > \(AgentSocketPath.maxLength)): \(path)"
            case .inUse(let path): return "Another Taskfold is already listening on \(path)"
            case .system(let text): return text
            }
        }
    }

    func start() throws {
        guard let (address, length) = AgentSocketPath.address(path) else { throw StartFailure.pathTooLong(path) }
        let directory = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // A live listener means another instance of this app owns the path; a dead file is removed.
        if FileManager.default.fileExists(atPath: path) {
            if Self.canConnect(path) { throw StartFailure.inUse(path) }
            unlink(path)
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw StartFailure.system("socket() failed: \(String(cString: strerror(errno)))") }
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        let oldMask = umask(0o177)
        var copy = address
        let bound = withUnsafePointer(to: &copy) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) } }
        let bindError = errno
        umask(oldMask)
        guard bound == 0 else { close(fd); throw StartFailure.system("bind() failed: \(String(cString: strerror(bindError)))") }
        chmod(path, 0o600)
        guard listen(fd, 8) == 0 else { close(fd); unlink(path); throw StartFailure.system("listen() failed: \(String(cString: strerror(errno)))") }
        listener = fd
        Thread.detachNewThread { [self] in acceptLoop(fd) }
    }

    func stop() {
        lock.lock(); stopping = true; let open = clients; clients = []; lock.unlock()
        if listener >= 0 { shutdown(listener, SHUT_RDWR); close(listener); listener = -1; unlink(path) }
        for fd in open { shutdown(fd, SHUT_RDWR) }
    }

    private static func canConnect(_ path: String) -> Bool {
        guard let (address, length) = AgentSocketPath.address(path) else { return false }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var copy = address
        return withUnsafePointer(to: &copy) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, length) } } == 0
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 { if errno == EINTR { continue }; return }
            lock.lock(); let refuse = stopping || clients.count >= Self.maxClients; if !refuse { clients.insert(client) }; lock.unlock()
            var uid: uid_t = 0, gid: gid_t = 0
            guard !refuse, getpeereid(client, &uid, &gid) == 0, uid == geteuid() else { close(client); lock.lock(); clients.remove(client); lock.unlock(); continue }
            var noSigPipe: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            Thread.detachNewThread { [self] in serve(client) }
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd); lock.lock(); clients.remove(fd); lock.unlock() }
        let session = AgentSocketSession()
        var framer = MCPLineFramer(maxLine: 1024 * 1024)
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(fd, &chunk, chunk.count)
            if count < 0 && errno == EINTR { continue }
            if count <= 0 { return }
            let lines = framer.append(Data(chunk[0..<count]))
            if framer.overflowed { _ = write(fd, AgentWire.refusal(AgentWire.Reason.invalid, "That message was too large.")); return }
            for line in lines {
                let reply: MCPObject
                if let request = MCPJSON.object(from: line) {
                    reply = respond(session: session, request: request)
                } else {
                    reply = AgentWire.refusal(AgentWire.Reason.invalid, "Taskfold couldn't read that message.")
                }
                if !write(fd, reply) { return }
            }
        }
    }

    /// Blocks this connection's thread while the main actor works; other connections keep their own threads.
    private func respond(session: AgentSocketSession, request: MCPObject) -> MCPObject {
        final class Box: @unchecked Sendable { var value: MCPObject = [:] }
        let box = Box(), done = DispatchSemaphore(value: 0), handler = self.handler
        Task { box.value = await handler(session, request); done.signal() }
        done.wait()
        return box.value
    }

    private func write(_ fd: Int32, _ object: MCPObject) -> Bool {
        let data = Data((MCPJSON.line(object) + "\n").utf8)
        var offset = 0
        return data.withUnsafeBytes { raw in
            while offset < data.count {
                let written = Darwin.write(fd, raw.baseAddress! + offset, data.count - offset)
                if written <= 0 { if written < 0 && errno == EINTR { continue }; return false }
                offset += written
            }
            return true
        }
    }
}
