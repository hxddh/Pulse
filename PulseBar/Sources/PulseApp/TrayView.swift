// The single flat tray popover: header counts, at most one notice, and a
// calm list where blocked sessions expand inline with their full untruncated
// command/question and one-click Allow / Deny / Terminal actions. One single
// TimelineView clock drives the whole list (zero per-row N+1 timers).
//
// macOS 26 only: the popover is the system's Liquid Glass surface, so the
// content paints no material of its own — hierarchical fills (`.quinary`,
// `.quaternary`) that stay legible on glass, system text styles, and the
// system's standard controls, which take the Liquid Glass look themselves.
// Content never draws glass of its own (no glass on glass).

import AppKit
import Observation
import SwiftUI

// MARK: - Tray chrome

enum TrayChrome {
    static let width: CGFloat = 408
    static let padX: CGFloat = PulseTheme.Space.l
    static let maxListHeight: CGFloat = 620
    static let highlightInset: CGFloat = PulseTheme.Space.s
    static let headerControlSize: CGFloat = 28
    static let lampSize: CGFloat = 9
    static let clock: TimeInterval = 5
}

// MARK: - TrayView

private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

@MainActor
struct TrayView: View {
    var store: StatusStore
    var ui: TrayUI

    init(store: StatusStore, ui: TrayUI) {
        self.store = store
        self.ui = ui
    }

    private func t(_ key: L10n.Key) -> String { L10n.t(key, store.lang) }

    var body: some View {
        let rows = ui.displayRows
        let multiBranch = TrayRowModel.multiBranchProjects(in: rows)
        TimelineView(.periodic(from: .now, by: TrayChrome.clock)) { context in
            VStack(alignment: .leading, spacing: 0) {
                TrayHeaderFace(
                    model: store.trayHeaderModel,
                    doneCount: store.rows.filter(\.isYourTurn).count,
                    quietRemaining: store.quietRemaining(at: context.date)
                ) { action in
                    switch action {
                    case .settings: store.openSettings()
                    case .quit: store.quit()
                    case .markAllSeen: store.markAllSeen()
                    case .quiet(let minutes): store.setQuiet(minutes: minutes)
                    case .resumeQuiet: store.resumeQuiet()
                    }
                }
                if let notice = store.trayNotice {
                    TrayNoticeFace(model: notice) { [store] action in store.performTrayNotice(action) }
                        .padding(.horizontal, TrayChrome.highlightInset)
                        .padding(.bottom, PulseTheme.Space.s)
                }
                if rows.isEmpty {
                    emptyState
                } else {
                    agentList(rows, multiBranch: multiBranch, at: context.date)
                        .padding(.bottom, PulseTheme.Space.s)
                }
            }
        }
        .frame(width: TrayChrome.width)
        .id(ui.generation)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label {
                Text(t(.noAgents))
            } icon: {
                PulseMarkView(size: 28)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, PulseTheme.Space.m)
    }

    private func agentList(_ rows: [AgentRow], multiBranch: Set<String>, at date: Date) -> some View {
        let list = LazyVStack(alignment: .leading, spacing: PulseTheme.Space.xs) {
            ForEach(rows) { row in
                let model = store.trayRowModel(row, at: date, showBranch: multiBranch.contains(row.project))
                let selected = ui.keys.selected == row.key
                TrayRowFace(model: model, selected: selected, lang: store.lang) { action in
                    ui.select(row.key)
                    switch action {
                    case .allow:
                        store.resolveDecision(for: row.key, id: model.decision?.decisionID, verdict: .allow)
                    case .deny:
                        store.resolveDecision(for: row.key, id: model.decision?.decisionID, verdict: .deny)
                    case .focusTerminal:
                        ui.close()
                        store.focusTerminal(row)
                    case .dismiss:
                        store.dismissWaiting(row)
                    case .copyAsk:
                        store.copyAsk(row)
                    }
                }
                .padding(.horizontal, TrayChrome.highlightInset)
                .onHover { inside in
                    guard inside, ui.pointerMoved(NSEvent.mouseLocation) else { return }
                    ui.select(row.key)
                }
                .contextMenu {
                    if model.isBlocked {
                        if model.decision?.canDecideInPlace == true {
                            Button(t(.decisionAllow)) { store.resolveDecision(for: row.key, id: model.decision?.decisionID, verdict: .allow) }
                            Button(t(.decisionDeny)) { store.resolveDecision(for: row.key, id: model.decision?.decisionID, verdict: .deny) }
                            Divider()
                        }
                        Button(t(.copyAsk)) { store.copyAsk(row) }
                        Button(t(.ignoreWait)) { store.dismissWaiting(row) }
                    }
                    if row.canFocusTerminal {
                        Button(t(.decisionTerminal)) {
                            ui.close()
                            store.focusTerminal(row)
                        }
                    }
                }
            }
        }
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: ContentHeightKey.self, value: proxy.size.height)
            }
        )

        return ScrollView(.vertical) { list }
            .scrollIndicators(.automatic)
            .frame(height: min(max(ui.measuredListHeight, 44), ui.maxListHeight))
            .onPreferenceChange(ContentHeightKey.self) { height in
                if height > 0, abs(ui.measuredListHeight - height) > 0.5 {
                    ui.measuredListHeight = height
                }
            }
    }
}

// MARK: - Header Face (pure)

struct TrayHeaderFace: View {
    enum Action {
        case settings
        case quit
        case markAllSeen
        case quiet(Int)
        case resumeQuiet
    }

    let model: TrayHeaderModel
    var doneCount: Int = 0
    var quietRemaining: String? = nil
    let onAction: (Action) -> Void

    private func t(_ key: L10n.Key) -> String { L10n.t(key, model.lang) }

    var body: some View {
        HStack(spacing: PulseTheme.Space.s) {
            if model.counts.isEmpty {
                Text(model.title)
                    .font(PulseTheme.Font.heading)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                // Each state as its lamp, its count, its word: the lamp
                // carries the colour, the words stay in the system's text
                // colours (a menu, not a scoreboard).
                HStack(spacing: PulseTheme.Space.m) {
                    ForEach(Array(model.counts.enumerated()), id: \.offset) { _, item in
                        HStack(spacing: 5) {
                            LampShapeView(lamp: item.tone, size: TrayChrome.lampSize + 1)
                            Text("\(item.count)")
                                .font(PulseTheme.Font.heading.monospacedDigit())
                                .foregroundStyle(item.tone == .done ? .secondary : .primary)
                            Text(item.label)
                                .font(PulseTheme.Font.caption)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .lineLimit(1)
            }
            if let quietRemaining {
                Text(String(format: t(.quietActiveBadge), quietRemaining))
                    .font(PulseTheme.Font.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(PulseTheme.Fill.subtle, in: Capsule())
            }
            Spacer(minLength: 4)
            Menu {
                if doneCount > 0 {
                    Button(String(format: t(.markAllSeen), doneCount)) { onAction(.markAllSeen) }
                    Divider()
                }
                if quietRemaining != nil {
                    Button(t(.quietResume)) { onAction(.resumeQuiet) }
                } else {
                    Menu(t(.quietNotifications)) {
                        Button(t(.quietFor30m)) { onAction(.quiet(30)) }
                        Button(t(.quietFor1h)) { onAction(.quiet(60)) }
                    }
                }
                Divider()
                Button(t(.settings)) { onAction(.settings) }
                Button(t(.quit)) { onAction(.quit) }
            } label: {
                Image(systemName: "ellipsis")
                    .frame(width: TrayChrome.headerControlSize - 12, height: TrayChrome.headerControlSize - 12)
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(t(.moreActions))
            .accessibilityLabel(t(.moreActions))
        }
        .padding(.horizontal, TrayChrome.padX)
        .padding(.vertical, PulseTheme.Space.m)
    }
}

// MARK: - Notice Face (pure)

struct TrayNoticeFace: View {
    let model: TrayNoticeModel
    let onAction: (TrayNoticeModel.Action) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: PulseTheme.Space.s) {
            HStack(alignment: .top, spacing: PulseTheme.Space.s) {
                Image(systemName: model.systemImage)
                    .font(.system(size: 13))
                    .foregroundStyle(model.tone == .idle ? Color.secondary : model.tone.color)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: PulseTheme.Space.xs) {
                    Text(model.text)
                        .font(PulseTheme.Font.body)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(model.steps, id: \.self) { step in
                        Text("· \(step)")
                            .font(PulseTheme.Font.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 4)
                Button(model.actionTitle) { onAction(model.action) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .padding(PulseTheme.Space.m)
        .background(PulseTheme.Fill.subtle, in: PulseTheme.cardShape)
    }
}

// MARK: - Row Face (pure)

struct TrayRowFace: View {
    let model: TrayRowModel
    var selected: Bool = false
    var lang: ResolvedLanguage = .en
    let onAction: (TrayRowModel.Action) -> Void

    private func t(_ key: L10n.Key) -> String { L10n.t(key, lang) }

    var body: some View {
        if let decision = model.decision {
            decisionCard(decision)
        } else {
            compactRow
        }
    }

    private func decisionCard(_ decision: TrayRowModel.DecisionCard) -> some View {
        VStack(alignment: .leading, spacing: PulseTheme.Space.s) {
            // Top bar: lamp + agent icon + project/branch + wait age.
            HStack(spacing: PulseTheme.Space.s) {
                LampShapeView(lamp: model.lamp, size: TrayChrome.lampSize)
                AgentIconView(id: model.agent)
                Text(model.project)
                    .font(PulseTheme.Font.hero)
                    .lineLimit(1)
                if let branch = model.branch {
                    Text(branch)
                        .font(PulseTheme.Font.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if !decision.tool.isEmpty {
                    Text(decision.tool)
                        .font(PulseTheme.Font.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(PulseTheme.Fill.subtle, in: Capsule())
                }
                Spacer(minLength: 4)
                if !model.ageText.isEmpty {
                    Text(model.ageText)
                        .font(PulseTheme.Font.caption.monospacedDigit())
                        .foregroundStyle(Lamp.waiting.color)
                }
            }

            if decision.dangerous {
                Label(t(.decisionDangerHint), systemImage: "exclamationmark.triangle.fill")
                    .font(PulseTheme.Font.caption.weight(.medium))
                    .foregroundStyle(Lamp.waiting.color)
                    .labelStyle(.titleAndIcon)
            }

            // Full, untruncated command/question text (scrollable if long).
            ScrollView(.vertical) {
                Text(decision.fullText)
                    .font(PulseTheme.Font.code)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: 150)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, PulseTheme.Space.s)
            .padding(.vertical, 6)
            .background(PulseTheme.Fill.code, in: PulseTheme.innerShape)

            actionRow(decision)

            if let notice = model.actionNotice {
                Text(notice.text)
                    .font(PulseTheme.Font.caption)
                    .foregroundStyle(PulseTheme.warning)
            }
        }
        .padding(PulseTheme.Space.m)
        .background {
            // One faint red wash says "this one waits"; the selected card
            // deepens like a menu's hover. Only a dangerous command earns
            // an outline.
            PulseTheme.cardShape
                .fill(Lamp.waiting.color.opacity(selected ? PulseTheme.Fill.waitTintSelected : PulseTheme.Fill.waitTint))
                .strokeBorder(Lamp.waiting.color.opacity(decision.dangerous ? 0.45 : 0), lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.accessibilityLabel)
    }

    /// Allow (prominent unless dangerous) · Deny · Terminal — or, for an
    /// agent that cannot be answered here, Terminal · Ignore · Copy.
    @ViewBuilder
    private func actionRow(_ decision: TrayRowModel.DecisionCard) -> some View {
        HStack(spacing: PulseTheme.Space.s) {
            if decision.canDecideInPlace {
                if !decision.quickAllow {
                    // No Return key and no prominence: a dangerous command,
                    // or one that could run what it does not show, is
                    // allowed only by a deliberate click.
                    Button(t(.decisionAllow)) { onAction(.allow) }
                        .buttonStyle(.bordered)
                } else {
                    Button { onAction(.allow) } label: {
                        keyed(t(.decisionAllow), "↩")
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button { onAction(.deny) } label: {
                    keyed(t(.decisionDeny), "⌫")
                }
                .buttonStyle(.bordered)
                Spacer(minLength: 4)
                if model.canFocus {
                    Button { onAction(.focusTerminal) } label: {
                        keyed(t(.decisionTerminal), "⌘↩")
                    }
                    .buttonStyle(.borderless)
                }
            } else {
                if model.canFocus {
                    Button { onAction(.focusTerminal) } label: {
                        keyed(t(.decisionTerminal), "↩")
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button(t(.ignoreWait)) { onAction(.dismiss) }
                    .buttonStyle(.bordered)
                Spacer(minLength: 4)
                Button { onAction(.copyAsk) } label: {
                    Image(systemName: "doc.on.doc")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .help(t(.copyAsk))
                .accessibilityLabel(t(.copyAsk))
            }
        }
        .controlSize(.small)
    }

    /// A button title with its key, the key dimmed as in a menu — shown
    /// only on the selected card, the one the keyboard answers.
    @ViewBuilder
    private func keyed(_ title: String, _ key: String) -> some View {
        if selected {
            HStack(spacing: 4) {
                Text(title)
                Text(key)
                    .font(PulseTheme.Font.caption)
                    .foregroundStyle(.secondary)
            }
        } else {
            Text(title)
        }
    }

    /// A row that can bring its terminal forward is a button; one that
    /// cannot is plain text — VoiceOver never announces a button that does
    /// nothing.
    @ViewBuilder
    private var compactRow: some View {
        if model.canFocus {
            Button { onAction(.focusTerminal) } label: { rowContent }
                .buttonStyle(.plain)
                .accessibilityLabel(model.accessibilityLabel)
        } else {
            rowContent
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(model.accessibilityLabel)
        }
    }

    private var rowContent: some View {
        HStack(alignment: .firstTextBaseline, spacing: PulseTheme.Space.s) {
            // Lamp and icon sit on the title's line; the lines under it
            // align with the title itself.
            HStack(spacing: PulseTheme.Space.s) {
                LampShapeView(lamp: model.lamp, size: TrayChrome.lampSize)
                AgentIconView(id: model.agent)
            }
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(model.project)
                        .font((model.lamp == .running || model.lamp == .stalled) ? PulseTheme.Font.bodyEmphasis : PulseTheme.Font.body)
                        .foregroundStyle(model.isRecent || model.isProcessOnly ? .secondary : .primary)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if let branch = model.branch {
                        Text(branch)
                            .font(PulseTheme.Font.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if model.headline != model.project, model.headline != model.agent.displayName {
                        Text(model.headline)
                            .font(PulseTheme.Font.body)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 4)
                    if !model.ageText.isEmpty {
                        Text(model.ageText)
                            .font(PulseTheme.Font.caption.monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .layoutPriority(1)
                    }
                }
                if let subtitle = model.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(PulseTheme.Font.caption)
                        .foregroundStyle(model.subtitleIsError ? PulseTheme.warning : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                if let notice = model.actionNotice {
                    Text(notice.text)
                        .font(PulseTheme.Font.caption)
                        .foregroundStyle(PulseTheme.warning)
                }
            }
        }
        .padding(.horizontal, PulseTheme.Space.s)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if selected { PulseTheme.cardShape.fill(PulseTheme.Fill.selected) }
        }
        .contentShape(PulseTheme.cardShape)
    }
}

// MARK: - TrayUI (per-open popover state)

@MainActor
@Observable
final class TrayUI {
    let store: StatusStore
    var keys = TrayKeys.State()
    var generation = 0
    var maxListHeight: Double = Double(TrayChrome.maxListHeight)
    var measuredListHeight: Double = 44
    @ObservationIgnored var onClose: (() -> Void)?
    @ObservationIgnored private var frozenOrder: [SessionKey] = []
    @ObservationIgnored private var pinnedKeys: Set<SessionKey> = []
    @ObservationIgnored private var openPointer = NSPoint.zero

    init(store: StatusStore) {
        self.store = store
    }

    var displayRows: [AgentRow] {
        TrayOrder.openList(all: store.rows, pinned: pinnedKeys, frozen: frozenOrder)
    }

    var selectedRow: AgentRow? {
        guard let selected = keys.selected else { return nil }
        return displayRows.first { $0.key == selected }
    }

    func open(pointer: NSPoint) {
        generation += 1
        openPointer = pointer
        let rows = store.rows
        frozenOrder = rows.map(\.key)
        pinnedKeys = Set(frozenOrder)
        let reveal = store.takePendingReveal()
        if let reveal, rows.contains(where: { $0.key == reveal }) {
            keys = TrayKeys.State(selected: reveal)
        } else {
            keys = TrayKeys.State(selected: rows.first?.key)
        }
    }

    func applyPendingReveal() {
        guard let reveal = store.takePendingReveal() else { return }
        if displayRows.contains(where: { $0.key == reveal }) {
            keys.selected = reveal
        }
    }

    func absorbScan() {
        let rows = store.rows
        frozenOrder = TrayOrder.extend(frozenOrder, with: rows)
        keys = TrayKeys.normalize(keys, rows: keyRows)
    }

    func select(_ key: SessionKey) {
        if keys.selected != key { keys.selected = key }
    }

    func pointerMoved(_ location: NSPoint) -> Bool {
        hypot(location.x - openPointer.x, location.y - openPointer.y) > 2
    }

    func close() {
        onClose?()
    }

    private var keyRows: [TrayKeys.Row] {
        displayRows.map { TrayKeys.Row($0, decision: store.pendingDecisions[$0.key]) }
    }

    @discardableResult
    func handle(_ key: TrayKeys.Key) -> Bool {
        let outcome = TrayKeys.reduce(keys, key, rows: keyRows)
        if keys != outcome.state { keys = outcome.state }
        guard let effect = outcome.effect else { return outcome.handled }
        switch effect {
        case .allow(let target, let id):
            store.resolveDecision(for: target, id: id, verdict: .allow)
        case .deny(let target, let id):
            store.resolveDecision(for: target, id: id, verdict: .deny)
        case .focus(let target):
            if let row = displayRows.first(where: { $0.key == target }) {
                close()
                store.focusTerminal(row)
            }
        case .dismiss(let target):
            if let row = displayRows.first(where: { $0.key == target }) {
                store.dismissWaiting(row)
            }
        case .refresh:
            store.engine.refresh(reason: "keyboard")
        case .openSettings:
            close()
            store.openSettings()
        case .closeTray:
            close()
        case .quit:
            store.quit()
        }
        return outcome.handled
    }
}
