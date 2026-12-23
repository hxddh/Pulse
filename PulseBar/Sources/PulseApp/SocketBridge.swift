import Foundation
import PulseKit

/// The app's end of `pulse.sock`: a hook's ping reads the log at once, and
/// `pulse-hook` — which links no AppKit — asks here whether its prompt is in
/// front (the log's `front` column). Nothing an agent waits on goes through.
@MainActor
final class SocketBridge {
    weak var model: StatusStore?
    private let server: PulseSocketServer

    init(socketPath: String = PulseSocket.path()) {
        server = PulseSocketServer(socketPath: socketPath)
    }

    func start() {
        server.onPing = { [weak self] in
            Task { @MainActor [weak self] in
                self?.model?.engine.nudgeFromSocket()
            }
        }
        // NSWorkspace answers off the main thread.
        server.onFrontQuery = { pid in
            pid > 1 ? PromptVisibility.promptIsFrontmost(selfPID: pid) : nil
        }
        if server.start() {
            DebugLog.write("socket server listening")
        }
    }

    func stop() { server.stop() }
}
