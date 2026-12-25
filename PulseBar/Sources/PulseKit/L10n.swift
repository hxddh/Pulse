import Foundation

/// The interface's language: the system's. Every Chinese — zh-Hans,
/// zh-Hant, zh-TW, zh-HK — reads the one Chinese table there is,
/// Simplified; everything else reads English.
package enum ResolvedLanguage {
    case en, zh

    /// The system's preferred language, as one of the two tables.
    package static var system: ResolvedLanguage {
        let code = Locale.preferredLanguages.first ?? "en"
        return code.hasPrefix("zh") ? .zh : .en
    }
}

package enum L10n {
    /// One key in one language.
    package static func t(_ key: Key, _ lang: ResolvedLanguage) -> String {
        let pair = key.copy
        switch lang {
        case .en: return pair.en
        case .zh: return pair.zh
        }
    }

    /// A wait in the one phrase every surface says it with — the banner's
    /// body, the row's second line when the agent gave no words, the why
    /// and the timeline: "Asked permission", "Asked a question", "Waiting
    /// for input".
    package static func waitKind(_ kind: AttentionKind, _ lang: ResolvedLanguage) -> String {
        switch kind {
        case .permission: return t(.kindPermission, lang)
        case .question: return t(.kindInput, lang)
        default: return t(.kindWaiting, lang)
        }
    }

    /// Joins a list of agent display names the way the language does it.
    package static func joinNames(_ names: [String], _ lang: ResolvedLanguage) -> String {
        names.joined(separator: lang == .zh ? "、" : ", ")
    }

    /// A duration as the interface writes it — drawn "4m" / "4分钟",
    /// spoken "4 minutes" / "4分钟" — in one unit, rounded down; "now" /
    /// "刚刚" below a minute (one key, so nothing is redrawn every tick).
    /// `DateComponentsFormatter`, in the interface's language. Pure.
    package static func duration(_ seconds: Double, _ lang: ResolvedLanguage, spoken: Bool = false) -> String {
        guard seconds >= 60 else { return t(.now, lang) }
        let unit: Double = seconds >= 3600 ? 3600 : 60
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = Locale(identifier: lang == .zh ? "zh-Hans" : "en")
        let formatter = DateComponentsFormatter()
        formatter.calendar = calendar
        formatter.unitsStyle = spoken ? .full : .abbreviated
        formatter.allowedUnits = [.hour, .minute]
        formatter.maximumUnitCount = 1
        return formatter.string(from: (seconds / unit).rounded(.down) * unit) ?? t(.now, lang)
    }

    /// How long ago `ms` was, against the caller's clock: "12m ago" /
    /// "12分钟前" (spoken "12 minutes ago"), or "now" alone — never "now ago".
    package static func ago(_ ms: Int64, nowMs: Int64, _ lang: ResolvedLanguage, spoken: Bool = false) -> String {
        let seconds = Double(nowMs - ms) / 1000
        guard seconds >= 60 else { return t(.now, lang) }
        return String(format: t(.agoFormat, lang), duration(seconds, lang, spoken: spoken))
    }

    /// Every string Pulse says. `CaseIterable` so tests can assert every key
    /// resolves in both languages and that format specifiers match (a
    /// mismatched %d crashes `String(format:)`).
    package enum Key: CaseIterable {
        case noAgents
        case needsYou
        case settings
        case quit
        case focusWindowOnly
        case ignoreWait
        case focusFailed
        case focusAppOnly
        case general
        case launchAtLogin
        case hooksHint
        case installHooks
        case running
        case hooksUnknown
        case hooksMissing
        case hooksInstalledCount
        case hooksFailed
        case hooksWorking
        case hooksAgentFailed
        case hooksFailureInvalidJSON
        case hooksFailureNotOurs
        case hooksFailureUnwritable
        case hooksFailureHasComments
        case hooksFailureShape
        case kindPermission
        case kindInput
        case kindWaiting
        case versionMismatchHint
        case notificationsSection
        case notifyNotConfigured
        case enableNotifications
        case notifyDenied
        case openNotificationSettings
        case uninstallHooks
        case a11yIdle
        case moreActions
        case agoFormat
        case now
        case stalled
        case notifFocus
        case buildPreview
        case releases
        case notifyAllowed
        case yourTurn
        case settingsHookAbsent
        case settingsHookInstalled
        case settingsHookNoEvent
        case settingsHookHeard
        case settingsHookHeardUnnamed
        case settingsHookIgnored
        case settingsHookPartial
        case settingsHookStale
        case ignoredNoEvent
        case ignoredNotInstalled
        case ignoredUnparsable
        case ignoredCannotWait
        case ignoredNoSession
        case ignoredSilent
        case ignoredNotABlock
        case ignoredNoPrompt
        case ignoredOtherSession
        case ignoredOtherHost
        case ignoredOther
        case settingsHookConfigDir
        case settingsHookTurnedOff
        case settingsHookManagedOnly
        case settingsHookNeverHeard
        case waitingBannerFailed
        case lampRuleBlocked
        case lampRuleStalled
        case lampRuleRunning
        case lampRuleTurn
        case lampRuleRecent
        case lampRuleIdle
        case processOnly
        case processOnlyN
        case lampRuleProcessOnly
        case copyReport
        case noticeNotificationsDenied
        case noticeNotificationsOff
        case setupFound
        case setupConnect
        case setupDone
        case setupGotIt
        case setupStepCodex
        case setupStepRestart
        case focusAppOnlyAutomation
        case setupFailedAction
        case menuOpenPulse
        case menuAbout
        case menuEdit
        case menuUndo
        case menuRedo
        case menuCut
        case menuCopy
        case menuPaste
        case menuSelectAll
        case menuWindow
        case menuClose
        case menuMinimize
        case loginItemNeedsApproval
        case loginItemFailed
        case openLoginItems
        case a11yNewWait
        case a11yNewWaitNoAsk
        case failedTurnLine
        case detailNoWaits
        case markAllSeen
        case settingsShortcutChoice
        case automationTitle
        case automationAllowed
        case automationDenied
        case automationNotAsked
        case automationNotRunning
        case automationUnknown
        case openAutomationSettings
        case settingsShortcut
        case settingsShortcutTaken
        case settingsTestConnection
        case settingsTestRunning
        case settingsTestOK
        case settingsTestNoLauncher
        case settingsTestNoAnswer
        case copyAsk
        case copyAttach
        case attachCopied
        case placeBackground
        case showAllWords
        case foldWords
        case updateOne
        case quietNotifications
        case quietOff
        case quietFor30m
        case quietFor1h
        case quietActiveBadge
        case quietResume
        case menuJumpOldestWait
        case settingsHookOutdated
        case goToTerminal
        case stalledQuiet
        case recentDismissed
        case headWaiting1
        case headWaiting
        case headResult1
        case headResults
        case headStalled
        case headRunning
        case headNothingNew
        case failedTurn
        case lampRuleFailed
        case planLine
        case factTook
        case factFile
        case factFiles
        case factDenied1
        case factDenied
        case factBackground
        case factCommitted
        case factUncommitted
        case factPartlyCommitted
        case factNoChanges
        case cautionShared
        case cautionClash
        case cautionMoreFiles
        case cautionTogether
        case showChanges
        case changesUnreadable
        case changesNoLines
        case changesCut
        case changesNote
        case bannerDone
        case bannerFailed
        case markSeen
        case markAllSeenShort
        case quietRows
        case openPulseSettings
        case agentsPage
        case aboutPage
        case agentsSection
        case diagnostics
        case resultBanners
        case resultBannersHint
    }
}

extension L10n.Key {
    /// The copy, one line per key: English, then 简体中文. One exhaustive
    /// switch over one dimension — a key without both languages does not
    /// compile.
    fileprivate var copy: (en: String, zh: String) {
        switch self {
        case .noAgents: return ("No coding agents", "当前没有编码 Agent")
        case .needsYou: return ("Needs you", "需要你")
        case .settings: return ("Settings…", "设置…")
        case .quit: return ("Quit Pulse", "退出 Pulse")
        case .focusWindowOnly: return ("Opened the project's window — pick the terminal panel there", "已打开这个项目的窗口——终端面板需要你自己点开")
        case .ignoreWait: return ("Ignore", "忽略")
        case .focusFailed: return ("Could not open it — that window may be gone. Rescanning.", "没能打开——那个窗口可能已经不在了，正在重新扫描")
        case .focusAppOnly: return ("Opened the app — can't select the exact terminal", "已打开应用——无法选中具体的终端")
        case .general: return ("General", "通用")
        case .launchAtLogin: return ("Open at login", "登录时打开")
        case .hooksHint: return ("Turning an agent on adds its documented hook, which only listens: Pulse never answers for you. Turning it off puts its files back.", "打开后会给这个 Agent 装上官方文档写的 hook，只听不答，Pulse 不替你做决定；关掉时把它的文件还原。")
        case .installHooks: return ("Connect all", "全部连接")
        case .running: return ("Running", "运行中")
        case .hooksUnknown: return ("Not checked", "未检查")
        case .hooksMissing: return ("Not installed", "未安装")
        case .hooksInstalledCount: return ("Installed · %d of %d agents", "已安装 · %d / %d 个 Agent")
        case .hooksFailed: return ("Failed", "失败")
        case .hooksWorking: return ("Working…", "处理中…")
        case .hooksAgentFailed: return ("%@: %@", "%@：%@")
        case .hooksFailureInvalidJSON: return ("its settings file is not valid JSON — fix it, then install again", "它的设置文件不是合法 JSON——修好后再安装")
        case .hooksFailureNotOurs: return ("a file Pulse did not write is in the way — move it, then install again", "那里有一个不是 Pulse 写的文件——移走后再安装")
        case .hooksFailureUnwritable: return ("its settings could not be written", "无法写入它的设置")
        case .hooksFailureHasComments: return ("its settings file has comments, which Pulse will not rewrite — remove them, then install again", "它的设置文件里有注释，Pulse 不会改写——删掉注释后再安装")
        case .hooksFailureShape: return ("its hooks section is not the shape its docs describe — fix it, then install again", "它的 hooks 部分和文档写的结构不一样——修好后再安装")
        case .kindPermission: return ("Asked permission", "请求权限")
        case .kindInput: return ("Asked a question", "在问你")
        case .kindWaiting: return ("Waiting for input", "等待输入")
        case .versionMismatchHint: return ("This build is %@ but its app bundle says %@ — reinstall Pulse.", "程序版本是 %@，但应用包标记为 %@——请重新安装 Pulse。")
        case .notificationsSection: return ("Notifications", "通知")
        case .notifyNotConfigured: return ("Notifications are not enabled yet. Pulse will not ask until you choose Enable.", "通知尚未启用。点「启用通知」后 Pulse 才会请求权限。")
        case .enableNotifications: return ("Enable notifications", "启用通知")
        case .notifyDenied: return ("Notifications are turned off for Pulse — an agent that needs you cannot reach you.", "系统已关闭 Pulse 的通知权限——需要你的 Agent 没法提醒你。")
        case .openNotificationSettings: return ("Open System Settings", "打开系统设置")
        case .uninstallHooks: return ("Disconnect all", "全部断开")
        case .a11yIdle: return ("Idle", "空闲")
        case .moreActions: return ("More actions", "更多操作")
        case .agoFormat: return ("%@ ago", "%@前")
        case .now: return ("now", "刚刚")
        case .stalled: return ("Quiet", "没动静")
        case .notifFocus: return ("Go", "前往")
        case .buildPreview: return ("Preview build · ad-hoc signed · not notarized", "预览版 · ad-hoc 签名 · 未公证")
        case .releases: return ("Releases…", "版本发布…")
        case .notifyAllowed: return ("Allowed — macOS decides how banners look and when they show.", "已允许——横幅的样式和时机由 macOS 决定。")
        case .yourTurn: return ("Done", "做完了")
        case .settingsHookAbsent: return ("Not on this Mac: %@", "这台 Mac 上没有：%@")
        case .settingsHookInstalled: return ("Installed", "已安装")
        case .settingsHookNoEvent: return ("Nothing heard yet", "还没有听到事件")
        case .settingsHookHeard: return ("Heard %@ · %@", "最近听到 %@ · %@")
        case .settingsHookHeardUnnamed: return ("Heard an event · %@", "听到事件 · %@")
        case .settingsHookIgnored: return ("Last not used %@ — %@ · %@", "最近未采用 %@——%@ · %@")
        case .settingsHookPartial: return ("Needs update — %d of %d events", "需要更新——%d / %d 个事件")
        case .settingsHookStale: return ("Needs update — runs an old copy of Pulse", "需要更新——指向旧的 Pulse")
        case .ignoredNoEvent: return ("no event named", "没有指明事件")
        case .ignoredNotInstalled: return ("not an installed event", "不是已安装的事件")
        case .ignoredUnparsable: return ("its payload is not JSON", "负载不是 JSON")
        case .ignoredCannotWait: return ("it cannot report waits", "它不报告等待")
        case .ignoredNoSession: return ("no session", "没有会话")
        case .ignoredSilent: return ("nothing to show", "没有可显示的内容")
        case .ignoredNotABlock: return ("a prompt that does not block", "不阻塞的提示")
        case .ignoredNoPrompt: return ("no prompt can be shown", "没有可显示的提示")
        case .ignoredOtherSession: return ("may be about another session", "可能属于另一个会话")
        case .ignoredOtherHost: return ("another app ran Claude's hook", "另一个应用运行了 Claude 的 hook")
        case .ignoredOther: return ("unknown reason", "原因不明")
        case .settingsHookTurnedOff: return ("Installed — but hooks are turned off in %@'s settings (disableAllHooks)", "已安装——但 %@ 的设置关掉了所有 hooks（disableAllHooks）")
        case .settingsHookManagedOnly: return ("Installed — but a managed policy keeps %@ from running it", "已安装——但管理策略不让 %@ 运行它")
        case .settingsHookNeverHeard: return ("Installed — nothing heard yet", "已安装——还没有听到事件")
        case .settingsHookConfigDir: return ("Pulse installs to ~/%@, which isn't there yet — a %@ set to another folder (%@) won't load it", "Pulse 装在 ~/%@，这个文件夹还不存在——若 %@ 用了别的文件夹（%@），就不会加载它")
        case .waitingBannerFailed: return ("macOS did not show the last “needs you” banner — check Notifications", "macOS 没有显示上一条「需要你」通知——请检查通知设置")
        case .lampRuleBlocked: return ("Red: an agent is waiting on you.", "红：有 Agent 在等你。")
        case .lampRuleStalled: return ("Orange: a running session has gone quiet.", "橙：有运行中的会话很久没动静了。")
        case .lampRuleRunning: return ("Green: agents are working and nothing needs you.", "绿：Agent 在工作，没有需要你的事。")
        case .lampRuleTurn: return ("Blue: there are results you have not looked at.", "蓝：有做完的结果还没看。")
        case .lampRuleRecent: return ("Gray: nothing running; recent sessions are listed.", "灰：没有在运行的；列出的是最近的会话。")
        case .lampRuleIdle: return ("Gray: no coding agent is running.", "灰：没有在运行的编码 Agent。")
        case .processOnly: return ("Detected", "已发现")
        case .processOnlyN: return ("detected", "已发现")
        case .lampRuleProcessOnly: return ("Gray: an agent is running that Pulse can see only as a process.", "灰：有 Agent 在运行，但 Pulse 只看到进程。")
        case .copyReport: return ("Copy report", "复制报告")
        case .noticeNotificationsDenied: return ("Notifications are off for Pulse — results and questions cannot reach you", "Pulse 的通知被关闭了——结果和提问都没法告诉你")
        case .noticeNotificationsOff: return ("Turn on notifications to hear when a result is in or an agent needs you", "开启通知，有结果或需要你时才能告诉你")
        case .setupFound: return ("Found %@ on this Mac — connect them to see their results here", "在这台 Mac 上找到 %@——连接后，它们的结果会出现在这里")
        case .setupConnect: return ("Connect", "连接")
        case .setupDone: return ("Connected %@", "已连接 %@")
        case .setupGotIt: return ("Got it", "知道了")
        case .setupStepCodex: return ("Codex: run /hooks in Codex and trust Pulse", "Codex：在 Codex 里运行 /hooks 并信任 Pulse")
        case .setupStepRestart: return ("Sessions already running appear after their next step", "已在运行的会话会在它们的下一步之后出现")
        case .focusAppOnlyAutomation: return ("Opened the app — to land on the tab itself, allow Pulse in System Settings → Privacy & Security → Automation", "已打开应用——要直接落到那个标签页，请在 系统设置 → 隐私与安全性 → 自动化 中允许 Pulse")
        case .setupFailedAction: return ("Open Settings", "打开设置")
        case .menuOpenPulse: return ("Open Pulse", "打开 Pulse")
        case .menuAbout: return ("About Pulse", "关于 Pulse")
        case .menuEdit: return ("Edit", "编辑")
        case .menuUndo: return ("Undo", "撤销")
        case .menuRedo: return ("Redo", "重做")
        case .menuCut: return ("Cut", "剪切")
        case .menuCopy: return ("Copy", "拷贝")
        case .menuPaste: return ("Paste", "粘贴")
        case .menuSelectAll: return ("Select All", "全选")
        case .menuWindow: return ("Window", "窗口")
        case .menuClose: return ("Close", "关闭")
        case .menuMinimize: return ("Minimize", "最小化")
        case .loginItemNeedsApproval: return ("macOS is waiting for your OK in Login Items", "macOS 在等你在「登录项」里允许")
        case .loginItemFailed: return ("macOS did not add Pulse to Login Items", "macOS 没有把 Pulse 加进登录项")
        case .openLoginItems: return ("Open Login Items", "打开登录项")
        case .a11yNewWait: return ("%@ needs you: %@", "%@ 需要你：%@")
        case .a11yNewWaitNoAsk: return ("%@ needs you", "%@ 需要你")
        case .failedTurnLine: return ("Turn failed: %@", "回合出错：%@")
        case .detailNoWaits: return ("This agent doesn't report waits", "这个 Agent 不报告等待")
        case .markAllSeen: return ("Mark all as looked at (%d)", "全部看过（%d）")
        case .settingsShortcutChoice: return ("Shortcut", "快捷键")
        case .automationTitle: return ("Go to terminal · %@", "前往终端 · %@")
        case .automationAllowed: return ("allowed", "已允许")
        case .automationDenied: return ("not allowed — Pulse can only open the app", "未允许——Pulse 只能打开应用")
        case .automationNotAsked: return ("macOS asks on the first Go", "第一次前往时 macOS 会询问")
        case .automationNotRunning: return ("not running", "未运行")
        case .automationUnknown: return ("macOS did not say", "macOS 没有回答")
        case .openAutomationSettings: return ("Open Automation", "打开「自动化」")
        case .settingsShortcut: return ("Open Pulse with %@", "用 %@ 打开 Pulse")
        case .settingsShortcutTaken: return ("Another app holds %@ — Pulse could not take it", "%@ 已被别的应用占用——Pulse 没能使用它")
        case .settingsTestConnection: return ("Test connection", "测试连接")
        case .settingsTestRunning: return ("Testing…", "正在测试…")
        case .settingsTestOK: return ("Connected — a hook reaches this Pulse · %@", "连接正常——hook 能找到这个 Pulse · %@")
        case .settingsTestNoLauncher: return ("Nothing installed yet — install the hooks first", "还没有安装——先安装 hooks")
        case .settingsTestNoAnswer: return ("A hook could not reach Pulse — move Pulse to Applications and open it once", "hook 找不到 Pulse——把 Pulse 放进「应用程序」并打开一次")
        case .copyAttach: return ("Copy attach command", "复制接入命令")
        case .attachCopied: return ("Copied. Paste it in any terminal to open this session.", "已复制——粘贴到任意终端，就能接入这个会话")
        case .placeBackground: return ("background", "后台")
        case .showAllWords: return ("Show all", "显示全文")
        case .foldWords: return ("Show less", "收起")
        case .copyAsk: return ("Copy", "复制")
        case .updateOne: return ("Update", "更新")
        case .quietNotifications: return ("Quiet notifications", "静音通知")
        case .quietOff: return ("Off", "关闭")
        case .quietFor30m: return ("For 30 minutes", "30 分钟")
        case .quietFor1h: return ("For 1 hour", "1 小时")
        case .quietActiveBadge: return ("Quiet · %@", "已静音 · %@")
        case .quietResume: return ("Resume notifications", "恢复通知")
        case .menuJumpOldestWait: return ("Jump to oldest wait", "跳到最早等待")
        case .settingsHookOutdated: return ("Needs update — newer module available", "需要更新——有新版扩展")
        case .goToTerminal: return ("Go to terminal", "去终端")
        case .stalledQuiet: return ("Quiet for a while", "已静默一会儿")
        case .recentDismissed: return ("Ignored wait", "已忽略等待")
        case .headWaiting1: return ("%d needs you", "%d 个需要你")
        case .headWaiting: return ("%d need you", "%d 个需要你")
        case .headResult1: return ("%d new result", "%d 个新结果")
        case .headResults: return ("%d new results", "%d 个新结果")
        case .headStalled: return ("%d quiet", "%d 个没动静")
        case .headRunning: return ("%d running", "%d 个在跑")
        case .headNothingNew: return ("No new results", "没有新结果")
        case .failedTurn: return ("Failed", "出错了")
        case .lampRuleFailed: return ("Blue: a turn ended on an error and nobody has looked.", "蓝：有回合出错了，还没看。")
        case .planLine: return ("Step %d of %d", "第 %d 项，共 %d 项")
        case .factTook: return ("Took %@", "用时 %@")
        case .factFile: return ("%d file changed", "改了 %d 个文件")
        case .factFiles: return ("%d files changed", "改了 %d 个文件")
        case .factDenied1: return ("%d call refused", "被拦下 %d 次")
        case .factDenied: return ("%d calls refused", "被拦下 %d 次")
        case .factBackground: return ("background work still open", "还有后台任务")
        case .factCommitted: return ("committed", "已提交")
        case .factUncommitted: return ("not committed", "未提交")
        case .factPartlyCommitted: return ("partly committed", "部分未提交")
        case .factNoChanges: return ("No file changed in this repository", "这个仓库里没有文件改动")
        case .cautionShared: return ("%@ also worked in this folder — some of these changes may be its", "%@ 也在这个文件夹里干活，改动里可能有它的")
        case .cautionClash: return ("%@ also changed %@", "%@ 也改了 %@")
        case .cautionMoreFiles: return ("%@ and %d more", "%@ 等，另有 %d 个")
        case .cautionTogether: return ("In the same folder as %@", "和 %@ 在同一个文件夹里")
        case .showChanges: return ("See changes", "看改动")
        case .changesUnreadable: return ("Git could not read this repository", "没能用 Git 读到这个仓库")
        case .changesNoLines: return ("No lines to show — a binary or very large file, or only its mode changed", "没有可显示的行——二进制或过大的文件，或只改了权限")
        case .changesCut: return ("The rest is not shown", "后面的没有显示")
        case .changesNote: return ("As the files are now. Edits you had not committed before this turn are included in files it touched.", "按文件现在的样子显示。这一轮碰过的文件里，如果你之前就有没提交的改动，也会算进来。")
        case .bannerDone: return ("%@ is done", "%@ 做完了")
        case .bannerFailed: return ("%@ hit an error", "%@ 出错了")
        case .markSeen: return ("Looked at", "看过了")
        case .markAllSeenShort: return ("Clear all", "全部看过")
        case .quietRows: return ("%d quiet", "%d 个安静的")
        case .openPulseSettings: return ("Pulse Settings…", "Pulse 设置…")
        case .agentsPage: return ("Agents", "Agent")
        case .aboutPage: return ("About", "关于")
        case .agentsSection: return ("On this Mac", "这台 Mac 上")
        case .diagnostics: return ("Diagnostics", "诊断")
        case .resultBanners: return ("Tell me when a long turn finishes", "长任务做完时通知我")
        case .resultBannersHint: return ("Two minutes or longer, or one that failed. A session that needs you always tells you.", "跑了两分钟以上或出错时。需要你的会话总会通知。")
        }
    }
}
