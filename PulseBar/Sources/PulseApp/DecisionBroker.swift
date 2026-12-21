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
///   - While a synchronous (Claude) decision is held, every application
///     activation asks again: once its terminal comes to front it yields
///     `.pass`, so the native prompt is not held behind the card.
@MainActor
final class DecisionBroker {
    weak var model: StatusStore?
    private let server: PulseSocketServer

    /// Request id → hook pid of each held synchronous (Claude) decision:
    /// what an activation re-checks. `PendingDecision` carries no pid.
    private var heldHookPIDs: [String: Int32] = [:]
    /// Ids whose cancel (EOF / timeout) landed before their request: the
    /// two arrive by separate main-actor hops. Bounded, oldest first.
    private var cancelledUnseen: [String] = []
    static let cancelledUnseenLimit = 64
    private var activationObserver: NSObjectProtocol?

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
        heldHookPIDs.removeAll()
        updateActivationObserver()
    }

    /// Resolves the live pending decision for `key` with an explicit verdict
    /// (`.allow`, `.deny`, or `.pass` to hand back to the terminal). An
    /// `id` names the request the person saw: when another request has
    /// replaced it, nothing is answered.
    @discardableResult
    func resolve(key: SessionKey, id: String? = nil, verdict: DecisionVerdict) -> Bool {
        guard let model, let pending = model.pendingDecisions[key] else { return false }
        if let id, pending.id != id {
            DebugLog.write("decision refused: stale id")
            return false
        }
        var next = model.pendingDecisions
        next.removeValue(forKey: key)
        model.land(\.pendingDecisions, next)
        heldHookPIDs.removeValue(forKey: pending.id)
        updateActivationObserver()
        let delivered = server.resolve(id: pending.id, verdict: verdict)
        // Only an answer the agent received closes the wait: one that did
        // not arrive leaves the row red and its banner up — the prompt is
        // open in the terminal.
        if delivered, verdict == .allow || verdict == .deny {
            model.notifier.dismissed(key)
            model.markAnswered(key)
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

    func handleIncoming(_ request: DecisionRequest) {
        // Its cancel came first: the client is gone, nothing to show.
        if let index = cancelledUnseen.firstIndex(of: request.id) {
            cancelledUnseen.remove(at: index)
            return
        }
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
            heldHookPIDs.removeValue(forKey: existing.id)
            _ = server.resolve(id: existing.id, verdict: .pass)
        }
        if request.agent == .claude {
            heldHookPIDs[request.id] = request.hookPID
        }
        updateActivationObserver()
        var next = model.pendingDecisions
        next[pending.key] = pending
        model.land(\.pendingDecisions, next)
        model.engine.nudgeFromSocket()
    }

    func handleCancelled(id: String) {
        heldHookPIDs.removeValue(forKey: id)
        updateActivationObserver()
        guard let model,
              let entry = model.pendingDecisions.first(where: { $0.value.id == id }) else {
            // Not seen yet: its request is still on the way — drop it then.
            cancelledUnseen.append(id)
            if cancelledUnseen.count > Self.cancelledUnseenLimit {
                cancelledUnseen.removeFirst(cancelledUnseen.count - Self.cancelledUnseenLimit)
            }
            return
        }
        var next = model.pendingDecisions
        next.removeValue(forKey: entry.key)
        model.land(\.pendingDecisions, next)
    }

    /// An application came to front: pass every held Claude decision whose
    /// terminal is now frontmost, so its native prompt answers at once.
    func frontmostChanged() {
        guard let model else { return }
        let held = model.pendingDecisions.values.filter { $0.agent == .claude }
        for pending in held {
            guard let hookPID = heldHookPIDs[pending.id],
                  isHookFrontmost(hookPID) == true else { continue }
            _ = resolve(key: pending.key, verdict: .pass)
            DebugLog.write("decision passed: terminal came to front")
        }
        // Drop pids whose decision left by a path this broker did not see.
        let live = Set(model.pendingDecisions.values.map(\.id))
        heldHookPIDs = heldHookPIDs.filter { live.contains($0.key) }
        updateActivationObserver()
    }

    /// Observe activations only while a synchronous decision is held.
    private func updateActivationObserver() {
        let center = NSWorkspace.shared.notificationCenter
        if heldHookPIDs.isEmpty {
            if let token = activationObserver {
                center.removeObserver(token)
                activationObserver = nil
            }
        } else if activationObserver == nil {
            activationObserver = center.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.frontmostChanged()
                }
            }
        }
    }
}
