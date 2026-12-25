import AppKit
import Foundation
import PulseKit
import UserNotifications

package enum NotificationAuthState: Equatable, Sendable {
    case unknown
    case notDetermined
    case authorized(timeSensitive: Bool)
    case denied
}

/// Manages macOS Notification Center banners with:
/// - persistent `SessionKey` + `decisionID` metadata in `userInfo`
/// - interactive Approve / Deny actions on synchronous permission requests
/// - failure / completion sound preferences
/// - honest labels (`Review` on results, `Mark All Seen` on batches)
/// - exponential backoff on delivery failures & automatic withdrawal when waits/results clear.
@MainActor
package final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    private static let waitCategoryID = "PULSE_WAIT"
    private static let waitSyncCategoryID = "PULSE_WAIT_SYNC"
    private static let resultCategoryID = "PULSE_RESULT"
    private static let batchCategoryID = "PULSE_BATCH"

    private static let actionGo = "PULSE_GO"
    private static let actionReview = "PULSE_REVIEW"
    private static let actionApprove = "PULSE_APPROVE"
    private static let actionDeny = "PULSE_DENY"
    private static let actionDismiss = "PULSE_DISMISS"
    private static let actionSeen = "PULSE_SEEN"
    private static let actionMarkAllSeen = "PULSE_MARK_ALL_SEEN"

    package private(set) var authState: NotificationAuthState = .unknown
    package var onAction: ((_ action: BannerAction, _ sessionKey: SessionKey?) -> Void)?

    private let l10n = L10n()
    private var consecutiveFailures = 0
    private var nextAllowedAttemptMs: Int64 = 0

    package enum BannerAction: Sendable {
        case openOrJump
        case approveDecision(String)
        case denyDecision(String)
        case dismissWait
        case markSeen
        case markAllSeen
    }

    package override init() {
        super.init()
    }

    package func configure() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let go = UNNotificationAction(identifier: Self.actionGo, title: l10n.goToTerminal, options: [.foreground])
        let review = UNNotificationAction(identifier: Self.actionReview, title: l10n.isZh ? "打开审阅" : "Review", options: [.foreground])
        let approve = UNNotificationAction(identifier: Self.actionApprove, title: l10n.approveAction, options: [])
        let deny = UNNotificationAction(identifier: Self.actionDeny, title: l10n.denyAction, options: [.destructive])
        let dismiss = UNNotificationAction(identifier: Self.actionDismiss, title: l10n.dismissWait, options: [])
        let seen = UNNotificationAction(identifier: Self.actionSeen, title: l10n.markSeen, options: [])
        let markAll = UNNotificationAction(identifier: Self.actionMarkAllSeen, title: l10n.markAllSeen, options: [])

        let waitCat = UNNotificationCategory(identifier: Self.waitCategoryID, actions: [go, dismiss], intentIdentifiers: [])
        let waitSyncCat = UNNotificationCategory(identifier: Self.waitSyncCategoryID, actions: [approve, deny, go], intentIdentifiers: [])
        let resCat = UNNotificationCategory(identifier: Self.resultCategoryID, actions: [review, seen], intentIdentifiers: [])
        let batchCat = UNNotificationCategory(identifier: Self.batchCategoryID, actions: [review, markAll], intentIdentifiers: [])
        center.setNotificationCategories([waitCat, waitSyncCat, resCat, batchCat])

        refreshAuthorization()
    }

    package func refreshAuthorization() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let state: NotificationAuthState
            switch settings.authorizationStatus {
            case .notDetermined: state = .notDetermined
            case .denied: state = .denied
            case .authorized, .provisional, .ephemeral:
                state = .authorized(timeSensitive: settings.timeSensitiveSetting == .enabled)
            @unknown default:
                state = .unknown
            }
            Task { @MainActor [weak self] in
                self?.authState = state
            }
        }
    }

    package func requestAuthorization() {
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
            Task { @MainActor [weak self] in
                self?.refreshAuthorization()
            }
        }
    }

    package func deliver(
        _ banners: [PendingBanner],
        withdrawIDs: [String],
        settings: PulseSettings,
        pendingDecisions: [SessionKey: DecisionRequest],
        nowMs: Int64
    ) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()

        if !withdrawIDs.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: withdrawIDs)
            center.removePendingNotificationRequests(withIdentifiers: withdrawIDs)
        }

        guard !banners.isEmpty else { return }
        guard nowMs >= nextAllowedAttemptMs else { return }

        let canTimeSensitive: Bool
        if case .authorized(let ts) = authState {
            canTimeSensitive = ts
        } else {
            canTimeSensitive = false
        }

        for banner in banners {
            let content = UNMutableNotificationContent()
            var userInfo: [String: String] = [:]
            if let key = banner.sessionKey {
                userInfo["agent"] = key.agent.rawValue
                userInfo["scope"] = key.scope.rawValue
                userInfo["identifier"] = key.identifier
                content.threadIdentifier = key.description
                if let decision = pendingDecisions[key] {
                    userInfo["decisionID"] = decision.id
                }
            }
            content.userInfo = userInfo

            switch banner.kind {
            case .wait(let key, let agent, let title, let waitKind, let prompt):
                content.title = "\(agent.shortName) · \(l10n.waitLabel(waitKind))"
                content.subtitle = title
                content.body = prompt.isEmpty ? l10n.waitLabel(waitKind) : prompt
                content.sound = settings.notifySound ? .default : nil
                content.categoryIdentifier = (pendingDecisions[key] != nil)
                    ? Self.waitSyncCategoryID
                    : Self.waitCategoryID
                if banner.isTimeSensitive && canTimeSensitive {
                    content.interruptionLevel = .timeSensitive
                }

            case .result(_, let agent, let title, let failed, let summary):
                content.title = failed
                    ? (l10n.isZh ? "\(agent.shortName) 出错了" : "\(agent.shortName) failed")
                    : (l10n.isZh ? "\(agent.shortName) 做完了" : "\(agent.shortName) finished")
                content.subtitle = title
                let first = TurnText.firstMeaningfulLine(summary, maxChars: 110)
                let last = TurnText.lastMeaningfulLine(summary, maxChars: 110)
                if !first.isEmpty && !last.isEmpty && first != last {
                    content.body = "\(first)\n\(last)"
                } else {
                    content.body = first.isEmpty ? (l10n.isZh ? "有新的结果待验收" : "Result ready to review") : first
                }
                if failed && settings.notifyFailureSound {
                    content.sound = .default
                } else {
                    content.sound = nil
                }
                content.categoryIdentifier = Self.resultCategoryID

            case .resultBatch(let count, _):
                content.title = l10n.isZh ? "\(count) 个新结果待验收" : "\(count) results ready to review"
                content.body = l10n.isZh ? "点按打开 Pulse 指挥台查看代码改动与总结" : "Open Pulse Workbench to review changes and summaries"
                content.sound = nil
                content.categoryIdentifier = Self.batchCategoryID
            }

            let req = UNNotificationRequest(identifier: banner.id, content: content, trigger: nil)
            center.add(req) { error in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if error != nil {
                        self.consecutiveFailures = min(self.consecutiveFailures + 1, 6)
                        let backoffSec = min(60, 3 * (1 << (self.consecutiveFailures - 1)))
                        self.nextAllowedAttemptMs = Int64(Date().timeIntervalSince1970 * 1000) + Int64(backoffSec * 1000)
                    } else {
                        self.consecutiveFailures = 0
                        self.nextAllowedAttemptMs = 0
                    }
                }
            }
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated package func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        let actionID = response.actionIdentifier
        let decisionID = info["decisionID"] as? String
        let key: SessionKey? = {
            guard let agentRaw = info["agent"] as? String,
                  let agent = AgentID(rawValue: agentRaw),
                  let scopeRaw = info["scope"] as? String,
                  let scope = SessionKey.Scope(rawValue: scopeRaw),
                  let id = info["identifier"] as? String
            else { return nil }
            return SessionKey(agent: agent, scope: scope, identifier: id)
        }()

        let mapped: BannerAction
        switch actionID {
        case Self.actionApprove:
            if let decisionID { mapped = .approveDecision(decisionID) } else { mapped = .openOrJump }
        case Self.actionDeny:
            if let decisionID { mapped = .denyDecision(decisionID) } else { mapped = .dismissWait }
        case Self.actionDismiss:
            mapped = .dismissWait
        case Self.actionSeen:
            mapped = .markSeen
        case Self.actionMarkAllSeen:
            mapped = .markAllSeen
        default:
            mapped = .openOrJump
        }

        await MainActor.run {
            self.onAction?(mapped, key)
        }
    }

    nonisolated package func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
