import Darwin
import Foundation
import PulseKit

/// Lightweight native hook receiver (`Pulse.app/Contents/MacOS/pulse-hook`).
///
/// Links ONLY `PulseKit`, `Foundation`, and `Darwin` — zero AppKit, zero
/// SwiftUI, zero CoreGraphics — so every hook invocation starts and returns in
/// milliseconds. When Pulse is running, the local 0600 Unix domain socket
/// (`pulse.sock`) tells it the log has a new line, and it says whether the
/// prompt's window is in front.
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
        // A module from before 44.0.0 may still ask for a decision: silence,
        // so the agent's own prompt stands.
        if arguments.contains("--decide") { return 0 }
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
            socket: PulseSocket.path()
        )
    }
}

exit(PulseHookEntry.main())
