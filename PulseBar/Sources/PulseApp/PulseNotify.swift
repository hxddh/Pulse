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
        let decisionID = info["decisionID"] as? String ?? ""
        let intent = BannerIntent.decide(
            actionID: response.actionIdentifier,
            dismissActionID: UNNotificationDismissActionIdentifier
        )
        DispatchQueue.main.async {
            let notifier = AppServices.store.notifier
            switch intent {
            case .allow:
                notifier.handleBannerDecision(rowKey: rowKey, decisionID: decisionID, verdict: .allow)
            case .deny:
                notifier.handleBannerDecision(rowKey: rowKey, decisionID: decisionID, verdict: .deny)
            case .go:
                notifier.handleBannerClick(agent: agent, session: session, rowKey: rowKey)
            case .ignore:
                notifier.handleBannerIgnore(rowKey: rowKey)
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
    /// Used ONLY when a live pending decision fits completely untruncated on
    /// one line and is not dangerous (`DecisionSafety.canApproveFromBanner`).
    static let decisionCategoryID = "pulse.decision"

    static func registerCategories(lang: ResolvedLanguage) {
        guard let center else { return }
        let allow = UNNotificationAction(
            identifier: BannerIntent.allowActionID,
            title: L10n.t(.decisionAllow, lang),
            // Never from a locked screen.
            options: [.authenticationRequired]
        )
        let deny = UNNotificationAction(
            identifier: BannerIntent.denyActionID,
            title: L10n.t(.decisionDeny, lang),
            options: [.destructive]
        )
        let review = UNNotificationAction(
            identifier: BannerIntent.goActionID,
            title: L10n.t(.decisionViewInPulse, lang),
            options: [.foreground]
        )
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
        let decisionCategory = UNNotificationCategory(
            identifier: decisionCategoryID,
            actions: [allow, deny, review],
            intentIdentifiers: [],
            options: []
        )
        let waitingCategory = UNNotificationCategory(
            identifier: waitingCategoryID,
            actions: [focus, ignore],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([decisionCategory, waitingCategory])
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
        allowDecisionID: String? = nil,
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
            content.categoryIdentifier = allowDecisionID != nil ? decisionCategoryID : waitingCategoryID
        }
        var info: [String: Any] = [:]
        if !agent.isEmpty { info["agent"] = agent }
        if !session.isEmpty { info["session"] = session }
        if !rowKey.isEmpty { info["rowKey"] = rowKey }
        if let allowDecisionID { info["decisionID"] = allowDecisionID }
        content.userInfo = info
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
