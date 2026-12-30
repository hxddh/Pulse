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

    /// Pictures that are not right. Told at the end, so the others are there to look at.
    private static var failures: [String] = []
    /// Whether the screen may be read. Never asks: it is allowed already, or the script says nobody is there to ask.
    private static var readsScreen = CGPreflightScreenCaptureAccess()
        || ProcessInfo.processInfo.environment["PULSE_QA_SCREEN"] == "1"

    /// Drawn as the window a person is working in: CI cannot bring an app to the front, and one behind is all gray.
    private final class FrontWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
    }

    static func start(to directory: URL, dark: Bool) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        Task {
            do {
                try await run(to: directory, suffix: "\(L10n().isZh ? "zh" : "en")-\(dark ? "dark" : "light")")
                failures.forEach { fputs("capture failed: \($0)\n", stderr) }
                Darwin.exit(failures.isEmpty ? 0 : 1)
            } catch {
                fputs("capture failed: \(error)\n", stderr)
                Darwin.exit(1)
            }
        }
        app.run()
        Darwin.exit(1)
    }

    /// Starting the store refreshes hooks in the home folder: never the person's own.
    static func throwawayHome() throws -> URL {
        guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], !home.isEmpty else {
            throw Failed(description: "set CFFIXED_USER_HOME to a throwaway folder (use scripts/qa_captures.sh)")
        }
        return URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("capture-\(UUID().uuidString)")
    }

    private static func run(to directory: URL, suffix: String) async throws {
        let work = try throwawayHome()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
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
                       to: directory, "sidebar-\(suffix)")
        store.markSeen(result)
        try await wait("the reviewed turn in history") { store.historyTurns.first?.outcome.diffSummary?.fileCount == 2 }
        store.selectReviewed(store.historyTurns[0])
        try await wait("its changes, from history") { if case .measured = store.changesState { true } else { false } }
        try await draw(NSHostingController(rootView: WorkbenchView(store: store)), NSSize(width: 1120, height: 720),
                       to: directory, "history-diff-\(suffix)")
        try await draw(NSHostingController(rootView: WorkbenchSidebar(store: store)), NSSize(width: 295, height: 720),
                       to: directory, "sidebar-history-\(suffix)")

        // Some agents are on this Mac, none is connected yet.
        for folder in [".claude", ".codex", ".cursor"] {
            try FileManager.default.createDirectory(at: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        store.refreshConnections()
        let icon = ProcessInfo.processInfo.environment["PULSE_QA_ICON"].flatMap(NSImage.init(contentsOfFile:))
        for tab in 0...2 {
            // Not a bundle, so it has no icon of its own: the app's.
            if let icon { NSApp.applicationIconImage = icon }
            SettingsWindowController.shared.show(store: store, tab: tab)
            try await Task.sleep(for: .milliseconds(500))
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.delegate === SettingsWindowController.shared })
            else { throw Failed(description: "no settings window") }
            try write(window, to: directory, "settings-\(tab)-\(suffix)")
        }
        store.stop()
        try await hardCases(home: work, to: directory, suffix: suffix)
        try? FileManager.default.removeItem(at: work)
    }

    // MARK: - Hard Cases

    /// What an ordinary week looks like, not a demo: nothing at all, a dozen sessions, long replies, a large change,
    /// the smallest window. Also prints what they cost.
    private static func hardCases(home: URL, to directory: URL, suffix: String) async throws {
        let empty = AppStore(directory: home.appendingPathComponent("empty"))
        empty.start()
        try await Task.sleep(for: .milliseconds(300))
        try await draw(NSHostingController(rootView: InboxView(store: empty)), NSSize(width: 420, height: 260),
                       to: directory, "empty-popover-\(suffix)")
        try await draw(NSHostingController(rootView: WorkbenchView(store: empty)), NSSize(width: 880, height: 580),
                       to: directory, "empty-review-\(suffix)")
        empty.stop()

        let data = home.appendingPathComponent("hard"), repo = home.appendingPathComponent("platform")
        try seedHard(data: data, repo: repo)
        let store = AppStore(directory: data)
        store.start()
        let large = SessionKey(agent: .claude, sessionID: "large", cwd: repo.path)
        try await wait("a dozen sessions") { store.projection.items.count >= 12 }
        store.select(large, tab: .summary)
        try await wait("the large change") { if case .measured = store.changesState { true } else { false } }
        try await draw(NSHostingController(rootView: InboxView(store: store)), NSSize(width: 420, height: 560),
                       to: directory, "hard-popover-\(suffix)")
        try await draw(NSHostingController(rootView: WorkbenchView(store: store)), NSSize(width: 1120, height: 720),
                       to: directory, "hard-summary-\(suffix)")
        store.setActiveTab(.diff)
        let started = ContinuousClock.now
        let window = NSHostingController(rootView: WorkbenchView(store: store))
        window.view.frame = NSRect(x: 0, y: 0, width: 1120, height: 720)
        window.view.layoutSubtreeIfNeeded()
        print("cost: laying out the large change took \(ContinuousClock.now - started)")
        try await draw(NSHostingController(rootView: WorkbenchView(store: store)), NSSize(width: 880, height: 580),
                       to: directory, "hard-diff-\(suffix)")
        for (id, name) in [("ask", "waiting"), ("run", "working")] {
            guard let item = store.projection.items.first(where: { $0.record.key.identifier == id }) else {
                throw Failed(description: "no session \(id)")
            }
            store.select(item.record.key, tab: .summary)
            try await draw(NSHostingController(rootView: WorkbenchView(store: store)), NSSize(width: 880, height: 580),
                           to: directory, "hard-\(name)-\(suffix)")
        }
        let before = cpuSeconds()
        try await Task.sleep(for: .seconds(10))
        print(String(format: "cost: idle with 12 sessions used %.2f%% of a core", (cpuSeconds() - before) * 10))
        store.stop()
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage(), children = rusage()
        getrusage(RUSAGE_SELF, &usage)
        getrusage(RUSAGE_CHILDREN, &children)
        return [usage.ru_utime, usage.ru_stime, children.ru_utime, children.ru_stime]
            .reduce(0) { $0 + Double($1.tv_sec) + Double($1.tv_usec) / 1_000_000 }
    }

    private static func seedHard(data: URL, repo: URL) throws {
        func body(_ file: Int, changed: Bool) -> String {
            (0..<80).map { line in
                changed && line % 3 == 0
                    ? "    let value\(line) = try await service.fetch(identifier: \"\(file)-\(line)\", options: [.includeArchived, .followRedirects], timeout: .seconds(30))"
                    : "    let value\(line) = compute(\(file), \(line))"
            }.joined(separator: "\n") + "\n"
        }
        let folders = ["Sources/Networking/Clients", "Sources/Storage", "Tests/NetworkingTests"]
        func write(changed: Bool) throws {
            for file in 0..<60 {
                let folder = repo.appendingPathComponent(folders[file % 3])
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try body(file, changed: changed)
                    .write(to: folder.appendingPathComponent("AccountSynchronizationCoordinator\(file).swift"), atomically: false, encoding: .utf8)
            }
        }
        try write(changed: false)
        try commitAll(repo)
        try write(changed: true)
        try saveSettings(data)

        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let db = try SQLiteStore(directory: data)
        func add(_ secondsAgo: Int64, _ agent: AgentID, _ kind: EventKind, _ name: String, _ id: String, _ cwd: String,
                 tool: String? = nil, isError: Bool = false, meta: EventMeta = EventMeta(), _ message: String = "") throws {
            _ = try db.appendEvent(PulseEvent(
                tsMs: now - secondsAgo * 1000, agent: agent, kind: kind, eventName: name, sessionID: id, cwd: cwd,
                landing: LandingHandle(detached: false, itermSessionID: "5A1C0F3E"), tool: tool, isError: isError, meta: meta, message: message
            ))
        }
        let agents: [AgentID] = [.codex, .cursor, .opencode, .claude]
        for index in 0..<9 {
            let cwd = "/Users/me/Code/project-\(index)", id = "done-\(index)"
            try add(9000 - Int64(index) * 600, agents[index % 4], .working, "UserPromptSubmit", id, cwd, "把同步任务拆成可以单独重试的步骤，并补上失败时的日志 #\(index)")
            try add(8000 - Int64(index) * 600, agents[index % 4], .turn, "Stop", id, cwd, "已经拆成三个步骤，每一步都能单独重试；失败时会写明是哪一步、第几次重试。")
        }
        let work = "/Users/me/Code/a-repository-with-quite-a-long-name"
        try add(300, .claude, .working, "UserPromptSubmit", "ask", work, "Migrate the billing tables and tell me before anything is dropped")
        try add(200, .claude, .permission, "PermissionRequest", "ask", work, tool: "Bash",
                "Bash: psql \"$DATABASE_URL\" -c 'ALTER TABLE invoices DROP COLUMN legacy_total_cents, DROP COLUMN legacy_currency' && ./scripts/backfill.sh --since 2024-01-01 --verify")
        try add(260, .codex, .working, "UserPromptSubmit", "run", work, "Speed up the search endpoint")
        for step in 0..<14 {
            try add(250 - Int64(step) * 10, .codex, .tool, "PostToolUse", "run", work, tool: step % 4 == 0 ? "Bash" : "Edit",
                    isError: step == 6, meta: EventMeta(durationMs: Int64(step) * 700), step % 4 == 0 ? "swift test --filter SearchTests" : "Sources/Search/QueryPlanner\(step).swift")
        }
        try add(500, .claude, .working, "UserPromptSubmit", "large", repo.path,
                "Move every client to the new service API. Keep the public signatures, add timeouts everywhere, and do not touch the storage format — we have a release on Thursday and cannot migrate data before that.")
        for step in 0..<30 {
            try add(480 - Int64(step) * 10, .claude, .tool, "PostToolUse", "large", repo.path, tool: "Edit", "Sources/Storage/AccountSynchronizationCoordinator\(step).swift")
        }
        try add(20, .claude, .tool, "PostToolUse", "large", repo.path, tool: "Bash", isError: true,
                meta: EventMeta(durationMs: 48_000, exitCodeKnown: true), "swift test --parallel")
        try add(2, .claude, .turn, "Stop", "large", repo.path, """
            ## All 60 clients now use the service API

            Public signatures are unchanged. **Two tests still fail**, both in `AccountSynchronizationCoordinator12`: they expect the old retry count.

            | Area | Files | Behaviour |
            | --- | --- | --- |
            | Networking | 20 | 30 s timeout, follows redirects |
            | Storage | 20 | format untouched |
            | Tests | 20 | updated for `async` |

            ```swift
            let value = try await service.fetch(identifier: id, options: [.includeArchived, .followRedirects], timeout: .seconds(30))
            guard value.isComplete else { throw SyncError.partial(value) }
            ```

            1. Decide whether three retries is right for uploads
            2. Then I can fix the two tests
               - `testRetriesTwice`
               - `testGivesUp`

            > The old client silently ignored partial responses. The new one throws.

            Which retry count do you want?
            """)
    }

    // MARK: - The Work Shown

    static func seed(data: URL, repo: URL) throws {
        let sources = repo.appendingPathComponent("Sources")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        let cart = "struct Cart {\n    var items: [Item] = []\n\n    func total() -> Int {\n        items.reduce(0) { $0 + $1.price }\n    }\n}\n"
        let file = sources.appendingPathComponent("Cart.swift")
        try cart.write(to: file, atomically: false, encoding: .utf8)
        try commitAll(repo)
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        try cart.replacingOccurrences(of: "items.reduce(0) { $0 + $1.price }", with: "Total(items).cents")
            .write(to: file, atomically: false, encoding: .utf8)
        try "struct Total {\n    let items: [Item]\n\n    init(_ items: [Item]) { self.items = items }\n\n    var cents: Int {\n        items.reduce(0) { $0 + $1.price * $1.quantity }\n    }\n}\n"
            .write(to: sources.appendingPathComponent("Total.swift"), atomically: false, encoding: .utf8)

        try saveSettings(data)

        let db = try SQLiteStore(directory: data)
        func add(_ secondsAgo: Int64, _ agent: AgentID, _ kind: EventKind, _ name: String, _ id: String, _ cwd: String,
                 tool: String? = nil, isError: Bool = false, meta: EventMeta = EventMeta(), _ message: String = "") throws {
            _ = try db.appendEvent(PulseEvent(
                tsMs: now - secondsAgo * 1000, agent: agent, kind: kind, eventName: name, sessionID: id, cwd: cwd,
                landing: LandingHandle(detached: false, itermSessionID: "5A1C0F3E"), tool: tool, isError: isError, meta: meta, message: message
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

    private static func commitAll(_ repo: URL) throws {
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
    }

    private static func saveSettings(_ data: URL) throws {
        var settings = PulseSettings()
        settings.shortcutEnabled = false
        settings.dismissedSetup = true
        try JSONEncoder().encode(settings).write(to: {
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            return data.appendingPathComponent("settings.json")
        }())
    }

    // MARK: - Pictures

    static func wait(_ what: String, until done: () -> Bool) async throws {
        for _ in 0..<150 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw Failed(description: "waited 15 s for \(what)")
    }

    private static func draw(_ content: NSViewController, _ size: NSSize, to directory: URL, _ name: String) async throws {
        let window = FrontWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        // As the app sets them up: only the review window shows its title.
        if let review = content as? NSHostingController<WorkbenchView> {
            review.sizingOptions = []
            review.sceneBridgingOptions = .all
            window.title = "Pulse"
            window.toolbarStyle = .unified
        } else {
            window.titleVisibility = .hidden
        }
        window.contentViewController = content
        window.setContentSize(size)
        window.makeKeyAndOrderFront(nil)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        NotificationCenter.default.post(name: NSWindow.didBecomeMainNotification, object: window)
        try await Task.sleep(for: .milliseconds(700))
        try write(window, to: directory, name)
        window.orderOut(nil)
    }

    /// The window as the screen shows it, glass and all, where that may be read; else drawn by the views themselves,
    /// two pixels a point.
    private static func write(_ window: NSWindow, to directory: URL, _ name: String) throws {
        guard let view = window.contentView?.superview ?? window.contentView else { throw Failed(description: "nothing in \(name)") }
        let file = directory.appendingPathComponent("\(name).png"), size = view.bounds.size
        let composed = onScreen(window, to: file)
        let bitmap = try composed ?? drawn(view, name)
        if composed == nil {
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw Failed(description: "no PNG for \(name)") }
            try png.write(to: file)
        }
        print("\(name).png \(Int(size.width))x\(Int(size.height)) \(composed == nil ? "drawn" : "composed")")
        if name.contains("diff") {
            do { try requireCode(in: view, bitmap, name) } catch { failures.append("\(error)") }
        }
    }

    private static func onScreen(_ window: NSWindow, to file: URL) -> NSBitmapImageRep? {
        guard readsScreen else { return nil }
        let done = ProcessIO.run(
            executable: "/usr/sbin/screencapture", arguments: ["-x", "-o", "-l\(window.windowNumber)", file.path],
            environment: ["PATH": "/usr/bin:/bin"], timeout: 10
        )
        guard done?.status == 0, let data = try? Data(contentsOf: file), let bitmap = NSBitmapImageRep(data: data) else {
            print("note: the screen cannot be read; windows are drawn by their views")
            readsScreen = false
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        return bitmap
    }

    private static func drawn(_ view: NSView, _ name: String) throws -> NSBitmapImageRep {
        let bitmap = try draw(view, view.bounds, name)
        // What scrolls under a toolbar is composed by the window server, and drawn blank here: draw it by itself.
        guard contains(view, NSSplitView.self), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return bitmap }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        for scroll in outermostScrollViews(view) {
            for part in [scroll.documentView, scroll.verticalRulerView].compactMap(\.self) where !part.visibleRect.isEmpty {
                var place = part.convert(part.visibleRect, to: view)
                if view.isFlipped { place.origin.y = view.bounds.height - place.maxY }
                try draw(part, part.visibleRect, name).draw(in: place)
            }
        }
        return bitmap
    }

    private static func draw(_ view: NSView, _ rect: NSRect, _ name: String) throws -> NSBitmapImageRep {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(rect.width * 2), pixelsHigh: Int(rect.height * 2),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { throw Failed(description: "no bitmap for \(name)") }
        bitmap.size = rect.size
        view.cacheDisplay(in: rect, to: bitmap)
        return bitmap
    }

    private static func contains(_ view: NSView, _ type: NSView.Type) -> Bool {
        view.isKind(of: type) || view.subviews.contains { contains($0, type) }
    }

    private static func outermostScrollViews(_ view: NSView) -> [NSScrollView] {
        if let scroll = view as? NSScrollView { return [scroll] }
        return view.subviews.flatMap(outermostScrollViews)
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
        guard area.maxX <= root.bounds.maxX + 1 else {
            throw Failed(description: "the page runs \(area.maxX - root.bounds.maxX) points past the window's edge in \(name)")
        }
        let below = root.isFlipped ? root.bounds.maxY - area.maxY : area.minY - root.bounds.minY
        guard abs(below) <= 1 else {
            throw Failed(description: "the page ends \(below) points from the window's bottom edge in \(name)")
        }
        let top = root.isFlipped ? area.minY : root.bounds.height - area.maxY
        var inked = 0
        let scale = CGFloat(bitmap.pixelsWide) / root.bounds.width
        for y in stride(from: top, to: top + area.height, by: 1) {
            for x in stride(from: area.minX + 10, to: area.maxX, by: 1) {
                guard let color = bitmap.colorAt(x: Int(x * scale), y: Int(y * scale)), color.alphaComponent > 0.5 else { continue }
                let parts = [color.redComponent, color.greenComponent, color.blueComponent]
                let light = parts.reduce(0, +) / 3
                // Text: far from the paper in either appearance (rows are only tinted).
                if NSApp.effectiveAppearance.name == .darkAqua ? light > 0.6 : light < 0.4 { inked += 1 }
            }
        }
        guard inked > 500 else { throw Failed(description: "the code is blank in \(name) (\(inked) dark points in \(area))") }
    }
}
