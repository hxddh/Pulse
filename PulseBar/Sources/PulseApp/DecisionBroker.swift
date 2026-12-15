import AppKit
import Foundation
import PulseKit

/// Bridges `PulseSocketServer` (0600 local Unix domain socket) with the main
/// actor's `StatusStore` and `ScanEngine`.
///
/// - Live event pings wake `ScanEngine` immediately (sub-millisecond latency).
/// - Live `DecisionRequest`s are checked against `NSWorkspace.shared.frontmostApplication`
///   right here inside the running app (so `pulse-hook` links ZERO AppKit!):
///   - If the user is already looking at the agent's terminal for a synchronous
///     hook (Claude), immediately yields `.pass` so the native prompt appears
///     with zero delay.
///   - Otherwise attaches a `PendingDecision` to `StatusStore.pendingDecisions`
///     and wakes `ScanEngine`, holding the socket open until the user clicks
///     Allow / Deny / Terminal, answers in the vendor TUI (EOF), or times out.
@MainActor
final class DecisionBroker {
    weak var model: StatusStore?
    private let server: PulseSocketServer

    /// Hook for tests to override frontmost detection.
    var isHookFrontmost: (Int32) -> Bool? = { pid in
        guard pid > 1 else { return nil }
        return PromptVisibility.promptIsFrontmost(selfPID: pid)
    }

    init(socketPath: String = PulseSocket.path()) {
        server = PulseSocketServer(socketPath: socketPath)
    }

    func start() {
        server.onPing = { [weak self] in
            Task { @MainActor [weak self] in
                self?.model?.engine.nudgeFromSocket()
            }
        }
        server.onDecisionRequest = { [weak self] request in
            Task { @MainActor [weak self] in
                self?.handleIncoming(request)
            }
        }
        // `pulse-hook` links no AppKit: it asks here whether its prompt is
        // in front (the log's `front` column). NSWorkspace answers off the
        // main thread.
        server.onFrontQuery = { pid in
            pid > 1 ? PromptVisibility.promptIsFrontmost(selfPID: pid) : nil
        }
        server.onDecisionCancelled = { [weak self] id in
            Task { @MainActor [weak self] in
                self?.handleCancelled(id: id)
            }
        }
        if server.start() {
            DebugLog.write("socket server listening")
        }
    }

    func stop() {
        server.stop()
    }

    /// Resolves the live pending decision for `key` with an explicit verdict
    /// (`.allow`, `.deny`, or `.pass` to hand back to the terminal).
    @discardableResult
    func resolve(key: SessionKey, verdict: DecisionVerdict) -> Bool {
        guard let model, let pending = model.pendingDecisions[key] else { return false }
        var next = model.pendingDecisions
        next.removeValue(forKey: key)
        model.land(\.pendingDecisions, next)
        let delivered = server.resolve(id: pending.id, verdict: verdict)
        if verdict == .allow || verdict == .deny {
            model.notifier.dismissed(key)
        }
        DebugLog.write("decision resolved verdict=\(verdict.rawValue) delivered=\(delivered)")
        return delivered
    }

    /// Yield `.pass` for any pending decision on `key` before jumping to its
    /// terminal so a synchronous hook (Claude) shows its native prompt at once.
    func passIfPending(key: SessionKey) {
        guard let model, model.pendingDecisions[key] != nil else { return }
        _ = resolve(key: key, verdict: .pass)
    }

    private func handleIncoming(_ request: DecisionRequest) {
        guard let model else {
            _ = server.resolve(id: request.id, verdict: .pass)
            return
        }
        // If the person is already looking straight at the terminal for a
        // synchronous hook, yield `.pass` immediately so the native prompt
        // opens with zero delay.
        if request.agent == .claude, isHookFrontmost(request.hookPID) == true {
            _ = server.resolve(id: request.id, verdict: .pass)
            model.engine.nudgeFromSocket()
            return
        }
        let pending = PendingDecision(from: request)
        if let existing = model.pendingDecisions[pending.key], existing.id != pending.id {
            _ = server.resolve(id: existing.id, verdict: .pass)
        }
        var next = model.pendingDecisions
        next[pending.key] = pending
        model.land(\.pendingDecisions, next)
        model.engine.nudgeFromSocket()
    }

    private func handleCancelled(id: String) {
        guard let model else { return }
        guard let entry = model.pendingDecisions.first(where: { $0.value.id == id }) else { return }
        var next = model.pendingDecisions
        next.removeValue(forKey: entry.key)
        model.land(\.pendingDecisions, next)
    }
}
