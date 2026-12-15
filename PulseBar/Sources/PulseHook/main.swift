import Darwin
import Foundation
import PulseKit

/// Lightweight native hook receiver (`Pulse.app/Contents/MacOS/pulse-hook`).
///
/// Links ONLY `PulseKit`, `Foundation`, and `Darwin` — zero AppKit, zero
/// SwiftUI, zero CoreGraphics — so every hook invocation starts and returns in
/// milliseconds. When Pulse is running, live events and interactive permission
/// decisions go straight over the local 0600 Unix domain socket (`pulse.sock`),
/// where the running app also resolves frontmost-window visibility in-process.
/// Always exits 0 (except `--ping` failure) so a vendor hook never stalls its
/// agent.
enum PulseHookEntry {
    static func main() -> Int32 {
        var arguments = ProcessInfo.processInfo.arguments
        if let output = StatusCLI.run(arguments: arguments) {
            if !output.isEmpty {
                FileHandle.standardOutput.write(Data((output + "\n").utf8))
            }
            return 0
        }
        if arguments.contains("--decide") {
            var stdinText = ""
            if isatty(STDIN_FILENO) == 0, !PulseHookReceiver.payloadInArguments(arguments) {
                stdinText = PulseHookReceiver.readStdin()
            }
            return PulseHookReceiver.runDecide(arguments: arguments, stdin: stdinText)
        }
        if !arguments.contains("--hook") {
            let program = arguments.first ?? "pulse-hook"
            arguments = [program, "--hook"] + arguments.dropFirst()
        }
        var stdinText = ""
        if isatty(STDIN_FILENO) == 0, !PulseHookReceiver.payloadInArguments(arguments) {
            stdinText = PulseHookReceiver.readStdin()
        }
        return PulseHookReceiver.run(
            arguments: arguments,
            stdin: stdinText,
            front: { PulseSocketClient.isFront() },
            decisionSocket: PulseSocket.path()
        )
    }
}

exit(PulseHookEntry.main())
