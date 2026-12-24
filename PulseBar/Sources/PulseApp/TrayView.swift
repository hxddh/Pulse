// The tray: a sentence, at most one notice, the sessions that matter — what
// waits, what came in, what runs — the quiet ones folded, and a way to
// Settings. One TimelineView clock drives the whole list.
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
    static let iconSize: CGFloat = 30
    static let badgeSize: CGFloat = 14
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(store: StatusStore, ui: TrayUI) {
        self.store = store
        self.ui = ui
    }

    private func t(_ key: L10n.Key) -> String { L10n.t(key, store.lang) }

    var body: some View {
        let list = ui.list
        TimelineView(.periodic(from: .now, by: TrayChrome.clock)) { context in
            VStack(alignment: .leading, spacing: 0) {
                TrayHeaderFace(
                    model: store.trayHeaderModel,
                    resultCount: store.snapshot.counts.yourTurn,
                    quietRemaining: store.quietRemaining(at: context.date)
                ) { action in
                    switch action {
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
                if list.shown.isEmpty, list.quiet.isEmpty {
                    emptyState
                } else {
                    sessions(list, at: context.date)
                }
                Divider().padding(.horizontal, TrayChrome.padX)
                TrayFooterFace(title: t(.openPulseSettings)) {
                    ui.close()
                    store.openSettings()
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

    private func sessions(_ list: TrayUI.List, at date: Date) -> some View {
        let branches = TrayRowModel.multiBranchProjects(in: list.shown + list.quiet)
        let content = VStack(alignment: .leading, spacing: PulseTheme.Space.xs) {
            ForEach(list.shown) { row in
                face(row, expanded: row.key == list.hero, branches: branches, at: date)
            }
            if !list.quiet.isEmpty {
                TrayQuietFace(
                    title: String(format: t(.quietRows), list.quiet.count),
                    expanded: list.quietOpen
                ) {
                    ui.quietOpen = !list.quietOpen
                }
                .padding(.horizontal, TrayChrome.highlightInset)
                if list.quietOpen {
                    ForEach(list.quiet) { row in
                        face(row, expanded: false, branches: branches, at: date)
                    }
                }
            }
        }
        .padding(.bottom, PulseTheme.Space.s)
        .animation(PulseTheme.motion(reduced: reduceMotion), value: list)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: ContentHeightKey.self, value: proxy.size.height)
            }
        )

        return ScrollView(.vertical) { content }
            .scrollIndicators(.automatic)
            .frame(height: min(max(ui.measuredListHeight, 44), ui.maxListHeight))
            .onPreferenceChange(ContentHeightKey.self) { height in
                if height > 0, abs(ui.measuredListHeight - height) > 0.5 {
                    ui.measuredListHeight = height
                }
            }
    }

    private func face(_ row: AgentRow, expanded: Bool, branches: Set<String>, at date: Date) -> some View {
        let model = store.trayRowModel(
            row, at: date, showBranch: branches.contains(row.project), expanded: expanded,
            wordsOpen: ui.wordsOpen == row.key
        )
        return TrayRowFace(model: model, selected: ui.keys.selected == row.key, lang: store.lang) { action in
            ui.select(row.key)
            perform(action, on: row)
        }
        .padding(.horizontal, TrayChrome.highlightInset)
        .onHover { inside in
            guard inside, ui.pointerMoved(NSEvent.mouseLocation) else { return }
            ui.select(row.key)
        }
        .contextMenu {
            if model.canFocus {
                Button(t(.goToTerminal)) { perform(.focusTerminal, on: row) }
            }
            if model.attachCommand != nil {
                Button(t(.copyAttach)) { perform(.copyAttach, on: row) }
            }
            if model.canShowChanges {
                Button(t(.showChanges)) { perform(.showChanges, on: row) }
            }
            if model.isUnread {
                Button(t(model.isBlocked ? .ignoreWait : .markSeen)) { perform(.dismiss, on: row) }
                Button(t(.copyAsk)) { perform(.copy, on: row) }
            }
        }
        .transition(.opacity)
    }

    private func perform(_ action: TrayRowModel.Action, on row: AgentRow) {
        switch action {
        case .focusTerminal:
            ui.close()
            store.focusTerminal(row)
        case .dismiss: store.dismiss(row)
        case .copy: store.copyWords(row)
        case .copyAttach: store.copyAttach(row)
        case .toggleWords: ui.toggleWords(row.key)
        case .showChanges:
            ui.close()
            store.showChanges(row)
        }
    }
}

// MARK: - Header Face (pure)

struct TrayHeaderFace: View {
    enum Action {
        case quit
        case markAllSeen
        case quiet(Int)
        case resumeQuiet
    }

    let model: TrayHeaderModel
    var resultCount: Int = 0
    var quietRemaining: String? = nil
    let onAction: (Action) -> Void

    private func t(_ key: L10n.Key) -> String { L10n.t(key, model.lang) }

    var body: some View {
        HStack(spacing: PulseTheme.Space.s) {
            VStack(alignment: .leading, spacing: 1) {
                Text(model.title)
                    .font(PulseTheme.Font.heading)
                    .contentTransition(.numericText())
                if !model.detail.isEmpty {
                    Text(model.detail)
                        .font(PulseTheme.Font.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            if let quietRemaining {
                Label(quietRemaining, systemImage: "bell.slash")
                    .font(PulseTheme.Font.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(String(format: t(.quietActiveBadge), quietRemaining))
            }
            if resultCount > 1 {
                Button(t(.markAllSeenShort)) { onAction(.markAllSeen) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            Menu {
                if quietRemaining != nil {
                    Button(t(.quietResume)) { onAction(.resumeQuiet) }
                } else {
                    Menu(t(.quietNotifications)) {
                        Button(t(.quietFor30m)) { onAction(.quiet(30)) }
                        Button(t(.quietFor1h)) { onAction(.quiet(60)) }
                    }
                }
                Divider()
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

// MARK: - Footer and fold (pure)

/// The last line, as the system's own menu-bar panels end: "Wi-Fi Settings…".
struct TrayFooterFace: View {
    let title: String
    let onOpen: () -> Void

    var body: some View {
        MenuLine(action: onOpen) {
            Text(title)
            Spacer()
            Text("⌘,").foregroundStyle(.secondary)
        }
        .padding(PulseTheme.Space.s)
    }
}

/// The quiet sessions, folded into one line.
struct TrayQuietFace: View {
    let title: String
    let expanded: Bool
    let onToggle: () -> Void

    var body: some View {
        MenuLine(action: onToggle) {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(expanded ? 90 : 0))
        }
        .accessibilityAddTraits(expanded ? .isSelected : [])
    }
}

/// A line that lights up under the pointer, like a menu's.
private struct MenuLine<Content: View>: View {
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var hovering = false

    init(action: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.action = action
        self.content = content()
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: PulseTheme.Space.s) { content }
                .font(PulseTheme.Font.body)
                .padding(.horizontal, PulseTheme.Space.s)
                .padding(.vertical, 5)
                .background {
                    if hovering { PulseTheme.innerShape.fill(PulseTheme.Fill.selected) }
                }
                .contentShape(PulseTheme.innerShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Notice Face (pure)

struct TrayNoticeFace: View {
    let model: TrayNoticeModel
    let onAction: (TrayNoticeModel.Action) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: PulseTheme.Space.s) {
            Image(systemName: model.systemImage)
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
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(PulseTheme.Space.m)
        .background(PulseTheme.Fill.subtle, in: PulseTheme.cardShape)
    }
}

// MARK: - Row Face (pure)

/// The agent's icon with the state in its corner: who and how it is going in
/// one mark, so neither needs a word.
struct AgentStateIcon: View {
    let agent: AgentID
    let lamp: Lamp

    var body: some View {
        AgentIconView(id: agent, size: 18)
            .frame(width: TrayChrome.iconSize, height: TrayChrome.iconSize)
            .background(PulseTheme.Fill.selected, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            // The badge sits in a notch cut from the tile, so it reads on
            // any card and any wallpaper behind the glass.
            .mask(BadgeNotch().fill(style: FillStyle(eoFill: true)))
            .overlay(alignment: .bottomTrailing) {
                LampShapeView(lamp: lamp, size: TrayChrome.badgeSize)
                    .offset(x: 4, y: 4)
            }
            .accessibilityHidden(true)
    }
}

/// Everything but a circle around the badge. Even-odd: the tile's own
/// rectangle with the circle on top.
private struct BadgeNotch: Shape {
    func path(in rect: CGRect) -> Path {
        let radius = TrayChrome.badgeSize / 2 + 1.5
        let center = CGPoint(x: rect.maxX + 4 - TrayChrome.badgeSize / 2, y: rect.maxY + 4 - TrayChrome.badgeSize / 2)
        var path = Path(rect.insetBy(dx: -20, dy: -20))
        path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        return path
    }
}

/// How far a plan is: a hairline, not a control.
private struct PlanLine: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(PulseTheme.Fill.selected)
                Capsule().fill(color).frame(width: max(3, proxy.size.width * fraction))
            }
        }
        .frame(height: 3)
        .accessibilityHidden(true)
    }
}

struct TrayRowFace: View {
    let model: TrayRowModel
    var selected: Bool = false
    var lang: ResolvedLanguage = .en
    let onAction: (TrayRowModel.Action) -> Void

    private func t(_ key: L10n.Key) -> String { L10n.t(key, lang) }

    var body: some View {
        if model.isCard {
            card
        } else if model.canFocus {
            // A row that can bring its terminal forward is a button; one that
            // cannot is plain text — VoiceOver never announces a button that
            // does nothing.
            Button { onAction(.focusTerminal) } label: { line }
                .buttonStyle(.plain)
                .accessibilityLabel(model.accessibilityLabel)
        } else if model.attachCommand != nil {
            // No terminal shows it: a click gives the command that opens one.
            Button { onAction(.copyAttach) } label: { line }
                .buttonStyle(.plain)
                .accessibilityLabel(model.accessibilityLabel)
                .accessibilityHint(t(.copyAttach))
        } else {
            line
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(model.accessibilityLabel)
        }
    }

    private var titleLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: PulseTheme.Space.s) {
            Text(model.title)
                .font(model.isUnread ? PulseTheme.Font.unread : PulseTheme.Font.body)
                .foregroundStyle(model.isQuiet ? .secondary : .primary)
                .lineLimit(model.isCard ? 2 : 1)
            Spacer(minLength: 0)
            if !model.ageText.isEmpty {
                Text(model.ageText)
                    .font(PulseTheme.Font.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
    }

    // MARK: The card

    private var card: some View {
        HStack(alignment: .top, spacing: PulseTheme.Space.m) {
            AgentStateIcon(agent: model.agent, lamp: model.lamp)
            VStack(alignment: .leading, spacing: PulseTheme.Space.s) {
                VStack(alignment: .leading, spacing: 1) {
                    titleLine
                    if !model.place.isEmpty {
                        Text(model.place)
                            .font(PulseTheme.Font.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                cardSummary
                changed
                actions
                notice
            }
        }
        .padding(PulseTheme.Space.m)
        .background(
            selected ? AnyShapeStyle(PulseTheme.Fill.selected.opacity(0.7)) : AnyShapeStyle(PulseTheme.Fill.subtle),
            in: PulseTheme.cardShape
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.accessibilityLabel)
    }

    /// What the turn did, who else was at the same files, and the way to see
    /// it line by line.
    @ViewBuilder
    private var changed: some View {
        if model.facts != nil || model.caution != nil || model.canShowChanges {
            VStack(alignment: .leading, spacing: PulseTheme.Space.xs) {
                if let facts = model.facts {
                    Text(facts)
                        .font(PulseTheme.Font.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                caution
                if model.canShowChanges {
                    Button { onAction(.showChanges) } label: { keyed(t(.showChanges), "⌘Y") }
                        .buttonStyle(.link)
                        .font(PulseTheme.Font.caption)
                }
            }
        }
    }

    @ViewBuilder
    private var caution: some View {
        if let caution = model.caution {
            Label(caution, systemImage: "person.2")
                .font(PulseTheme.Font.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var cardSummary: some View {
        switch model.summary {
        case .ask(let text)?:
            // The whole ask, never cut: this is what the person goes to
            // answer. A long one scrolls.
            ScrollView(.vertical) {
                Text(text)
                    .font(model.askIsCode ? PulseTheme.Font.code : PulseTheme.Font.body)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: 150)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, PulseTheme.Space.s)
            .padding(.vertical, 6)
            .background(PulseTheme.Fill.code, in: PulseTheme.innerShape)
        case .words(let text)?:
            VStack(alignment: .leading, spacing: PulseTheme.Space.xs) {
                if model.wordsOpen == true {
                    // All of it, to read and to select; a long one scrolls.
                    ScrollView(.vertical) { words(text).textSelection(.enabled) }
                        .frame(maxHeight: 280)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    words(text).lineLimit(8)
                }
                if let open = model.wordsOpen {
                    Button { onAction(.toggleWords) } label: {
                        keyed(t(open ? .foldWords : .showAllWords), "␣")
                    }
                    .buttonStyle(.link)
                    .font(PulseTheme.Font.caption)
                }
            }
        case .error(let text)?:
            Text(text)
                .font(PulseTheme.Font.body)
                .foregroundStyle(PulseTheme.warning)
                .lineLimit(6)
                .fixedSize(horizontal: false, vertical: true)
        case nil:
            EmptyView()
        }
    }

    private func words(_ text: String) -> some View {
        Text(text)
            .font(PulseTheme.Font.body)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var actions: some View {
        HStack(spacing: PulseTheme.Space.s) {
            if let command = model.attachCommand {
                Button { onAction(.copyAttach) } label: {
                    keyed(t(.copyAttach), "↩")
                }
                .buttonStyle(.borderedProminent)
                .help(command)
            }
            if model.canFocus {
                Button { onAction(.focusTerminal) } label: {
                    keyed(t(.goToTerminal), "↩")
                }
                .buttonStyle(.borderedProminent)
            }
            Button { onAction(.dismiss) } label: {
                keyed(t(model.isBlocked ? .ignoreWait : .markSeen), "⌘D")
            }
            .buttonStyle(.bordered)
            Spacer(minLength: 4)
            Button { onAction(.copy) } label: {
                Image(systemName: "doc.on.doc").foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help(t(.copyAsk))
            .accessibilityLabel(t(.copyAsk))
        }
        .controlSize(.regular)
    }

    /// A button title with its key, the key dimmed as in a menu — shown
    /// only on the selected card, the one the keyboard answers.
    @ViewBuilder
    private func keyed(_ title: String, _ key: String) -> some View {
        if selected {
            HStack(spacing: 5) {
                Text(title)
                Text(key).opacity(0.65)
            }
        } else {
            Text(title)
        }
    }

    @ViewBuilder
    private var notice: some View {
        if let notice = model.actionNotice {
            Text(notice.text)
                .font(PulseTheme.Font.caption)
                .foregroundStyle(notice.confirms ? AnyShapeStyle(.secondary) : AnyShapeStyle(PulseTheme.warning))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: The line

    private var line: some View {
        HStack(alignment: .top, spacing: PulseTheme.Space.m) {
            AgentStateIcon(agent: model.agent, lamp: model.lamp)
            VStack(alignment: .leading, spacing: 1) {
                titleLine
                if !model.detail.isEmpty {
                    detail
                        .font(PulseTheme.Font.caption)
                        .lineLimit(1)
                }
                if let progress = model.progress {
                    PlanLine(fraction: progress.fraction, color: model.lamp.color)
                        .padding(.top, 5)
                }
                caution.padding(.top, model.caution == nil ? 0 : 2)
                notice
            }
        }
        .padding(.horizontal, PulseTheme.Space.m)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if selected { PulseTheme.cardShape.fill(PulseTheme.Fill.selected) }
        }
        .contentShape(PulseTheme.cardShape)
        .help([model.title, model.place].filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    /// Where, then what — only an error's own words are orange.
    private var detail: Text {
        guard case .error(let words)? = model.summary else {
            return Text(model.detail).foregroundStyle(.secondary)
        }
        let error = Text(words).foregroundStyle(PulseTheme.warning)
        guard model.detail.hasSuffix(words), model.detail != words else { return error }
        let spot = Text(String(model.detail.dropLast(words.count))).foregroundStyle(.secondary)
        return Text("\(spot)\(error)")
    }
}

// MARK: - TrayUI (per-open popover state)

@MainActor
@Observable
final class TrayUI {
    /// What the tray lists now: what matters, then the folded quiet ones.
    struct List: Equatable {
        var shown: [AgentRow] = []
        var quiet: [AgentRow] = []
        /// The first result: the one drawn as a card.
        var hero: SessionKey?
        var quietOpen = false

        /// What the arrow keys walk.
        var reachable: [AgentRow] { quietOpen ? shown + quiet : shown }
    }

    let store: StatusStore
    var keys = TrayKeys.State()
    var generation = 0
    var maxListHeight: Double = Double(TrayChrome.maxListHeight)
    var measuredListHeight: Double = 44
    /// The person's choice for this opening; nil: open only when nothing
    /// else is listed.
    var quietOpen: Bool?
    /// The card whose words are shown whole.
    var wordsOpen: SessionKey?
    @ObservationIgnored var onClose: (() -> Void)?
    @ObservationIgnored private var frozenOrder: [SessionKey] = []
    /// Rows that mattered at any time since the tray opened: they stay put.
    @ObservationIgnored private var kept: Set<SessionKey> = []
    @ObservationIgnored private var openPointer = NSPoint.zero

    init(store: StatusStore) {
        self.store = store
    }

    var list: List {
        let split = TrayOrder.split(store.rows, kept: kept, frozen: frozenOrder)
        return List(
            shown: split.shown,
            quiet: split.quiet,
            hero: split.shown.first(where: \.isYourTurn)?.key,
            quietOpen: quietOpen ?? split.shown.isEmpty
        )
    }

    var selectedRow: AgentRow? {
        guard let selected = keys.selected else { return nil }
        return list.reachable.first { $0.key == selected }
    }

    func open(pointer: NSPoint) {
        generation += 1
        openPointer = pointer
        quietOpen = nil
        wordsOpen = nil
        let rows = store.rows
        frozenOrder = rows.map(\.key)
        kept = Set(rows.filter { !$0.isQuiet }.map(\.key))
        keys = TrayKeys.State(selected: list.reachable.first?.key)
        applyPendingReveal()
    }

    func applyPendingReveal() {
        guard let reveal = store.takePendingReveal() else { return }
        let list = self.list
        if list.quiet.contains(where: { $0.key == reveal }) { quietOpen = true }
        if (list.shown + list.quiet).contains(where: { $0.key == reveal }) {
            keys.selected = reveal
        }
    }

    func absorbScan() {
        let rows = store.rows
        frozenOrder = TrayOrder.extend(frozenOrder, with: rows)
        kept.formUnion(rows.filter { !$0.isQuiet }.map(\.key))
        keys = TrayKeys.normalize(keys, rows: keyRows)
    }

    func select(_ key: SessionKey) {
        if keys.selected != key { keys.selected = key }
    }

    func pointerMoved(_ location: NSPoint) -> Bool {
        hypot(location.x - openPointer.x, location.y - openPointer.y) > 2
    }

    func toggleWords(_ key: SessionKey) {
        wordsOpen = wordsOpen == key ? nil : key
    }

    func close() {
        onClose?()
    }

    private var keyRows: [TrayKeys.Row] {
        let list = self.list
        return list.reachable.map { row in
            let face = store.trayRowModel(row, at: Date(), expanded: row.key == list.hero)
            return TrayKeys.Row(row, canExpand: face.wordsOpen != nil, hasChanges: face.canShowChanges)
        }
    }

    @discardableResult
    func handle(_ key: TrayKeys.Key) -> Bool {
        let outcome = TrayKeys.reduce(keys, key, rows: keyRows)
        if keys != outcome.state { keys = outcome.state }
        guard let effect = outcome.effect else { return outcome.handled }
        switch effect {
        case .focus(let target):
            if let row = store.rows.first(where: { $0.key == target }) {
                close()
                store.focusTerminal(row)
            }
        case .copyAttach(let target):
            if let row = store.rows.first(where: { $0.key == target }) { store.copyAttach(row) }
        case .toggleWords(let target):
            toggleWords(target)
        case .showChanges(let target):
            if let row = store.rows.first(where: { $0.key == target }) {
                close()
                store.showChanges(row)
            }
        case .dismiss(let target):
            if let row = store.rows.first(where: { $0.key == target }) {
                store.dismiss(row)
                advance(from: target)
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

    /// ⌘D again and again walks through everything that wants a look.
    private func advance(from done: SessionKey) {
        if let next = list.shown.first(where: { $0.key != done && ($0.isBlocked || $0.isYourTurn) }) {
            keys.selected = next.key
        }
    }
}
