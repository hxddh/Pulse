import AppKit
import PulseApp
import PulseKit
import SwiftUI

/// Runs the app's own store on a throwaway folder — recorded events, and a real repository changed meanwhile —
/// and draws the windows a person sees. It fails when a picture is missing, or when the change is not the one
/// made: that is the whole path, from the event log and Git to the screen.
///
/// `PulseQA --capture=<dir> [--dark]`, with a throwaway home in `CFFIXED_USER_HOME` (`scripts/qa_captures.sh`).
@MainActor
enum Capture {
    private struct Failed: Error, CustomStringConvertible { let description: String }

    static func start(to directory: URL, dark: Bool) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        Task {
            do {
                try await run(to: directory, suffix: "\(L10n().isZh ? "zh" : "en")-\(dark ? "dark" : "light")")
                Darwin.exit(0)
            } catch {
                fputs("capture failed: \(error)\n", stderr)
                Darwin.exit(1)
            }
        }
        app.run()
        Darwin.exit(1)
    }

    private static func run(to directory: URL, suffix: String) async throws {
        // Starting the store refreshes hooks in the home folder: never the person's own.
        guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], !home.isEmpty else {
            throw Failed(description: "set CFFIXED_USER_HOME to a throwaway folder (use scripts/qa_captures.sh)")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let work = URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("capture-\(UUID().uuidString)")
        let data = work.appendingPathComponent("pulse"), repo = work.appendingPathComponent("shop")
        try seed(data: data, repo: repo)

        let store = AppStore(directory: data)
        store.start()
        let result = SessionKey(agent: .claude, sessionID: "result", cwd: repo.path)
        try await wait("the events to be read") { store.projection.items.count == 4 }
        store.select(result, tab: .diff)
        try await wait("what the turn changed") { if case .measured = store.changesState { true } else { false } }
        guard case .measured(let diff) = store.changesState, diff.files.map(\.path) == ["Sources/Cart.swift", "Sources/Total.swift"]
        else { throw Failed(description: "not the turn's own changes: \(store.changesState)") }

        try await draw(NSHostingController(rootView: InboxView(store: store)), NSSize(width: 420, height: 470),
                       to: directory, "popover-\(suffix)")
        for tab in [DetailTab.summary, .diff] {
            store.setActiveTab(tab)
            try await draw(NSHostingController(rootView: WorkbenchView(store: store)), NSSize(width: 1120, height: 720),
                           to: directory, "review-\(tab.rawValue)-\(suffix)")
        }
        try await draw(NSHostingController(rootView: WorkbenchSidebar(store: store)), NSSize(width: 295, height: 720),
                       to: directory, "sidebar-live-\(suffix)")
        store.markSeen(result)
        try await wait("the reviewed turn in history") { store.historyTurns.first?.outcome.diffSummary?.fileCount == 2 }
        store.selectReviewed(store.historyTurns[0])
        try await wait("its changes, from history") { if case .measured = store.changesState { true } else { false } }
        try await draw(NSHostingController(rootView: WorkbenchView(store: store)), NSSize(width: 1120, height: 720),
                       to: directory, "history-diff-\(suffix)")
        try await draw(NSHostingController(rootView: WorkbenchSidebar(store: store)), NSSize(width: 295, height: 720),
                       to: directory, "sidebar-history-\(suffix)")

        for tab in 0...2 {
            SettingsWindowController.shared.show(store: store, tab: tab)
            try await Task.sleep(for: .milliseconds(500))
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.delegate === SettingsWindowController.shared })
            else { throw Failed(description: "no settings window") }
            try write(window, to: directory, "settings-\(tab)-\(suffix)")
        }
        store.stop()
        try? FileManager.default.removeItem(at: work)
    }

    // MARK: - The Work Shown

    private static func seed(data: URL, repo: URL) throws {
        let sources = repo.appendingPathComponent("Sources")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        let cart = "struct Cart {\n    var items: [Item] = []\n\n    func total() -> Int {\n        items.reduce(0) { $0 + $1.price }\n    }\n}\n"
        let file = sources.appendingPathComponent("Cart.swift")
        try cart.write(to: file, atomically: false, encoding: .utf8)
        guard let git = GitDiffEngine.executable() else { throw Failed(description: "no Git") }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let hourAgo = "\(now / 1000 - 3600) +0000"
        for arguments in [["init", "-q", "-b", "main"], ["add", "-A"], ["commit", "-q", "-m", "Start"]] {
            let done = ProcessIO.run(
                executable: git,
                arguments: ["-C", repo.path, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"] + arguments,
                environment: ["PATH": "/usr/bin:/bin", "HOME": repo.path, "GIT_AUTHOR_DATE": hourAgo, "GIT_COMMITTER_DATE": hourAgo],
                timeout: 20
            )
            guard done?.status == 0 else { throw Failed(description: "git \(arguments[0]) failed") }
        }
        try cart.replacingOccurrences(of: "items.reduce(0) { $0 + $1.price }", with: "Total(items).cents")
            .write(to: file, atomically: false, encoding: .utf8)
        try "struct Total {\n    let items: [Item]\n\n    init(_ items: [Item]) { self.items = items }\n\n    var cents: Int {\n        items.reduce(0) { $0 + $1.price * $1.quantity }\n    }\n}\n"
            .write(to: sources.appendingPathComponent("Total.swift"), atomically: false, encoding: .utf8)

        var settings = PulseSettings()
        settings.shortcutEnabled = false
        settings.dismissedSetup = true
        try JSONEncoder().encode(settings).write(to: {
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            return data.appendingPathComponent("settings.json")
        }())

        let db = try SQLiteStore(directory: data)
        func add(_ secondsAgo: Int64, _ agent: AgentID, _ kind: EventKind, _ name: String, _ id: String, _ cwd: String,
                 tool: String? = nil, isError: Bool = false, meta: EventMeta = EventMeta(), _ message: String = "") throws {
            _ = try db.appendEvent(PulseEvent(
                tsMs: now - secondsAgo * 1000, agent: agent, kind: kind, eventName: name, sessionID: id, cwd: cwd,
                tool: tool, isError: isError, meta: meta, message: message
            ))
        }
        let shop = repo.path, blog = "/Users/me/Code/blog", api = "/Users/me/Code/api"
        try add(420, .codex, .working, "UserPromptSubmit", "failed", api, "Move the job queue to Postgres")
        try add(300, .codex, .failed, "Stop", "failed", api, "Usage limit reached. Try again at 3:00 PM.")
        try add(260, .claude, .working, "UserPromptSubmit", "result", shop, "Total 要按数量计算，拆成单独的类型")
        try add(200, .claude, .tool, "PostToolUse", "result", shop, tool: "Read", "Sources/Cart.swift")
        try add(150, .claude, .tool, "PostToolUse", "result", shop, tool: "Edit", "Sources/Cart.swift")
        try add(90, .claude, .tool, "PostToolUse", "result", shop, tool: "Write", "Sources/Total.swift")
        try add(30, .claude, .tool, "PostToolUse", "result", shop, tool: "Bash", meta: EventMeta(durationMs: 8200, exitCodeKnown: true), "swift test")
        try add(80, .claude, .working, "UserPromptSubmit", "waiting", blog, "Publish the draft about caching")
        try add(40, .claude, .permission, "PermissionRequest", "waiting", blog, tool: "Bash", "Bash: git push origin main")
        try add(70, .cursor, .working, "beforeSubmitPrompt", "working", api, "Add rate limits to the public API")
        try add(20, .cursor, .tool, "afterFileEdit", "working", api, tool: "Edit", "src/limits.ts")
        try add(1, .claude, .turn, "Stop", "result", shop, """
            总价现在按 `单价 × 数量` 计算。

            - 新增 `Total`，只负责算钱
            - `Cart.total()` 改为调用它
            - `swift test` 全部通过

            折扣还没有算进去，要一起做吗？
            """)
    }

    // MARK: - Pictures

    private static func wait(_ what: String, until done: () -> Bool) async throws {
        for _ in 0..<150 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Failed(description: "waited 15 s for \(what)")
    }

    private static func draw(_ content: NSViewController, _ size: NSSize, to directory: URL, _ name: String) async throws {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.titleVisibility = .hidden
        window.contentViewController = content
        window.setContentSize(size)
        window.makeKeyAndOrderFront(nil)
        try await Task.sleep(for: .milliseconds(700))
        try write(window, to: directory, name)
        window.orderOut(nil)
    }

    /// Drawn by the views themselves: no Screen Recording permission. Two pixels a point, whatever the screen.
    private static func write(_ window: NSWindow, to directory: URL, _ name: String) throws {
        guard let view = window.contentView?.superview ?? window.contentView else { throw Failed(description: "nothing in \(name)") }
        let size = view.bounds.size
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { throw Failed(description: "no bitmap for \(name)") }
        bitmap.size = size
        view.cacheDisplay(in: view.bounds, to: bitmap)
        if name.contains("diff") { try requireCode(in: view, bitmap, name) }
        let file = directory.appendingPathComponent("\(name).png")
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw Failed(description: "no PNG for \(name)") }
        try png.write(to: file)
        // Glass is composed by the window server, so the views draw it blank. Where this process may already
        // read the screen (it never asks), the window as composed takes the drawing's place.
        var source = "drawn"
        if CGPreflightScreenCaptureAccess() {
            let composed = directory.appendingPathComponent(".composed.png")
            let done = ProcessIO.run(
                executable: "/usr/sbin/screencapture", arguments: ["-x", "-o", "-l\(window.windowNumber)", composed.path],
                environment: ["PATH": "/usr/bin:/bin"], timeout: 20
            )
            if done?.status == 0, FileManager.default.fileExists(atPath: composed.path) {
                _ = try FileManager.default.replaceItemAt(file, withItemAt: composed)
                source = "composed"
            }
        }
        print("\(name).png \(Int(size.width))x\(Int(size.height)) \(source)")
    }

    /// The code itself must be on screen, not only its line numbers.
    private static func requireCode(in root: NSView, _ bitmap: NSBitmapImageRep, _ name: String) throws {
        func textView(_ view: NSView) -> NSTextView? {
            if let text = view as? NSTextView, text.enclosingScrollView?.verticalRulerView != nil { return text }
            for child in view.subviews { if let found = textView(child) { return found } }
            return nil
        }
        guard let text = textView(root), let scroll = text.enclosingScrollView, let gutter = scroll.verticalRulerView
        else { throw Failed(description: "no code view in \(name)") }
        let edge = gutter.convert(gutter.bounds, to: scroll).maxX
        let column = text.convert(text.textContainerOrigin, to: scroll).x
        guard column >= edge - 1 else { throw Failed(description: "the code starts at \(column), under the gutter (\(edge)), in \(name)") }
        var visible = scroll.bounds
        visible.origin.x = edge
        visible.size.width -= edge
        let area = scroll.convert(visible, to: root)
        let top = root.isFlipped ? area.minY : root.bounds.height - area.maxY
        var inked = 0
        for y in stride(from: Int(top * 2), to: Int((top + area.height) * 2), by: 2) {
            for x in stride(from: Int(area.minX * 2) + 20, to: Int(area.maxX * 2), by: 2) {
                guard let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.5 else { continue }
                let parts = [color.redComponent, color.greenComponent, color.blueComponent]
                let light = parts.reduce(0, +) / 3
                // Text: far from the paper in either appearance (rows are only tinted).
                if NSApp.effectiveAppearance.name == .darkAqua ? light > 0.6 : light < 0.4 { inked += 1 }
            }
        }
        guard inked > 500 else { throw Failed(description: "the code is blank in \(name) (\(inked) dark points in \(area))") }
    }
}
