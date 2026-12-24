import Foundation

/// Asks Git what a turn changed, once, as it ends — and which sessions share
/// a folder. Git runs on one background queue, one repository at a time; the
/// answers land in `StatusStore.changes` / `together` and nowhere else.
///
/// A result already older than `freshMs` when it is first seen (Pulse was
/// not running) is not read: the files have moved on since, and a number
/// would be a guess. Its window still opens, on a click.
@MainActor
final class ChangeWatcher {
    static let freshMs: Int64 = 60_000
    /// Other worktrees compared with, at most.
    nonisolated static let maxOthers = 4

    weak var model: StatusStore?
    /// The result (when its turn ended) each session was read for.
    private var asked: [SessionKey: Int64] = [:]
    /// The repository folder of each working folder met; "" for none.
    private var roots: [String: String] = [:]
    private var resolving: Set<String> = []
    private static let queue = DispatchQueue(label: PulseVersion.bundleID + ".changes", qos: .utility)

    /// A session's stretch of work, before its folder is resolved.
    private struct Stretch: Sendable {
        var key: SessionKey
        var cwd: String
        var startMs: Int64
        var endMs: Int64?
        /// A result nobody has looked at.
        var unseen: Bool

        func work(root: String) -> TurnOverlap.Work {
            TurnOverlap.Work(key: key, root: root, startMs: startMs, endMs: endMs)
        }
    }

    func landed(nowMs: Int64) {
        guard let model, !model.previewFixtureActive else { return }
        var results: [SessionKey: Int64] = [:]
        for row in model.rows { if let since = row.turnSinceMs { results[row.key] = since } }
        asked = asked.filter { results[$0.key] == $0.value }
        model.land(\.changes, model.changes.filter { asked[$0.key] != nil })

        let stretches = model.rows.compactMap { stretch($0, model: model) }
        resolve(Set(stretches.map(\.cwd)))
        model.land(\.together, TurnOverlap.together(stretches.map { $0.work(root: roots[$0.cwd] ?? "") }))

        for row in model.rows {
            guard let since = row.turnSinceMs, asked[row.key] == nil else { continue }
            asked[row.key] = since
            guard nowMs - since <= Self.freshMs, let mine = stretches.first(where: { $0.key == row.key }) else { continue }
            measure(mine, since: since, others: stretches.filter { $0.key != row.key })
        }
    }

    private func stretch(_ row: AgentRow, model: StatusStore) -> Stretch? {
        guard !row.cwd.isEmpty, !row.isProcessOnly else { return nil }
        let facts = model.facts(for: row.key)
        guard facts.turnStartMs > 0 else { return nil }
        // A turn somebody has already looked at ended with its last activity.
        let end = row.turnSinceMs ?? (row.isRunning || row.isBlocked ? nil : max(facts.turnStartMs, facts.activityMs))
        return Stretch(key: row.key, cwd: row.cwd, startMs: facts.turnStartMs, endMs: end, unseen: row.isYourTurn)
    }

    /// Find the repository of folders not met before, off the main thread:
    /// one on a sleeping volume never holds a click.
    private func resolve(_ folders: Set<String>) {
        let new = folders.subtracting(resolving).filter { roots[$0] == nil }
        roots = roots.filter { folders.contains($0.key) }
        guard !new.isEmpty else { return }
        resolving.formUnion(new)
        Self.queue.async { [weak self] in
            let found = new.map { ($0, GitChanges.root(cwd: $0) ?? "") }
            Task { @MainActor [weak self] in
                guard let self else { return }
                for (folder, root) in found { self.roots[folder] = root }
                self.resolving.subtract(new)
                self.landed(nowMs: ScanEngine.nowMs())
            }
        }
    }

    private func measure(_ mine: Stretch, since: Int64, others: [Stretch]) {
        Self.queue.async { [weak self] in
            let changes = Self.read(mine, others: others)
            Task { @MainActor [weak self] in
                guard let self, let model = self.model, self.asked[mine.key] == since, let changes else { return }
                var next = model.changes
                next[mine.key] = changes
                model.land(\.changes, next)
                DebugLog.write("changes read files=\(changes.files.count) shared=\(changes.sharedWith.count) clashes=\(changes.clashes.count)")
            }
        }
    }

    /// On the queue: this turn's changes, and who else was at them.
    private nonisolated static func read(_ mine: Stretch, others: [Stretch]) -> TurnChanges? {
        guard let git = GitChanges.executable(), let root = GitChanges.root(cwd: mine.cwd),
              var changes = GitChanges.measure(root: root, sinceMs: mine.startMs, git: git) else { return nil }
        let placed = others.compactMap { other in GitChanges.root(cwd: other.cwd).map { (other, $0) } }
        changes.sharedWith = TurnOverlap.shared(mine.work(root: root), among: placed.map { $0.0.work(root: $0.1) })
        guard !changes.files.isEmpty else { return changes }
        // Another worktree of this repository, its work still going on or
        // not looked at yet.
        let elsewhere = placed.filter { $0.1 != root && ($0.0.endMs == nil || $0.0.unseen) }.prefix(maxOthers)
        guard !elsewhere.isEmpty else { return changes }
        let common = GitChanges.commonFolder(root: root, git: git)
        let measured = elsewhere.compactMap { other, place -> (agent: AgentID, changes: TurnChanges)? in
            guard !common.isEmpty, GitChanges.commonFolder(root: place, git: git) == common,
                  let theirs = GitChanges.measure(root: place, sinceMs: other.startMs, git: git) else { return nil }
            return (other.key.agent, theirs)
        }
        changes.clashes = TurnOverlap.clashes(changes, measured)
        return changes
    }
}
