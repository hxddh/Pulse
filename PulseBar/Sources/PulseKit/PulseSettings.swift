import Foundation

/// User settings as a value, saved as `settings.json` (0600, `PrivateFile`).
///
/// Launch at login, global shortcut (+ chord), banners for results, quiet
/// mode snooze, and hooks connection (`hooksNudgeOff` remembers if the person
/// explicitly removed hooks). Decoding is tolerant so older v40 keys are
/// safely ignored without breaking existing installs.
package struct PulseSettings: Equatable, Codable, Sendable {
    package var launchAtLogin = false
    /// Set when the user removes the hooks: the tray stops suggesting them.
    /// Installing again clears it.
    package var hooksNudgeOff = false
    /// The global shortcut (default ⌃⌥⌘P) opens the tray on the oldest wait.
    package var globalShortcut = true
    /// The chord the global shortcut uses.
    package var shortcut: ShortcutChoice = .default
    /// A banner when a long turn finishes or fails. A wait always has one.
    package var resultBanners = true
    /// Epoch ms until which all notification banners are snoozed (0 = off).
    /// The menu-bar lamp still lights red honestly.
    package var quietUntilMs: Int64 = 0

    package init() {}

    private enum CodingKeys: String, CodingKey {
        case launchAtLogin, hooksNudgeOff, globalShortcut, shortcut, resultBanners, quietUntilMs
    }

    package init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        launchAtLogin = (try? c.decodeIfPresent(Bool.self, forKey: .launchAtLogin)) ?? false
        hooksNudgeOff = (try? c.decodeIfPresent(Bool.self, forKey: .hooksNudgeOff)) ?? false
        globalShortcut = (try? c.decodeIfPresent(Bool.self, forKey: .globalShortcut)) ?? true
        let chord = (try? c.decodeIfPresent(String.self, forKey: .shortcut)) ?? nil
        shortcut = chord.flatMap(ShortcutChoice.init(rawValue:)) ?? .default
        resultBanners = (try? c.decodeIfPresent(Bool.self, forKey: .resultBanners)) ?? true
        let quiet = (try? c.decodeIfPresent(Int64.self, forKey: .quietUntilMs)) ?? 0
        quietUntilMs = max(0, quiet)
    }

    package func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(launchAtLogin, forKey: .launchAtLogin)
        try c.encode(hooksNudgeOff, forKey: .hooksNudgeOff)
        try c.encode(globalShortcut, forKey: .globalShortcut)
        try c.encode(shortcut.rawValue, forKey: .shortcut)
        try c.encode(resultBanners, forKey: .resultBanners)
        try c.encode(quietUntilMs, forKey: .quietUntilMs)
    }

    /// Whether banners are temporarily snoozed at `nowMs`.
    package func isQuiet(at nowMs: Int64) -> Bool {
        quietUntilMs > nowMs
    }

    /// Remaining quiet duration label at `nowMs`, or nil when not snoozed.
    package func quietRemaining(at nowMs: Int64, lang: ResolvedLanguage) -> String? {
        guard quietUntilMs > nowMs else { return nil }
        let seconds = max(60, Double(quietUntilMs - nowMs) / 1000.0)
        return L10n.duration(seconds, lang)
    }

    /// One-line summary for the debug log.
    package var debugDescription: String {
        "login=\(launchAtLogin) hooksNudgeOff=\(hooksNudgeOff) shortcut=\(globalShortcut ? shortcut.display : "off") results=\(resultBanners) quiet=\(quietUntilMs)"
    }

    // MARK: - On disk

    package static let readLimit = 64 * 1024

    /// Where `settings.json` lives: next to `events.tsv`, so `PULSE_HOME`
    /// moves both. A `home` (tests) names a home directory instead.
    package static func directory(home: URL? = nil) -> URL {
        guard let home else { return EventLog.directory }
        return home.appendingPathComponent("Library/Application Support/Pulse", isDirectory: true)
    }

    /// Where `settings.json` is.
    package static func fileURL(home: URL? = nil) -> URL {
        directory(home: home).appendingPathComponent("settings.json")
    }

    /// The saved settings, or the defaults when there is no readable file.
    package static func load(home: URL? = nil) -> PulseSettings {
        loadIfPresent(home: home) ?? PulseSettings()
    }

    /// The saved settings, or nil when there is no readable `settings.json`.
    package static func loadIfPresent(home: URL? = nil) -> PulseSettings? {
        guard let data = SafeRead.regularFile(atPath: fileURL(home: home).path, limit: readLimit) else {
            return nil
        }
        return try? JSONDecoder().decode(PulseSettings.self, from: data)
    }

    @discardableResult
    package func save(home: URL? = nil) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        guard let data = try? encoder.encode(self) else { return false }
        return PrivateFile.write(data, to: Self.fileURL(home: home))
    }
}
