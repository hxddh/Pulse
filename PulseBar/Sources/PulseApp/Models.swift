import AppKit
import Foundation
import PulseKit
import os

// MARK: - Version & Identity (Single Source of Truth)

package enum PulseVersion {
    package static let semver = "47.0.0"
    package static let bundleID = "io.github.hxddh.pulse"
    package static let releasesURL = URL(string: "https://github.com/hxddh/Pulse/releases")!

    package static var gitCommit: String {
        (Bundle.main.object(forInfoDictionaryKey: "PulseGitCommit") as? String) ?? "dev"
    }

    package static var buildDate: String {
        (Bundle.main.object(forInfoDictionaryKey: "PulseBuildDate") as? String) ?? ""
    }

    package static var distributionChannel: String {
        (Bundle.main.object(forInfoDictionaryKey: "PulseDistributionChannel") as? String) ?? "dev"
    }

    package static var isNotarized: Bool {
        (Bundle.main.object(forInfoDictionaryKey: "PulseNotarized") as? String) == "true"
    }

    package static var bundleShortVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    package static var displayVersion: String {
        guard let bundled = bundleShortVersion else { return "\(semver)-dev" }
        return bundled == semver ? semver : "\(semver)≠\(bundled)"
    }
}

// MARK: - Safe Resource Bundle & Image Cache (Never Uses Bundle.module)

package enum PulseResources {
    private struct CachedImage: @unchecked Sendable {
        let image: NSImage
    }

    private static let bundleName = "PulseBar_PulseApp.bundle"
    private static let cache = OSAllocatedUnfairLock(initialState: [String: CachedImage]())

    package static let bundle: Bundle? = {
        var candidates: [URL] = []
        if let resourceURL = Bundle.main.resourceURL {
            candidates.append(resourceURL.appendingPathComponent(bundleName))
        }
        if let execURL = Bundle.main.executableURL {
            candidates.append(execURL.deletingLastPathComponent().appendingPathComponent(bundleName))
            candidates.append(execURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/\(bundleName)"))
        }
        candidates.append(Bundle.main.bundleURL.appendingPathComponent(bundleName))

        for url in candidates {
            if let b = Bundle(url: url) { return b }
        }
        return nil
    }()

    package static func image(relativePath: String, template: Bool = true) -> NSImage? {
        let key = "\(relativePath)#\(template)"
        if let cached = cache.withLock({ $0[key] }) {
            return cached.image
        }
        guard let b = bundle else { return nil }
        let pathURL = URL(fileURLWithPath: relativePath)
        let ext = pathURL.pathExtension
        let name = pathURL.deletingPathExtension().lastPathComponent
        let subdir = pathURL.deletingLastPathComponent().path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let fileURL = b.url(
            forResource: name,
            withExtension: ext.isEmpty ? nil : ext,
            subdirectory: subdir.isEmpty || subdir == "." ? nil : subdir
        ),
        let img = NSImage(contentsOf: fileURL)
        else { return nil }
        img.isTemplate = template
        let boxed = CachedImage(image: img)
        cache.withLock { $0[key] = boxed }
        return img
    }

    package static func agentIcon(for agent: AgentID) -> NSImage? {
        image(relativePath: "AgentIcons/\(agent.iconName).png", template: true)
    }

    package static func brandMark() -> NSImage? {
        image(relativePath: "Brand/pulse-mark.png", template: true)
    }
}

// MARK: - Packaged Binary Self-Test (`--selftest`)

package enum PulseSelfTest {
    package static func run() -> Bool {
        guard PulseResources.brandMark() != nil else {
            fputs("selftest FAIL: missing Brand/pulse-mark.png\n", stderr)
            return false
        }
        for agent in AgentID.allCases {
            guard PulseResources.agentIcon(for: agent) != nil else {
                fputs("selftest FAIL: missing AgentIcons/\(agent.iconName).png\n", stderr)
                return false
            }
        }
        // Verify SQLite WAL round-trip in a temporary directory.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-selftest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            let store = try SQLiteStore(directory: tmp)
            let seq = try store.appendEvent(PulseEvent(
                tsMs: 1_700_000_000_000,
                agent: .claude,
                kind: .working,
                eventName: "UserPromptSubmit",
                sessionID: "selftest",
                message: "hello"
            ))
            let events = try store.readEvents(afterSeq: 0)
            guard seq > 0, events.count == 1 else {
                fputs("selftest FAIL: sqlite round-trip mismatch\n", stderr)
                return false
            }
        } catch {
            fputs("selftest FAIL: sqlite error \(error)\n", stderr)
            return false
        }
        fputs("selftest OK (Pulse \(PulseVersion.semver), \(AgentID.allCases.count) agents)\n", stdout)
        return true
    }
}
