import Darwin
import Foundation
import PulseKit

// Lightweight native hook receiver binary (`Contents/MacOS/pulse-hook`).
// Links ONLY PulseKit + Foundation + Darwin + SQLite3 (zero AppKit/SwiftUI).
// Always reads JSON from stdin and exits 0 for hook events so agents never block.
let arguments = ProcessInfo.processInfo.arguments
let subArgs = Array(arguments.dropFirst().filter { $0 != "--hook" })
let firstSub = subArgs.first ?? ""
let isUtility = subArgs.contains("--ping")
    || subArgs.contains("--status") || firstSub == "status"
    || subArgs.contains("--doctor") || firstSub == "doctor"
    || subArgs.contains("--diff") || firstSub == "diff"
let stdinText = isUtility ? "" : HookReceiver.readStdin()
let code = HookReceiver.run(arguments: arguments, stdin: stdinText)
Darwin.exit(code)
