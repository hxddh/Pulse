import AppKit
import Carbon
import Darwin
import Foundation
import PulseKit
import ServiceManagement

// MARK: - Carbon Global Hotkey (Preset + Custom Shortcut Recorder, Zero Accessibility Needed)

@MainActor
package final class GlobalShortcut {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    package private(set) var registrationFailed = false
    private var onTrigger: (@MainActor () -> Void)?

    package init() {}

    deinit {
        // Cleanup is performed explicitly via unregister() before deallocation.
    }

    package func configure(
        enabled: Bool,
        preset: ShortcutPreset,
        custom: CustomShortcut? = nil,
        onTrigger: @escaping @MainActor () -> Void
    ) {
        unregister()
        self.onTrigger = onTrigger
        registrationFailed = false
        guard enabled else { return }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData -> OSStatus in
                guard let userData else { return noErr }
                let mgr = Unmanaged<GlobalShortcut>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    mgr.onTrigger?()
                }
                return noErr
            },
            1,
            &eventSpec,
            selfPtr,
            &handlerRef
        )
        guard installStatus == noErr else {
            registrationFailed = true
            return
        }

        let (keyCode, modifiers): (UInt32, UInt32)
        if let custom {
            keyCode = custom.keyCode
            modifiers = custom.carbonModifiers
        } else {
            (keyCode, modifiers) = Self.carbonKey(for: preset)
        }

        let hotKeyID = EventHotKeyID(signature: OSType(0x504C5345), id: 1) // 'PLSE'
        let regStatus = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        if regStatus != noErr {
            registrationFailed = true
            unregister()
        }
    }

    package func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
            self.hotKeyRef = nil
        }
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
    }

    package static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mods: UInt32 = 0
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        return mods
    }

    package static func displayLabel(keyCode: UInt32, carbonModifiers: UInt32) -> String {
        var out = ""
        if (carbonModifiers & UInt32(controlKey)) != 0 { out += "⌃" }
        if (carbonModifiers & UInt32(optionKey)) != 0 { out += "⌥" }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { out += "⇧" }
        if (carbonModifiers & UInt32(cmdKey)) != 0 { out += "⌘" }
        out += keyName(for: keyCode)
        return out
    }

    private static func keyName(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_ANSI_Grave: return "`"
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        default: return "#\(keyCode)"
        }
    }

    private static func carbonKey(for preset: ShortcutPreset) -> (UInt32, UInt32) {
        switch preset {
        case .ctrlOptCmdP:
            return (UInt32(kVK_ANSI_P), UInt32(controlKey | optionKey | cmdKey))
        case .optCmdP:
            return (UInt32(kVK_ANSI_P), UInt32(optionKey | cmdKey))
        case .ctrlOptSpace:
            return (UInt32(kVK_Space), UInt32(controlKey | optionKey))
        }
    }
}

// MARK: - Login Item (SMAppService)

package enum LoginItemStatus: Equatable, Sendable {
    case enabled
    case requiresApproval
    case disabled
    case unavailable
}

package enum LoginItemManager {
    package static func currentStatus() -> LoginItemStatus {
        guard Bundle.main.bundleIdentifier != nil else { return .unavailable }
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .requiresApproval
        case .notRegistered, .notFound: return .disabled
        @unknown default: return .unavailable
        }
    }

    @discardableResult
    package static func setEnabled(_ enabled: Bool) -> LoginItemStatus {
        guard Bundle.main.bundleIdentifier != nil else { return .unavailable }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // Reflect actual system status below.
        }
        return currentStatus()
    }
}

// MARK: - Single Instance Guard

package final class SingleInstanceGuard {
    package static let reopenNotification = Notification.Name("\(PulseVersion.bundleID).reopen")
    private var lockFD: Int32 = -1

    package init() {}

    deinit {
        if lockFD >= 0 {
            Darwin.close(lockFD)
        }
    }

    package func acquire(directory: URL = SQLiteStore.defaultDirectory()) -> Bool {
        try? SQLiteStore.ensurePrivateDirectory(directory)
        let lockPath = directory.appendingPathComponent("pulse.lock").path
        let fd = Darwin.open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return true }
        var fl = Darwin.flock(
            l_start: 0,
            l_len: 0,
            l_pid: 0,
            l_type: Int16(F_WRLCK),
            l_whence: Int16(SEEK_SET)
        )
        if Darwin.fcntl(fd, F_SETLK, &fl) == 0 {
            self.lockFD = fd
            return true
        }
        Darwin.close(fd)
        return false
    }

    package static func signalRunningInstance() {
        DistributedNotificationCenter.default().postNotificationName(
            reopenNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}
