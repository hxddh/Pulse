import Darwin
import Foundation
import os

/// Non-blocking fire-and-forget AF_UNIX SOCK_DGRAM wakeup channel.
/// Lives inside the 0700 Pulse directory so no process-global `umask` mutation is needed.
/// Sub-millisecond ping: never stalls synchronous agent hooks.
package enum WakeSocketClient {
    package static let socketName = "pulse.sock"

    package static func socketURL(in directory: URL) -> URL {
        directory.appendingPathComponent(socketName, isDirectory: false)
    }

    /// Sends a single non-blocking datagram byte to wake a running Pulse app.
    @discardableResult
    package static func ping(directory: URL = SQLiteStore.defaultDirectory()) -> Bool {
        let path = socketURL(in: directory).path
        guard var addr = makeAddress(path: path) else { return false }
        let fd = Darwin.socket(AF_UNIX, SOCK_DGRAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var flags = Darwin.fcntl(fd, F_GETFL)
        if flags >= 0 {
            flags |= O_NONBLOCK
            _ = Darwin.fcntl(fd, F_SETFL, flags)
        }

        var byte: UInt8 = 1
        let sent = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.sendto(fd, &byte, 1, 0, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        return sent == 1
    }

    fileprivate static func makeAddress(path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        addr.sun_family = sa_family_t(AF_UNIX)
        let utf8 = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard utf8.count < capacity else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, b) in utf8.enumerated() {
                raw[i] = b
            }
        }
        return addr
    }
}

package final class WakeSocketServer: @unchecked Sendable {
    private let directory: URL
    private let queue = DispatchQueue(label: "io.github.hxddh.pulse.wakesock", qos: .userInteractive)
    private let lock = OSAllocatedUnfairLock()
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var onPingHandler: (@Sendable () -> Void)?

    package init(directory: URL = SQLiteStore.defaultDirectory()) {
        self.directory = directory
    }

    deinit {
        stop()
    }

    package func start(onPing: @escaping @Sendable () -> Void) -> Bool {
        lock.withLock {
            stopUnlocked()
            try? SQLiteStore.ensurePrivateDirectory(directory)
            let path = WakeSocketClient.socketURL(in: directory).path
            guard var addr = WakeSocketClient.makeAddress(path: path) else { return false }

            _ = Darwin.unlink(path)
            let sock = Darwin.socket(AF_UNIX, SOCK_DGRAM, 0)
            guard sock >= 0 else { return false }

            let flags = Darwin.fcntl(sock, F_GETFL)
            if flags >= 0 {
                _ = Darwin.fcntl(sock, F_SETFL, flags | O_NONBLOCK)
            }

            let bound = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.bind(sock, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bound == 0 else {
                Darwin.close(sock)
                return false
            }
            _ = Darwin.chmod(path, 0o600)

            self.fd = sock
            self.onPingHandler = onPing

            let src = DispatchSource.makeReadSource(fileDescriptor: sock, queue: queue)
            src.setEventHandler { [weak self] in
                self?.drainAndNotify()
            }
            src.setCancelHandler {
                Darwin.close(sock)
            }
            self.source = src
            src.resume()
            return true
        }
    }

    package func stop() {
        lock.withLock {
            stopUnlocked()
        }
    }

    private func stopUnlocked() {
        onPingHandler = nil
        if let src = source {
            source = nil
            fd = -1
            src.cancel()
        } else if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
        let path = WakeSocketClient.socketURL(in: directory).path
        _ = Darwin.unlink(path)
    }

    private func drainAndNotify() {
        let (sock, handler) = lock.withLock { (fd, onPingHandler) }
        guard sock >= 0, let handler else { return }
        var buf = [UInt8](repeating: 0, count: 64)
        var gotPacket = false
        while true {
            let n = Darwin.recv(sock, &buf, buf.count, 0)
            if n > 0 {
                gotPacket = true
            } else {
                break
            }
        }
        if gotPacket {
            handler()
        }
    }
}

// MARK: - Synchronous Permission Decision Bridge (Local AF_UNIX SOCK_STREAM)

/// Local-only Unix domain stream socket for opt-in interactive PermissionRequest decisions.
/// If Pulse isn't running or the user doesn't respond within `timeoutSeconds`, returns `nil` / `.passthrough`
/// cleanly so the agent falls back to its normal terminal prompt without ever stalling.
package enum DecisionBridgeClient {
    package static let socketName = "decision.sock"

    package static func socketURL(in directory: URL) -> URL {
        directory.appendingPathComponent(socketName, isDirectory: false)
    }

    package static func request(
        _ req: DecisionRequest,
        directory: URL = SQLiteStore.defaultDirectory(),
        timeoutSeconds: Double = 45.0
    ) -> DecisionResponse? {
        let path = socketURL(in: directory).path
        guard var addr = WakeSocketClient.makeAddress(path: path),
              let encoded = try? JSONEncoder().encode(req)
        else { return nil }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var nosigpipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size))

        let origFlags = Darwin.fcntl(fd, F_GETFL)
        if origFlags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, origFlags | O_NONBLOCK)
        }

        let connRC = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if connRC != 0 {
            if errno != EINPROGRESS { return nil }
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard Darwin.poll(&pfd, 1, 200) > 0, (pfd.revents & Int16(POLLOUT)) != 0 else {
                return nil
            }
            var soErr: Int32 = 0
            var soLen = socklen_t(MemoryLayout<Int32>.size)
            _ = Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen)
            guard soErr == 0 else { return nil }
        }

        // Write newline-delimited JSON request.
        var payload = Array(encoded)
        payload.append(0x0A)
        var written = 0
        let sendDeadline = Date().timeIntervalSinceReferenceDate + 1.0
        while written < payload.count {
            let n = payload.withUnsafeBytes { raw in
                Darwin.write(fd, raw.baseAddress!.advanced(by: written), payload.count - written)
            }
            if n > 0 {
                written += n
            } else if errno == EINTR {
                continue
            } else if errno == EAGAIN || errno == EWOULDBLOCK {
                let remMs = Int32(max(1, (sendDeadline - Date().timeIntervalSinceReferenceDate) * 1000))
                if remMs <= 0 { return nil }
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                if Darwin.poll(&pfd, 1, remMs) <= 0 { return nil }
            } else {
                return nil
            }
        }

        // Wait up to timeoutSeconds for newline-delimited JSON response.
        let deadline = Date().timeIntervalSinceReferenceDate + max(0.5, timeoutSeconds)
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 1024)
        while buffer.count < 16 * 1024 {
            let remainingMs = Int32((deadline - Date().timeIntervalSinceReferenceDate) * 1000)
            if remainingMs <= 0 { return nil }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pr = Darwin.poll(&pfd, 1, remainingMs)
            if pr < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if pr == 0 { return nil } // Timed out -> passthrough to terminal!
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n > 0 {
                buffer.append(chunk, count: n)
                if let nl = buffer.firstIndex(of: 0x0A) {
                    let lineData = buffer[..<nl]
                    return try? JSONDecoder().decode(DecisionResponse.self, from: Data(lineData))
                }
            } else if n == 0 {
                if !buffer.isEmpty {
                    return try? JSONDecoder().decode(DecisionResponse.self, from: buffer)
                }
                return nil
            } else if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK {
                continue
            } else {
                return nil
            }
        }
        return nil
    }
}

package final class DecisionBridgeServer: @unchecked Sendable {
    private let directory: URL
    private let queue = DispatchQueue(label: "io.github.hxddh.pulse.decisionsock", qos: .userInteractive)
    private let lock = OSAllocatedUnfairLock()
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var pendingClients: [String: Int32] = [:]
    private var onRequestHandler: (@Sendable (DecisionRequest) -> Void)?
    private var onDisconnectHandler: (@Sendable (String) -> Void)?

    package init(directory: URL = SQLiteStore.defaultDirectory()) {
        self.directory = directory
    }

    deinit {
        stop()
    }

    package func start(
        onRequest: @escaping @Sendable (DecisionRequest) -> Void,
        onDisconnect: @escaping @Sendable (String) -> Void = { _ in }
    ) -> Bool {
        lock.withLock {
            stopUnlocked()
            try? SQLiteStore.ensurePrivateDirectory(directory)
            let path = DecisionBridgeClient.socketURL(in: directory).path
            guard var addr = WakeSocketClient.makeAddress(path: path) else { return false }

            _ = Darwin.unlink(path)
            let sock = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            guard sock >= 0 else { return false }

            let flags = Darwin.fcntl(sock, F_GETFL)
            if flags >= 0 {
                _ = Darwin.fcntl(sock, F_SETFL, flags | O_NONBLOCK)
            }

            let bound = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.bind(sock, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bound == 0, Darwin.listen(sock, 16) == 0 else {
                Darwin.close(sock)
                return false
            }
            _ = Darwin.chmod(path, 0o600)

            self.listenFD = sock
            self.onRequestHandler = onRequest
            self.onDisconnectHandler = onDisconnect

            let src = DispatchSource.makeReadSource(fileDescriptor: sock, queue: queue)
            src.setEventHandler { [weak self] in
                self?.acceptPending()
            }
            src.setCancelHandler {
                Darwin.close(sock)
            }
            self.acceptSource = src
            src.resume()
            return true
        }
    }

    @discardableResult
    package func respond(id: String, action: PermissionDecisionAction, reason: String? = nil) -> Bool {
        let clientFD: Int32? = lock.withLock {
            pendingClients.removeValue(forKey: id)
        }
        guard let fd = clientFD, fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        let response = DecisionResponse(id: id, action: action, reason: reason)
        guard let encoded = try? JSONEncoder().encode(response) else { return false }
        var bytes = Array(encoded)
        bytes.append(0x0A)

        var nosigpipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size))
        let wrote = bytes.withUnsafeBytes { raw in
            Darwin.write(fd, raw.baseAddress!, bytes.count)
        }
        return wrote == bytes.count
    }

    package func stop() {
        lock.withLock {
            stopUnlocked()
        }
    }

    private func stopUnlocked() {
        onRequestHandler = nil
        onDisconnectHandler = nil
        for fd in pendingClients.values where fd >= 0 {
            Darwin.close(fd)
        }
        pendingClients.removeAll()
        if let src = acceptSource {
            acceptSource = nil
            listenFD = -1
            src.cancel()
        } else if listenFD >= 0 {
            Darwin.close(listenFD)
            listenFD = -1
        }
        let path = DecisionBridgeClient.socketURL(in: directory).path
        _ = Darwin.unlink(path)
    }

    private func acceptPending() {
        let (sock, onReq) = lock.withLock { (listenFD, onRequestHandler) }
        guard sock >= 0, let onReq else { return }

        while true {
            var peer = sockaddr()
            var len = socklen_t(MemoryLayout<sockaddr>.size)
            let clientFD = Darwin.accept(sock, &peer, &len)
            if clientFD < 0 { break }

            // Read one request line quickly off-main (<= 500ms budget).
            queue.async { [weak self] in
                self?.handleAcceptedClient(fd: clientFD, onRequest: onReq)
            }
        }
    }

    private func handleAcceptedClient(fd: Int32, onRequest: @escaping @Sendable (DecisionRequest) -> Void) {
        let flags = Darwin.fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
        var nosigpipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &nosigpipe, socklen_t(MemoryLayout<Int32>.size))

        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 1024)
        let deadline = Date().timeIntervalSinceReferenceDate + 0.8
        while data.count < 16 * 1024 {
            let rem = Int32((deadline - Date().timeIntervalSinceReferenceDate) * 1000)
            if rem <= 0 { break }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pr = Darwin.poll(&pfd, 1, rem)
            if pr <= 0 { break }
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n > 0 {
                data.append(chunk, count: n)
                if data.contains(0x0A) { break }
            } else {
                break
            }
        }

        let lineData: Data
        if let nl = data.firstIndex(of: 0x0A) {
            lineData = Data(data[..<nl])
        } else {
            lineData = data
        }

        guard let req = try? JSONDecoder().decode(DecisionRequest.self, from: lineData) else {
            Darwin.close(fd)
            return
        }

        lock.withLock {
            pendingClients[req.id] = fd
        }
        onRequest(req)

        // Schedule automatic cleanup after timeout + 3s grace if client timed out or wasn't answered.
        let reqID = req.id
        let graceSec = max(5, req.timeoutSec + 3)
        queue.asyncAfter(deadline: .now() + .seconds(graceSec)) { [weak self] in
            guard let self else { return }
            let staleFD: Int32? = self.lock.withLock {
                self.pendingClients.removeValue(forKey: reqID)
            }
            if let staleFD, staleFD >= 0 {
                Darwin.close(staleFD)
                let disc = self.lock.withLock { self.onDisconnectHandler }
                disc?(reqID)
            }
        }
    }
}
