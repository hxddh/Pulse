import Foundation

/// Which results get a banner, and when — in memory only, like `WaitLedger`.
///
/// A result earns one when the person has likely stopped watching: its turn
/// took `minimumTurnMs`, or it failed. One already there at launch, one the
/// person is looking at and one that stopped being a result get none.
/// Results that land together share a banner: it goes out `settleMs` after
/// the first of them, and is withdrawn once every result it names was looked
/// at, continued or gone. Pure: `WaitNotifier` owns one.
package struct ResultLedger: Equatable {
    /// A turn shorter than this is one the person sat through.
    package static let minimumTurnMs: Int64 = 2 * 60 * 1000
    /// How long the first result of a batch waits for others.
    package static let settleMs: Int64 = 4_000

    package enum Stage: Equatable {
        /// No banner: too short, already seen, or turned off.
        case silent
        /// Owed since this time.
        case owed(sinceMs: Int64)
        /// Handed to Notification Center.
        case posted(bannerID: String)
    }

    package struct Result: Equatable {
        /// When the turn ended: which result this is.
        package var sinceMs: Int64
        package var stage: Stage
    }

    package private(set) var results: [SessionKey: Result] = [:]

    package init() {}

    /// Whether a result is worth a banner, from what its turn said. An
    /// unknown start is not a long turn.
    package static func isWorthABanner(_ row: AgentRow, facts: SessionFacts) -> Bool {
        guard let since = row.turnSinceMs else { return false }
        if row.isFailedTurn { return true }
        return facts.turnStartMs > 0 && since - facts.turnStartMs >= minimumTurnMs
    }

    /// Bring the results in line with a projection. Returns the banner ids
    /// nothing open is named by any more.
    package mutating func reconcile(
        rows: [AgentRow], nowMs: Int64, silent: Bool = false, facts: (SessionKey) -> SessionFacts
    ) -> Set<String> {
        let before = bannerIDs
        var next: [SessionKey: Result] = [:]
        for row in rows {
            guard let since = row.turnSinceMs else { continue }
            if var known = results[row.key], known.sinceMs == since {
                // Turned off, or looked at, before its banner went out.
                if silent, case .owed = known.stage { known.stage = .silent }
                next[row.key] = known
            } else {
                let owed = !silent && Self.isWorthABanner(row, facts: facts(row.key))
                next[row.key] = Result(sinceMs: since, stage: owed ? .owed(sinceMs: nowMs) : .silent)
            }
        }
        results = next
        return before.subtracting(bannerIDs)
    }

    /// The results owed a banner, oldest first.
    package var owed: [SessionKey] {
        results.compactMap { key, result -> (SessionKey, Int64)? in
            if case .owed = result.stage { return (key, result.sinceMs) }
            return nil
        }
        .sorted { ($0.1, $0.0) < ($1.1, $1.0) }
        .map(\.0)
    }

    /// How long until the owed results go out together; nil none is owed.
    package func dueInMs(nowMs: Int64) -> Int64? {
        let first = results.values.compactMap { result -> Int64? in
            if case .owed(let since) = result.stage { return since }
            return nil
        }.min()
        return first.map { max(0, $0 + Self.settleMs - nowMs) }
    }

    /// The person is looking at these: no banner for them.
    package mutating func silence(_ keys: [SessionKey]) {
        for key in keys {
            if case .owed? = results[key]?.stage { results[key]?.stage = .silent }
        }
    }

    package mutating func posted(_ keys: [SessionKey], bannerID: String) {
        for key in keys { results[key]?.stage = .posted(bannerID: bannerID) }
    }

    /// Whether any result this banner names is still open. The banner of a
    /// result that closed while it was being delivered is withdrawn.
    package func isOpen(bannerID: String) -> Bool { bannerIDs.contains(bannerID) }

    /// The open results a banner names.
    package func keys(bannerID: String) -> Set<SessionKey> {
        Set(results.filter { $0.value.stage == .posted(bannerID: bannerID) }.keys)
    }

    private var bannerIDs: Set<String> {
        Set(results.values.compactMap { result in
            if case .posted(let id) = result.stage { return id }
            return nil
        })
    }
}

/// One banner for one result, or for several that landed together. Pure.
package struct ResultBanner: Equatable {
    package var id: String
    package var title: String
    package var subtitle: String
    package var body: String
    /// The row a click goes to; nil opens the tray on the results.
    package var target: SessionKey?

    package static func make(
        _ rows: [AgentRow], facts: (SessionKey) -> SessionFacts,
        changes: (SessionKey) -> TurnChanges? = { _ in nil }, lang: ResolvedLanguage
    ) -> ResultBanner? {
        func t(_ key: L10n.Key) -> String { L10n.t(key, lang) }
        guard let first = rows.first else { return nil }
        if rows.count == 1 {
            let said = facts(first.key)
            let state = String(format: t(first.isFailedTurn ? .bannerFailed : .bannerDone), first.agent.displayName)
            // What it did, then what it ended on: the question or the test
            // that still fails is in the last line.
            let words = TrayRowModel.truncate(first.isFailedTurn ? said.lastError : TurnWords.opening(said.lastWords), 160)
            let end = first.isFailedTurn ? "" : TurnWords.closing(said.lastWords, limit: 120)
            let did = TrayRowModel.turnFacts(row: first, facts: said, changes: changes(first.key), lang: lang)
            let body = [words, end, did].filter { !$0.isEmpty }.joined(separator: "\n")
            return ResultBanner(
                id: "pulse-result-\(first.turnSinceMs ?? 0)-\(first.key.description.replacingOccurrences(of: "|", with: "-"))",
                title: first.project.isEmpty ? state : "\(state) · \(first.project)",
                subtitle: first.usefulTask.map { TrayRowModel.truncate($0, 80) } ?? "",
                body: body.isEmpty ? t(first.isFailedTurn ? .failedTurn : .yourTurn) : body,
                target: first.key
            )
        }
        let names = rows.map { row in
            row.usefulTask.map { TrayRowModel.truncate($0, 40) }
                ?? (row.project.isEmpty ? row.agent.displayName : row.project)
        }
        return ResultBanner(
            id: "pulse-results-\(first.turnSinceMs ?? 0)-\(rows.count)",
            title: String(format: t(.headResults), rows.count),
            subtitle: "",
            body: L10n.joinNames(names, lang),
            target: nil
        )
    }
}
