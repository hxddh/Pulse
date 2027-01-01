import Foundation

/// Bounded, deadlock-safe subprocess I/O for reading Git: the whole output, or a status that says it is not. Reading stdout and stderr one after the
/// other can block forever when either pipe fills; keep both drains live and
/// put a deadline around the child itself.
package enum ProcessIO {
    package struct Result {
        package var stdout: Data
        package var stderr: Data
        package var status: Int32
        package var timedOut: Bool
    }

    private final class Buffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private let limit: Int

        package init(limit: Int) {
            self.limit = limit
        }

        /// Probes parse from the start, so the head of an over-long output
        /// is what survives.
        package func append(_ chunk: Data) {
            guard !chunk.isEmpty else { return }
            lock.lock()
            defer { lock.unlock() }
            let remaining = max(0, limit - data.count)
            guard remaining > 0 else { return }
            data.append(chunk.prefix(remaining))
        }

        package var value: Data {
            lock.lock()
            defer { lock.unlock() }
            return data
        }
    }

    package static func run(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        currentDirectory: String? = nil,
        input: FileHandle? = nil,
        timeout: TimeInterval = 1.5,
        outputLimit: Int = 4 * 1024 * 1024
    ) -> Result? {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        if let environment { task.environment = environment }
        if let currentDirectory {
            task.currentDirectoryURL = URL(fileURLWithPath: currentDirectory, isDirectory: true)
        }

        if let input { task.standardInput = input }

        let out = Pipe()
        let err = Pipe()
        task.standardOutput = out
        task.standardError = err
        let outBuffer = Buffer(limit: outputLimit)
        let errBuffer = Buffer(limit: outputLimit)
        let outDone = DispatchSemaphore(value: 0)
        let errDone = DispatchSemaphore(value: 0)
        let exitDone = DispatchSemaphore(value: 0)

        do {
            try task.run()
        } catch {
            return nil
        }

        Thread.detachNewThread {
            while true {
                let chunk = out.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                outBuffer.append(chunk)
            }
            outDone.signal()
        }
        Thread.detachNewThread {
            while true {
                let chunk = err.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                errBuffer.append(chunk)
            }
            errDone.signal()
        }
        Thread.detachNewThread {
            task.waitUntilExit()
            exitDone.signal()
        }

        let timedOut = exitDone.wait(timeout: .now() + timeout) == .timedOut
        if timedOut {
            task.terminate()
            if exitDone.wait(timeout: .now() + 0.5) == .timedOut {
                // SIGTERM is a request. A child blocked in the kernel — `lsof`
                // on a dead network mount is the textbook case — may never
                // answer it, and leaving it running leaks a process for the
                // lifetime of the app.
                kill(task.processIdentifier, SIGKILL)
                _ = exitDone.wait(timeout: .now() + 0.5)
            }
        }
        _ = outDone.wait(timeout: .now() + 0.5)
        _ = errDone.wait(timeout: .now() + 0.5)

        // `terminationStatus` is only defined once the child has exited;
        // asking a still-running Process for it raises. Every caller here
        // already treats `timedOut` as the failure signal, so report a status
        // that cannot be mistaken for a clean exit instead.
        return Result(
            stdout: outBuffer.value,
            stderr: errBuffer.value,
            status: task.isRunning ? -1 : task.terminationStatus,
            timedOut: timedOut
        )
    }
}
