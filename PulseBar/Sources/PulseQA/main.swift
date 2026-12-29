import Darwin
import Foundation
import PulseKit

// Non-shipping QA & E2E verification driver (`PulseQA`).
// Never packaged into Pulse.app (enforced by scripts/package_check.py).
let args = Array(ProcessInfo.processInfo.arguments.dropFirst())

func argValue(_ prefix: String) -> String? {
    args.first(where: { $0.hasPrefix(prefix) }).map { String($0.dropFirst(prefix.count)) }
}

if let home = argValue("--install-hooks=") {
    let runner = argValue("--runner=").map { URL(fileURLWithPath: $0) }
    let homeURL = URL(fileURLWithPath: home, isDirectory: true)
    let pulseDir = SQLiteStore.defaultDirectory()
    let installer = HookInstaller(homeDirectory: homeURL, pulseDirectory: pulseDir, runnerBinaryURL: runner)
    let errors = installer.installAllPresent()
    if !errors.isEmpty {
        for (agent, err) in errors {
            fputs("install error [\(agent.rawValue)]: \(err)\n", stderr)
        }
        Darwin.exit(1)
    }
    print("installed hooks into \(home)")
    Darwin.exit(0)
}

if let outDir = argValue("--write-adapters=") {
    let launcher = argValue("--launcher=") ?? "/tmp/pulse-hook"
    let dirURL = URL(fileURLWithPath: outDir, isDirectory: true)
    try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
    for name in ["opencode.js", "pi.js"] {
        let rendered = HookInstaller.renderJSModule(templateName: name, launcherPath: launcher)
        try rendered.write(to: dirURL.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    print("wrote adapters to \(outDir)")
    Darwin.exit(0)
}

if args.contains("--dump-state") {
    let output = StatusCLI.render(arguments: ["--status", "--json"])
    print(output)
    Darwin.exit(0)
}

if let outDir = argValue("--capture=") {
    Capture.start(to: URL(fileURLWithPath: outDir, isDirectory: true), dark: args.contains("--dark"))
}

if args.contains("--interact") {
    Interaction.start()
}

fputs("usage: PulseQA [--install-hooks=<home> [--runner=<path>]] | [--write-adapters=<dir>] | [--dump-state] | [--capture=<dir> [--dark]] | [--interact]\n", stderr)
Darwin.exit(2)
