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
