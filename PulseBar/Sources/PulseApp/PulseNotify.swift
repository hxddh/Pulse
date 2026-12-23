import AppKit
import Foundation
import UserNotifications

final class PulseNotifyDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let options: UNNotificationPresentationOptions = notification.request.content.sound == nil
            ? [.banner]
            : [.banner, .sound]
        completionHandler(options)
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let agent = info["agent"] as? String ?? ""
        let session = info["session"] as? String ?? ""
        let rowKey = info["rowKey"] as? String ?? ""
        let bannerID = response.notification.request.identifier
        let intent = BannerIntent.decide(
            actionID: response.actionIdentifier,
            dismissActionID: UNNotificationDismissActionIdentifier
        )
        DispatchQueue.main.async {
            let notifier = AppServices.store.notifier
            switch intent {
            case .go:
                notifier.handleBannerClick(agent: agent, session: session, rowKey: rowKey)
            case .ignore:
                notifier.handleBannerIgnore(rowKey: rowKey)
            case .seen:
                notifier.handleBannerSeen(bannerID: bannerID)
            case .nothing:
                break
            }
        }
        completionHandler()
    }
}

enum PulseNotify {
    private static var center: UNUserNotificationCenter? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        return UNUserNotificationCenter.current()
    }
    nonisolated(unsafe) private static let delegate = PulseNotifyDelegate()

    static let waitingCategoryID = "pulse.waiting"
    static let resultCategoryID = "pulse.result"

    static func registerCategories(lang: ResolvedLanguage) {
        guard let center else { return }
        let focus = UNNotificationAction(
            identifier: BannerIntent.goActionID,
            title: L10n.t(.notifFocus, lang),
            options: [.foreground]
        )
        let ignore = UNNotificationAction(
            identifier: BannerIntent.ignoreActionID,
            title: L10n.t(.ignoreWait, lang),
            options: []
        )
        let seen = UNNotificationAction(
            identifier: BannerIntent.seenActionID,
            title: L10n.t(.markSeen, lang),
            options: []
        )
        let resultCategory = UNNotificationCategory(
            identifier: resultCategoryID,
            actions: [focus, seen],
            intentIdentifiers: [],
            options: []
        )
        let waitingCategory = UNNotificationCategory(
            identifier: waitingCategoryID,
            actions: [focus, ignore],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([resultCategory, waitingCategory])
    }

    static func configure(onAuthorization: @escaping (Bool?) -> Void) {
        guard let center else {
            onAuthorization(false)
            return
        }
        center.delegate = delegate
        authorizationHandler = onAuthorization
        refreshAuthorization()
    }

    nonisolated(unsafe) private static var authorizationHandler: ((Bool?) -> Void)?

    static func requestAuthorizationAfterUserAction() {
        guard let center else { return }
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else {
                refreshAuthorization()
                return
            }
            Self.center?.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                authorizationHandler?(granted)
            }
        }
    }

    static func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") {
            NSWorkspace.shared.open(url)
        }
    }

    private static let timeSensitiveAllowed = Guarded(false)

    static func refreshAuthorization() {
        guard let center else { return }
        center.getNotificationSettings { settings in
            let timeSensitive = settings.timeSensitiveSetting == .enabled
            timeSensitiveAllowed.withValue { $0 = timeSensitive }
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                authorizationHandler?(true)
            case .denied:
                authorizationHandler?(false)
            case .notDetermined:
                authorizationHandler?(nil)
            @unknown default:
                authorizationHandler?(false)
            }
        }
    }

    static func withdraw(ids: [String]) {
        guard let center, !ids.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: ids)
        center.removePendingNotificationRequests(withIdentifiers: ids)
    }

    static func postWaiting(
        id: String,
        banner: WaitingBanner,
        agent: String,
        session: String = "",
        rowKey: String = "",
        completion: @escaping (Bool) -> Void = { _ in }
    ) {
        guard let center else {
            completion(false)
            return
        }
        center.removeDeliveredNotifications(withIdentifiers: [id])
        center.removePendingNotificationRequests(withIdentifiers: [id])
        let content = UNMutableNotificationContent()
        content.title = ContentSanitizer.redact(banner.title)
        if !banner.subtitle.isEmpty { content.subtitle = ContentSanitizer.redact(banner.subtitle) }
        content.body = ContentSanitizer.redact(banner.body)
        content.sound = .default
        content.threadIdentifier = banner.threadID
        if timeSensitiveAllowed.snapshot {
            content.interruptionLevel = .timeSensitive
        }
        if !rowKey.isEmpty || !agent.isEmpty {
            content.categoryIdentifier = waitingCategoryID
        }
        var info: [String: Any] = [:]
        if !agent.isEmpty { info["agent"] = agent }
        if !session.isEmpty { info["session"] = session }
        if !rowKey.isEmpty { info["rowKey"] = rowKey }
        content.userInfo = info
        add(content, id: id, to: center, completion: completion)
    }

    /// A result is news, not a question: no sound, and never time sensitive.
    static func postResult(_ banner: ResultBanner, completion: @escaping (Bool) -> Void = { _ in }) {
        guard let center else {
            completion(false)
            return
        }
        let content = UNMutableNotificationContent()
        content.title = ContentSanitizer.redact(banner.title)
        if !banner.subtitle.isEmpty { content.subtitle = ContentSanitizer.redact(banner.subtitle) }
        content.body = ContentSanitizer.redact(banner.body)
        content.threadIdentifier = "pulse.results"
        content.categoryIdentifier = resultCategoryID
        if let target = banner.target {
            content.userInfo = ["agent": target.agent.rawValue, "rowKey": target.description]
        }
        add(content, id: banner.id, to: center, completion: completion)
    }

    private static func add(
        _ content: UNMutableNotificationContent, id: String, to center: UNUserNotificationCenter,
        completion: @escaping (Bool) -> Void
    ) {
        let req = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        let deliver = Unchecked(completion)
        center.add(req) { error in
            if let error {
                DebugLog.write("notification add failed error=\(DebugLog.error(error))")
            }
            DispatchQueue.main.async {
                deliver.value(error == nil)
            }
        }
    }
}
