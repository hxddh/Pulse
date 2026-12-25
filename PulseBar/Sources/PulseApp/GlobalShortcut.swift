import AppKit
import Carbon
import Darwin
import Foundation
import PulseKit
import ServiceManagement

// MARK: - Carbon Global Hotkey (Zero Accessibility Permission Needed)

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

    package func configure(enabled: Bool, preset: ShortcutPreset, onTrigger: @escaping @MainActor () -> Void) {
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

        let (keyCode, modifiers) = Self.carbonKey(for: preset)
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
