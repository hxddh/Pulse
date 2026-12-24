// What a result changed: its files, and one file's lines. A window of its
// own — a diff does not fit a popover — opened by "See changes", read-only.

import AppKit
import Observation
import SwiftUI

// MARK: - Face (pure)

struct ChangesFace: View {
    static let size = NSSize(width: 920, height: 600)
    static let listWidth: CGFloat = 260

    let model: ChangesModel
    let onSelect: (String) -> Void

    private func t(_ key: L10n.Key) -> String { L10n.t(key, model.lang) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let empty = model.emptyText {
                Text(empty)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let changes = model.changes {
                HStack(spacing: 0) {
                    fileList(changes.files).frame(width: Self.listWidth)
                    Divider()
                    detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            Text(t(.changesNote))
                .font(PulseTheme.Font.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, PulseTheme.Space.l)
                .padding(.vertical, PulseTheme.Space.s)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(model.title).font(PulseTheme.Font.heading).lineLimit(1)
            Text([model.place, model.summary].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(PulseTheme.Font.caption)
                .foregroundStyle(.secondary)
            if let caution = model.changes?.caution(lang: model.lang) {
                Label(caution, systemImage: "person.2").font(PulseTheme.Font.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PulseTheme.Space.l)
        .padding(.vertical, PulseTheme.Space.m)
    }

    private func fileList(_ files: [TurnChanges.File]) -> some View {
        List(selection: Binding(get: { model.selected }, set: { path in if let path { onSelect(path) } })) {
            ForEach(files) { file in
                HStack(spacing: PulseTheme.Space.s) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(file.name).lineLimit(1).truncationMode(.middle)
                        let folder = (file.path as NSString).deletingLastPathComponent
                        if !folder.isEmpty {
                            Text(folder)
                                .font(PulseTheme.Font.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                    Spacer(minLength: 0)
                    counts(file)
                }
                .tag(file.path)
                .help(file.path)
                .accessibilityElement(children: .combine)
            }
        }
        .listStyle(.inset)
    }

    private func counts(_ file: TurnChanges.File) -> some View {
        HStack(spacing: PulseTheme.Space.xs) {
            if let added = file.added, added > 0 { Text("+\(added)").foregroundStyle(Color(nsColor: .systemGreen)) }
            if let removed = file.removed, removed > 0 { Text("−\(removed)").foregroundStyle(Color(nsColor: .systemRed)) }
        }
        .font(PulseTheme.Font.caption.monospacedDigit())
        .fixedSize()
    }

    @ViewBuilder
    private var detail: some View {
        switch model.detail {
        case .loading:
            ProgressView().controlSize(.small)
        case .words(let text):
            Text(text)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(PulseTheme.Space.l)
        case .lines(let patch):
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(patch.lines.enumerated()), id: \.offset) { _, line in
                        PatchLine(line: line)
                    }
                    if patch.cut {
                        Text(t(.changesCut))
                            .font(PulseTheme.Font.caption)
                            .foregroundStyle(.secondary)
                            .padding(PulseTheme.Space.m)
                    }
                }
                .padding(.vertical, PulseTheme.Space.xs)
            }
            .id(model.selected)
        }
    }
}

/// One line of a diff: its number, its sign, its text wrapped whole.
private struct PatchLine: View {
    let line: FilePatch.Line

    var body: some View {
        if line.kind == .gap {
            Divider().padding(.vertical, PulseTheme.Space.s)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: PulseTheme.Space.s) {
                Text(line.number.map(String.init) ?? "")
                    .foregroundStyle(.tertiary)
                    .frame(width: 40, alignment: .trailing)
                Text(sign)
                    .foregroundStyle(.secondary)
                    .frame(width: 8)
                Text(line.text.isEmpty ? " " : line.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(PulseTheme.Font.code)
            .padding(.trailing, PulseTheme.Space.m)
            .padding(.vertical, 1)
            .background(tint)
        }
    }

    private var sign: String {
        switch line.kind {
        case .added: return "+"
        case .removed: return "−"
        case .context, .gap: return ""
        }
    }

    private var tint: Color {
        switch line.kind {
        case .added: return Color(nsColor: .systemGreen).opacity(0.14)
        case .removed: return Color(nsColor: .systemRed).opacity(0.14)
        case .context, .gap: return .clear
        }
    }
}

// MARK: - The window

/// What the open window shows; Git is read off the main thread.
@MainActor
@Observable
final class ChangesReader {
    private(set) var model: ChangesModel
    /// Which opening and which file an answer is for: a late one is dropped.
    @ObservationIgnored private var token = 0

    init(_ model: ChangesModel) { self.model = model }

    func open(_ next: ChangesModel, cwd: String, sinceMs: Int64) {
        token += 1
        model = next
        if next.changes != nil {
            selectFirst()
            return
        }
        // Not read as the turn ended: now, because the person asked.
        let asked = token
        Task { [weak self] in
            let changes = await Task.detached(priority: .userInitiated) { () -> TurnChanges? in
                guard let git = GitChanges.executable(), let root = GitChanges.root(cwd: cwd) else { return nil }
                return GitChanges.measure(root: root, sinceMs: sinceMs, git: git)
            }.value
            guard let self, self.token == asked else { return }
            self.model.changes = changes
            self.model.failed = changes == nil
            self.selectFirst()
        }
    }

    private func selectFirst() {
        if let first = model.changes?.files.first { select(first.path) }
    }

    func select(_ path: String) {
        guard model.selected != path, let changes = model.changes,
              let file = changes.files.first(where: { $0.path == path }) else { return }
        token += 1
        let asked = token
        model.selected = path
        model.detail = .loading
        Task { [weak self] in
            let patch = await Task.detached(priority: .userInitiated) {
                GitChanges.executable().flatMap { GitChanges.patch(file, in: changes, git: $0) }
            }.value
            guard let self, self.token == asked else { return }
            guard let patch else {
                self.model.detail = .words(L10n.t(.changesUnreadable, self.model.lang))
                return
            }
            self.model.detail = patch.lines.isEmpty ? .words(L10n.t(.changesNoLines, self.model.lang)) : .lines(patch)
        }
    }
}

private struct ChangesRoot: View {
    let reader: ChangesReader

    var body: some View {
        ChangesFace(model: reader.model) { reader.select($0) }
            .frame(minWidth: 640, minHeight: 360)
    }
}

/// One window, reused: opening another result's changes replaces it.
@MainActor
final class ChangesWindowController {
    static let shared = ChangesWindowController()

    private var window: NSWindow?
    private var reader: ChangesReader?

    func show(_ model: ChangesModel, cwd: String, sinceMs: Int64) {
        let reader = self.reader ?? ChangesReader(model)
        self.reader = reader
        let window = self.window ?? make(reader)
        window.title = model.title
        reader.open(model, cwd: cwd, sinceMs: sinceMs)
        if !window.isVisible { window.center() }
        NSApp?.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private func make(_ reader: ChangesReader) -> NSWindow {
        let host = NSHostingController(rootView: ChangesRoot(reader: reader))
        host.sizingOptions = [.minSize]
        let win = NSWindow(contentViewController: host)
        win.identifier = NSUserInterfaceItemIdentifier("pulse-changes")
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        win.setContentSize(ChangesFace.size)
        win.isReleasedWhenClosed = false
        win.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window = win
        return win
    }
}
