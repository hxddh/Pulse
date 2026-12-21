import Darwin
import Foundation

/// Local-only 0600 Unix domain socket (`AF_UNIX` `SOCK_STREAM`) linking
/// `pulse-hook` directly to the running Pulse app.
///
/// Uses POSIX sockets directly (zero `CFSocket`/`NWConnection`, zero network
/// access, zero AppKit). If Pulse is not running, connecting fails in under
/// 1 ms and `pulse-hook` falls back cleanly to passive observation.
package enum PulseSocket {
    package static let fileName = "pulse.sock"

    /// Default socket path beside `events.tsv` (honours `PULSE_HOME`).
    /// macOS caps `sockaddr_un.sun_path` at 104 bytes; when a test directory's
    /// path exceeds 96 bytes, hash it to a short socket path in temp storage so
    /// tests and long home directories never fail with `ENAMETOOLONG`.
    package static func path(in directory: URL? = nil) -> String {
        let dir = directory ?? EventLog.directory
        let preferred = dir.appendingPathComponent(fileName).path
        if preferred.utf8.count <= 96 { return preferred }
        let digest = SessionKey.stableHash(preferred)
        return (NSTemporaryDirectory() as NSString).appendingPathComponent("pulse-\(digest).sock")
    }

    /// Encode `path` into a `sockaddr_un`. Returns nil if it does not fit.
    fileprivate static func makeAddress(_ path: String) -> (sockaddr_un, socklen_t)? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < maxLen else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, b) in bytes.enumerated() { buf[i] = b }
        }
        let len = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + bytes.count + 1)
        return (addr, len)
    }

    fileprivate static func disableSigPipe(_ fd: Int32) {
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    fileprivate static func writeAll(_ fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var sent = 0
            while sent < data.count {
                let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                if n > 0 {
                    sent += n
                } else if n < 0, errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    /// Read a single newline-delimited line from `fd` with a `poll` timeout
    /// (milliseconds). Returns `nil` on EOF, timeout, or error.
    fileprivate static func readLine(_ fd: Int32, timeoutMs: Int32, maxBytes: Int = 64 * 1024) -> Data? {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while buffer.count < maxBytes {
            let remainingMs = Int32(max(0, deadline.timeIntervalSinceNow * 1000.0))
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, remainingMs)
            if ready == 0 { return nil }
            if ready < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if (pfd.revents & Int16(POLLNVAL | POLLERR)) != 0 { return nil }
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n > 0 {
                buffer.append(contentsOf: chunk[0..<n])
                if let nl = buffer.firstIndex(of: 0x0A) {
                    return Data(buffer[..<nl])
                }
            } else if n == 0 {
                return buffer.isEmpty ? nil : buffer
            } else if errno == EINTR {
                continue
            } else {
                return nil
            }
        }
        return nil
    }
}

/// Client used by `pulse-hook` (zero AppKit). Every method soft-fails in
/// under 1 ms when Pulse is not running.
package enum PulseSocketClient {
    private static func connect(socketPath: String) -> Int32? {
        guard let (rawAddr, len) = PulseSocket.makeAddress(socketPath) else { return nil }
        var addr = rawAddr
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        PulseSocket.disableSigPipe(fd)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, len)
            }
        }
        if rc != 0 {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    /// Fire-and-forget poke so the running app reads the new event at once.
    @discardableResult
    package static func ping(socketPath: String = PulseSocket.path()) -> Bool {
        guard let fd = connect(socketPath: socketPath) else { return false }
        defer { Darwin.close(fd) }
        guard var data = try? JSONEncoder().encode(SocketFrame.ping) else { return false }
        data.append(0x0A)
        return PulseSocket.writeAll(fd, data: data)
    }

    /// Asks the running app whether the prompt of the hook `pid` is in the
    /// frontmost application. Nil — unknown — when Pulse is not running or
    /// does not answer within `timeoutMs`; unknown is never proof.
    package static func isFront(
        pid: Int32 = getpid(),
        socketPath: String = PulseSocket.path(),
        timeoutMs: Int32 = 250
    ) -> Bool? {
        guard let fd = connect(socketPath: socketPath) else { return nil }
        defer { Darwin.close(fd) }
        guard var data = try? JSONEncoder().encode(SocketFrame.front(pid: pid)) else { return nil }
        data.append(0x0A)
        guard PulseSocket.writeAll(fd, data: data),
              let line = PulseSocket.readLine(fd, timeoutMs: timeoutMs),
              let reply = try? JSONDecoder().decode(FrontReply.self, from: line) else {
            return nil
        }
        return reply.front
    }

    /// Sends a `DecisionRequest` to the running Pulse app and waits up to
    /// `request.timeoutSeconds` for the user's explicit verdict.
    /// Returns `.pass` immediately if Pulse is closed, crashes, or times out.
    package static func requestDecision(
        _ request: DecisionRequest,
        socketPath: String = PulseSocket.path()
    ) -> DecisionVerdict {
        guard let fd = connect(socketPath: socketPath) else { return .pass }
        defer { Darwin.close(fd) }
        guard var payload = try? JSONEncoder().encode(SocketFrame.decide(request)) else {
            return .pass
        }
        payload.append(0x0A)
        guard PulseSocket.writeAll(fd, data: payload) else { return .pass }
        let waitMs = Int32(min(max(request.timeoutSeconds, 1), 600) * 1000)
        guard let line = PulseSocket.readLine(fd, timeoutMs: waitMs),
              let reply = try? JSONDecoder().decode(DecisionReply.self, from: line) else {
            return .pass
        }
        return reply.decision
    }
}

/// Local Unix domain socket server owned by the running Pulse app.
///
/// Holds each pending `DecisionRequest`'s client fd open until resolved by
/// `resolve(id:verdict:)`, cancelled by client disconnect (EOF — e.g. user
/// answered directly in OpenCode's TUI), timed out, or stopped on app quit.
package final class PulseSocketServer: @unchecked Sendable {
    private struct Connection {
        let fd: Int32
        let requestID: String
        let eofSource: DispatchSourceRead
        let timeout: DispatchWorkItem
    }

    private let socketPath: String
    private let queue = DispatchQueue(label: "pulse.socket.server", qos: .userInteractive)
    private let callbackQueue = DispatchQueue(label: "pulse.socket.callbacks", qos: .userInteractive)
    /// Reads each client's first frame off `queue`: a connected-but-silent
    /// client must never hold `queue`, which `resolve` / `stop` / `start`
    /// enter synchronously from the main actor.
    private let readQueue = DispatchQueue(
        label: "pulse.socket.read", qos: .userInteractive, attributes: .concurrent
    )
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var pending: [String: Connection] = [:]

    /// Called on `callbackQueue` when a fire-and-forget ping arrives.
    package var onPing: (@Sendable () -> Void)?
    /// Called on `callbackQueue` when a `DecisionRequest` arrives. The server holds
    /// the connection until `resolve(id:verdict:)` is called (or timeout/EOF).
    package var onDecisionRequest: (@Sendable (DecisionRequest) -> Void)?
    /// Called on `callbackQueue` when a pending client disconnects or times out before
    /// `resolve(id:verdict:)` was called.
    package var onDecisionCancelled: (@Sendable (String) -> Void)?
    /// Called on the server queue for a `front` frame; must answer at once
    /// (no main-actor hop). Unset → unknown.
    package var onFrontQuery: (@Sendable (Int32) -> Bool?)?

    package init(socketPath: String = PulseSocket.path()) {
        self.socketPath = socketPath
    }

    deinit {
        stop()
    }

    @discardableResult
    package func start() -> Bool {
        var ok = false
        queue.sync {
            if listenFD >= 0 {
                ok = true
                return
            }
            let dir = (socketPath as NSString).deletingLastPathComponent
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            Darwin.unlink(socketPath)
            guard let (rawAddr, len) = PulseSocket.makeAddress(socketPath) else { return }
            var addr = rawAddr
            let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { return }
            PulseSocket.disableSigPipe(fd)
            let flags = Darwin.fcntl(fd, F_GETFL, 0)
            if flags >= 0 { _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
            // The socket file is created 0600 from the start: no window
            // with the process umask's wider bits before the chmod below.
            let oldMask = Darwin.umask(0o077)
            let bound = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, len)
                }
            }
            _ = Darwin.umask(oldMask)
            guard bound == 0 else {
                Darwin.close(fd)
                return
            }
            _ = Darwin.chmod(socketPath, 0o600)
            guard Darwin.listen(fd, 32) == 0 else {
                Darwin.close(fd)
                Darwin.unlink(socketPath)
                return
            }
            listenFD = fd
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.acceptClients() }
            source.setCancelHandler {
                Darwin.close(fd)
            }
            source.resume()
            acceptSource = source
            ok = true
        }
        return ok
    }

    /// Resolves a pending request and sends the verdict back to `pulse-hook`.
    /// Returns true only when a live client was waiting for `id` and the
    /// whole verdict was written to it.
    @discardableResult
    package func resolve(id: String, verdict: DecisionVerdict) -> Bool {
        var delivered = false
        queue.sync {
            guard let conn = pending.removeValue(forKey: id) else { return }
            conn.timeout.cancel()
            if var data = try? JSONEncoder().encode(DecisionReply(verdict)) {
                data.append(0x0A)
                delivered = PulseSocket.writeAll(conn.fd, data: data)
            }
            conn.eofSource.cancel()
        }
        return delivered
    }

    /// Resolves every pending request with `.pass` and closes the listening
    /// socket so no agent is ever left waiting when Pulse quits.
    package func stop() {
        queue.sync {
            for (_, conn) in pending {
                conn.timeout.cancel()
                if var data = try? JSONEncoder().encode(DecisionReply(.pass)) {
                    data.append(0x0A)
                    _ = PulseSocket.writeAll(conn.fd, data: data)
                }
                conn.eofSource.cancel()
            }
            pending.removeAll()
            if let source = acceptSource {
                acceptSource = nil
                listenFD = -1
                source.cancel()
            } else if listenFD >= 0 {
                Darwin.close(listenFD)
                listenFD = -1
            }
            Darwin.unlink(socketPath)
        }
    }

    private func acceptClients() {
        while listenFD >= 0 {
            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { break }
                break
            }
            PulseSocket.disableSigPipe(clientFD)
            readQueue.async { [weak self] in
                guard let self else {
                    Darwin.close(clientFD)
                    return
                }
                self.handleClient(clientFD)
            }
        }
    }

    /// Runs on `readQueue`. Touches no server state but the callbacks; a
    /// `decide` frame hops onto `queue` to be registered.
    private func handleClient(_ fd: Int32) {
        // Initial frame must arrive promptly (< 1 s) since the client writes it
        // immediately after connect().
        guard let line = PulseSocket.readLine(fd, timeoutMs: 1000),
              let frame = try? JSONDecoder().decode(SocketFrame.self, from: line) else {
            Darwin.close(fd)
            return
        }
        switch frame.op {
        case .ping:
            Darwin.close(fd)
            if let handler = onPing {
                callbackQueue.async { handler() }
            }
        case .front:
            let answer = frame.pid.flatMap { pid in onFrontQuery?(pid) }
            if var data = try? JSONEncoder().encode(FrontReply(front: answer)) {
                data.append(0x0A)
                _ = PulseSocket.writeAll(fd, data: data)
            }
            Darwin.close(fd)
        case .decide:
            guard let req = frame.request else {
                Darwin.close(fd)
                return
            }
            queue.async { [weak self] in
                guard let self, self.listenFD >= 0 else {
                    // Stopped meanwhile: never leave the agent waiting.
                    if var data = try? JSONEncoder().encode(DecisionReply(.pass)) {
                        data.append(0x0A)
                        _ = PulseSocket.writeAll(fd, data: data)
                    }
                    Darwin.close(fd)
                    return
                }
                self.registerPending(fd: fd, request: req)
            }
        }
    }

    /// Runs on `queue`, which owns `pending` and `listenFD`.
    private func registerPending(fd: Int32, request: DecisionRequest) {
        // Watch client socket for premature disconnect (EOF — e.g. user
        // answered directly in OpenCode's TUI and the plugin killed pulse-hook).
        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
        let eofSource = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        let id = request.id
        let timeout = DispatchWorkItem { [weak self] in
            self?.cancelPending(id: id, sendPass: true)
        }
        eofSource.setEventHandler { [weak self] in
            var probe: UInt8 = 0
            let n = Darwin.read(fd, &probe, 1)
            if n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
                self?.cancelPending(id: id, sendPass: false)
            }
        }
        eofSource.setCancelHandler {
            Darwin.close(fd)
        }
        pending[id] = Connection(fd: fd, requestID: id, eofSource: eofSource, timeout: timeout)
        eofSource.resume()
        let seconds = Double(min(max(request.timeoutSeconds, 1), 600))
        queue.asyncAfter(deadline: .now() + seconds, execute: timeout)
        if let handler = onDecisionRequest {
            callbackQueue.async { handler(request) }
        }
    }

    private func cancelPending(id: String, sendPass: Bool) {
        guard let conn = pending.removeValue(forKey: id) else { return }
        conn.timeout.cancel()
        if sendPass, var data = try? JSONEncoder().encode(DecisionReply(.pass)) {
            data.append(0x0A)
            _ = PulseSocket.writeAll(conn.fd, data: data)
        }
        conn.eofSource.cancel()
        if let handler = onDecisionCancelled {
            callbackQueue.async { handler(id) }
        }
    }
}
