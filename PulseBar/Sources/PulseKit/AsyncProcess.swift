import Darwin
import Foundation
import os

// MARK: - Async Non-Blocking Process Runner (Zero Thread.detachNewThread)

package struct ProcessOutput: Sendable {
    package var status: Int32
    package var stdout: Data
    package var stderr: Data
    package var timedOut: Bool

    package var stdoutString: String {
        String(data: stdout, encoding: .utf8) ?? ""
    }

    package var stderrString: String {
        String(data: stderr, encoding: .utf8) ?? ""
    }
}

package enum AsyncProcess {
    /// Runs an executable asynchronously using non-blocking Pipe readability handlers and a DispatchSourceTimer.
    /// Zero raw OS threads spawned per process.
    package static func run(
        executableURL: URL,
        arguments: [String],
        currentDirectoryURL: URL? = nil,
        environment: [String: String]? = nil,
        timeoutSeconds: Double = 4.0,
        maxOutputBytes: Int = 512 * 1024
    ) async -> ProcessOutput {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments
            if let currentDirectoryURL {
                process.currentDirectoryURL = currentDirectoryURL
            }
            if let environment {
                process.environment = environment
            }

            let outPipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = outPipe
            process.standardError = errPipe
            process.standardInput = FileHandle.nullDevice

            final class RunnerState: @unchecked Sendable {
                let lock = OSAllocatedUnfairLock()
                let process: Process
                let outPipe: Pipe
                let errPipe: Pipe
                let maxOutputBytes: Int
                let continuation: CheckedContinuation<ProcessOutput, Never>
                var outData = Data()
                var errData = Data()
                var finished = false
                var timedOut = false
                var timer: DispatchSourceTimer?

                init(
                    process: Process,
                    outPipe: Pipe,
                    errPipe: Pipe,
                    maxOutputBytes: Int,
                    continuation: CheckedContinuation<ProcessOutput, Never>
                ) {
                    self.process = process
                    self.outPipe = outPipe
                    self.errPipe = errPipe
                    self.maxOutputBytes = maxOutputBytes
                    self.continuation = continuation
                }

                func complete(status: Int32) {
                    let shouldFinish: Bool = lock.withLock {
                        guard !finished else { return false }
                        finished = true
                        timer?.cancel()
                        timer = nil
                        outPipe.fileHandleForReading.readabilityHandler = nil
                        errPipe.fileHandleForReading.readabilityHandler = nil
                        return true
                    }
                    guard shouldFinish else { return }
                    // Drain any buffered unread bytes OUTSIDE the unfair lock so a grandchild inheriting stdout never deadlocks!
                    let fd = outPipe.fileHandleForReading.fileDescriptor
                    let oldFlags = Darwin.fcntl(fd, F_GETFL)
                    if oldFlags >= 0 { _ = Darwin.fcntl(fd, F_SETFL, oldFlags | O_NONBLOCK) }
                    var extra = Data()
                    var buf = [UInt8](repeating: 0, count: 8192)
                    while extra.count < 64 * 1024 {
                        let n = Darwin.read(fd, &buf, buf.count)
                        if n > 0 { extra.append(contentsOf: buf[0..<n]) } else { break }
                    }
                    let drained = extra
                    let result: ProcessOutput = lock.withLock {
                        if !drained.isEmpty && outData.count < maxOutputBytes {
                            outData.append(drained.prefix(maxOutputBytes - outData.count))
                        }
                        return ProcessOutput(
                            status: status,
                            stdout: outData,
                            stderr: errData,
                            timedOut: timedOut
                        )
                    }
                    continuation.resume(returning: result)
                }

                func handleTimeout() {
                    let shouldKill = lock.withLock { () -> Bool in
                        guard !finished else { return false }
                        timedOut = true
                        return true
                    }
                    if shouldKill && process.isRunning {
                        let pid = process.processIdentifier
                        process.terminate()
                        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
                            if pid > 1 && Darwin.kill(pid, 0) == 0 {
                                _ = Darwin.kill(pid, SIGKILL)
                            }
                        }
                    }
                }
            }

            let state = RunnerState(
                process: process,
                outPipe: outPipe,
                errPipe: errPipe,
                maxOutputBytes: maxOutputBytes,
                continuation: continuation
            )

            outPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    return
                }
                state.lock.withLock {
                    if state.outData.count < state.maxOutputBytes {
                        let room = state.maxOutputBytes - state.outData.count
                        state.outData.append(chunk.prefix(room))
                    }
                }
            }
            errPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    handle.readabilityHandler = nil
                    return
                }
                state.lock.withLock {
                    if state.errData.count < 64 * 1024 {
                        state.errData.append(chunk.prefix(64 * 1024 - state.errData.count))
                    }
                }
            }

            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now() + timeoutSeconds)
            timer.setEventHandler {
                state.handleTimeout()
            }
            state.lock.withLock { state.timer = timer }
            timer.resume()

            process.terminationHandler = { proc in
                state.complete(status: proc.terminationStatus)
            }

            do {
                try process.run()
            } catch {
                state.complete(status: -1)
            }
        }
    }
}
