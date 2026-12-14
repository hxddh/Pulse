import Carbon.HIToolbox
import Foundation

/// Global Carbon hot key — no Accessibility or Input Monitoring permission,
/// and macOS refuses any chord another app holds. Opens/closes the tray on
/// the oldest wait (`ShortcutChoice`, default ⌃⌥⌘P).
@MainActor
final class GlobalShortcut {
    static let shared = GlobalShortcut()

    private static let signature = OSType(0x5055_4C53) // "PULS"
    private static let trayHotKeyID: UInt32 = 1

    var onPress: (() -> Void)?
    private(set) var registered = false
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?

    static func keys(_ choice: ShortcutChoice) -> (code: UInt32, modifiers: UInt32) {
        switch choice {
        case .controlOptionCommandP: return (UInt32(kVK_ANSI_P), UInt32(cmdKey | optionKey | controlKey))
        case .optionCommandP: return (UInt32(kVK_ANSI_P), UInt32(cmdKey | optionKey))
        case .controlOptionSpace: return (UInt32(kVK_Space), UInt32(optionKey | controlKey))
        }
    }

    private func ensureHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ -> OSStatus in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    GlobalShortcut.shared.onPress?()
                }
            }
            return noErr
        }, 1, &spec, nil, &handler)
    }

    @discardableResult
    func set(enabled: Bool, choice: ShortcutChoice = .default) -> Bool {
        if let hotKey {
            UnregisterEventHotKey(hotKey)
            self.hotKey = nil
        }
        registered = false
        guard enabled else { return false }
        ensureHandler()
        let id = EventHotKeyID(signature: Self.signature, id: Self.trayHotKeyID)
        var ref: EventHotKeyRef?
        let chord = Self.keys(choice)
        let status = RegisterEventHotKey(chord.code, chord.modifiers, id, GetApplicationEventTarget(), 0, &ref)
        hotKey = status == noErr ? ref : nil
        registered = hotKey != nil
        DebugLog.write("shortcut \(registered ? "registered" : "refused status=\(status)")")
        return registered
    }
}
