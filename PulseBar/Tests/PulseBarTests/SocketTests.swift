import Darwin
import Foundation
import Testing
@testable import PulseKit

/// The local socket: it wakes the app and says whether a prompt is in front.
/// Nothing an agent waits on goes through it.
@Suite("Local socket", .serialized)
struct SocketTests {
    @Test func aHookPingsTheAppAndPrintsNothing() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("p-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sockPath = dir.appendingPathComponent("s.sock").path
        let pings = CountBox()
        let server = PulseSocketServer(socketPath: sockPath)
        server.onPing = { pings.add() }
        #expect(server.start())
        defer { server.stop() }
        let started = Date()
        let code = PulseHookReceiver.run(
            arguments: ["PulseBar", "--hook", "claude", "PermissionRequest",
                        #"{"session_id":"c1","cwd":"/w","tool_name":"Bash","tool_input":{"command":"npm test"}}"#],
            logURL: dir.appendingPathComponent("events.tsv"),
            locate: { _, _ in (0, "") },
            socket: sockPath
        )
        #expect(code == 0)
        #expect(Date().timeIntervalSince(started) < 1, "a permission request is reported, never held")
        for _ in 0..<50 where pings.count == 0 { Thread.sleep(forTimeInterval: 0.02) }
        #expect(pings.count == 1)
    }

    @Test func theHookAsksTheAppWhetherItsPromptIsInFront() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("p-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sockPath = dir.appendingPathComponent("f.sock").path

        #expect(PulseSocketClient.isFront(pid: 42, socketPath: sockPath) == nil, "no app: unknown")
        let server = PulseSocketServer(socketPath: sockPath)
        server.onFrontQuery = { pid in pid == 42 ? true : (pid == 43 ? false : nil) }
        #expect(server.start())
        defer { server.stop() }
        #expect(PulseSocketClient.isFront(pid: 42, socketPath: sockPath) == true)
        #expect(PulseSocketClient.isFront(pid: 43, socketPath: sockPath) == false)
        #expect(PulseSocketClient.isFront(pid: 44, socketPath: sockPath) == nil)
    }

    @Test func aSilentClientNeverHoldsTheServerQueue() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("p-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let sockPath = dir.appendingPathComponent("s.sock").path

        let server = PulseSocketServer(socketPath: sockPath)
        server.onFrontQuery = { pid in pid == 42 }
        #expect(server.start())
        defer { server.stop() }

        // Connected, never writes: its first-frame read waits up to 1 s.
        let silent = try #require(Self.rawConnect(sockPath))
        defer { Darwin.close(silent) }
        Thread.sleep(forTimeInterval: 0.05)

        let started = Date()
        #expect(PulseSocketClient.isFront(pid: 42, socketPath: sockPath) == true)
        #expect(PulseSocketClient.ping(socketPath: sockPath))
        #expect(Date().timeIntervalSince(started) < 0.8, "a silent client delayed others (its read waits 1 s)")
    }

    @Test func redactionCoversPrefixedNamesAndCommandLinePasswords() {
        let cases = [
            ("export AWS_SECRET_ACCESS_KEY=abcdEFGH1234", "abcdEFGH1234"),
            ("DB_PASSWORD=hunter22 ./run", "hunter22"),
            ("psql --password hunter2", "hunter2"),
            ("mysql -u root -pS3cretpw db", "S3cretpw"),
            ("PGPASSWORD=hunter22 psql", "hunter22"),
            ("MYSQL_PWD=s3cretpw mysql", "s3cretpw"),
            ("curl -u admin:hunter22 https://x.example", "hunter22"),
            ("curl -H 'Authorization: Basic YWRtaW46aHVudGVy' x", "YWRtaW46aHVudGVy"),
            ("git clone https://oauth2:glpat-abcdefghij1234567890@gitlab.example", "glpat-abcdefghij1234567890"),
            ("HF hf_abcdefghijABCDEFGHIJ12", "hf_abcdefghijABCDEFGHIJ12"),
            ("token ya29.a0AfH6SMBabcdefghijklmnop", "ya29.a0AfH6SMBabcdefghijklmnop"),
        ]
        for (text, secret) in cases {
            #expect(!ContentSanitizer.redact(text).contains(secret), "\(text)")
        }
    }

    /// A raw `AF_UNIX` connect, as `PulseSocketClient` does, that sends nothing.
    private static func rawConnect(_ path: String) -> Int32? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, b) in bytes.enumerated() { buf[i] = b }
        }
        let len = socklen_t(MemoryLayout.offset(of: \sockaddr_un.sun_path)! + bytes.count + 1)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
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
}

private final class CountBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func add() { lock.withLock { value += 1 } }
}
