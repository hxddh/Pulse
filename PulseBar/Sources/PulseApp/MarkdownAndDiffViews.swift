import AppKit
import Foundation
import PulseKit
import SwiftUI

// MARK: - Crisp Vector Lamp Renderer (Distinct Amber Failure State + Muted Slash)

package enum LampRenderer {
    @MainActor
    package static func statusBarImage(for lamp: LampState, isMuted: Bool = false, size: CGFloat = 15) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let inset = rect.insetBy(dx: 2.0, dy: 2.0)
            let alpha: CGFloat = isMuted ? 0.52 : 1.0

            switch lamp {
            case .needsYou:
                NSColor.systemRed.withAlphaComponent(alpha).setFill()
                NSBezierPath(ovalIn: inset).fill()

            case .ready(_, let hasFailure):
                let fill = hasFailure
                    ? NSColor.systemOrange.withAlphaComponent(alpha)
                    : NSColor.systemBlue.withAlphaComponent(alpha)
                fill.setFill()
                NSBezierPath(ovalIn: inset).fill()
                NSColor.white.withAlphaComponent(isMuted ? 0.85 : 1.0).setStroke()
                if hasFailure {
                    let stem = NSBezierPath()
                    stem.lineWidth = 1.65
                    stem.lineCapStyle = .round
                    stem.move(to: NSPoint(x: rect.midX, y: rect.midY + 2.6))
                    stem.line(to: NSPoint(x: rect.midX, y: rect.midY - 0.5))
                    stem.stroke()
                    NSColor.white.withAlphaComponent(isMuted ? 0.85 : 1.0).setFill()
                    NSBezierPath(ovalIn: NSRect(x: rect.midX - 0.9, y: rect.midY - 3.3, width: 1.8, height: 1.8)).fill()
                } else {
                    let check = NSBezierPath()
                    check.lineWidth = 1.65
                    check.lineCapStyle = .round
                    check.lineJoinStyle = .round
                    check.move(to: NSPoint(x: rect.midX - 2.6, y: rect.midY - 0.1))
                    check.line(to: NSPoint(x: rect.midX - 0.6, y: rect.midY - 2.1))
                    check.line(to: NSPoint(x: rect.midX + 2.8, y: rect.midY + 2.1))
                    check.stroke()
                }

            case .active:
                NSColor.systemGreen.withAlphaComponent(alpha).setStroke()
                let ring = NSBezierPath(ovalIn: inset.insetBy(dx: 0.9, dy: 0.9))
                ring.lineWidth = 1.9
                ring.stroke()

            case .quiet:
                NSColor.labelColor.withAlphaComponent(alpha).setStroke()
                let ring = NSBezierPath(ovalIn: inset.insetBy(dx: 1.0, dy: 1.0))
                ring.lineWidth = 1.4
                ring.stroke()
            }

            if isMuted {
                NSColor.labelColor.withAlphaComponent(0.75).setStroke()
                let slash = NSBezierPath()
                slash.lineWidth = 1.35
                slash.lineCapStyle = .round
                slash.move(to: NSPoint(x: rect.minX + 2.2, y: rect.minY + 2.2))
                slash.line(to: NSPoint(x: rect.maxX - 2.2, y: rect.maxY - 2.2))
                slash.stroke()
            }
            return true
        }
        img.isTemplate = (lamp == .quiet && !isMuted)
        return img
    }
}

package struct StatusDotBadge: View {
    let status: SessionStatus
    let l10n: L10n

    package var body: some View {
        ZStack {
            switch status {
            case .waiting:
                Circle().fill(Color.red)
            case .ready(let outcome):
                Circle().fill(outcome.failed ? Color.orange : Color.blue)
                Image(systemName: outcome.failed ? "exclamationmark" : "checkmark")
                    .font(.system(size: 6, weight: .bold))
                    .foregroundStyle(.white)
            case .working:
                Circle()
                    .strokeBorder(Color.green, lineWidth: 1.8)
            case .idle(.discovered):
                Circle()
                    .strokeBorder(Color.secondary.opacity(0.7), style: StrokeStyle(lineWidth: 1.2, dash: [2, 1.5]))
            case .idle:
                Circle()
                    .strokeBorder(Color.secondary.opacity(0.8), lineWidth: 1.3)
            }
        }
        .frame(width: 10, height: 10)
        .accessibilityElement()
        .accessibilityLabel(l10n.statusBadge(status))
    }
}

// MARK: - Cached Native Markdown Renderer (GFM Tables, Code Copy + Syntax Tinting, Lists, Blockquotes)

package struct MarkdownMessageView: View {
    let text: String
    let l10n: L10n

    @State private var copiedBlockIndex: Int?

    package init(text: String, l10n: L10n) {
        self.text = text
        self.l10n = l10n
    }

    package var body: some View {
        let blocks = MarkdownBlockCache.blocks(for: text)
        VStack(alignment: .leading, spacing: 11) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { idx, block in
                switch block {
                case .heading(let level, let content):
                    Text(inlineAttributed(content))
                        .font(level == 1 ? Font.title3.weight(.semibold) : Font.headline)
                        .accessibilityAddTraits(.isHeader)
                        .textSelection(.enabled)
                        .padding(.top, level <= 2 ? 3 : 1)

                case .codeBlock(let lang, let code):
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 6) {
                            Text(lang)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(code, forType: .string)
                                copiedBlockIndex = idx
                                Task {
                                    try? await Task.sleep(for: .seconds(1.5))
                                    if copiedBlockIndex == idx { copiedBlockIndex = nil }
                                }
                            } label: {
                                Label(
                                    copiedBlockIndex == idx ? l10n.copied : l10n.copyText,
                                    systemImage: copiedBlockIndex == idx ? "checkmark" : "doc.on.doc"
                                )
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(SyntaxHighlighter.highlight(code, language: lang))
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                                .padding(.horizontal, 10)
                                .padding(.bottom, 10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                case .table(let headers, let rows):
                    ScrollView(.horizontal, showsIndicators: true) {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(spacing: 0) {
                                ForEach(Array(headers.enumerated()), id: \.offset) { colIdx, cell in
                                    Text(inlineAttributed(cell))
                                        .font(.callout.weight(.semibold))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 6)
                                        .frame(minWidth: 90, alignment: .leading)
                                    if colIdx + 1 < headers.count {
                                        Divider().opacity(0.35)
                                    }
                                }
                            }
                            .background(Color.primary.opacity(0.05))

                            ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                                Divider().opacity(0.3)
                                HStack(spacing: 0) {
                                    ForEach(0..<headers.count, id: \.self) { colIdx in
                                        let cell = colIdx < row.count ? row[colIdx] : ""
                                        Text(inlineAttributed(cell))
                                            .font(.callout)
                                            .textSelection(.enabled)
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 5)
                                            .frame(minWidth: 90, alignment: .leading)
                                        if colIdx + 1 < headers.count {
                                            Divider().opacity(0.25)
                                        }
                                    }
                                }
                                .background(rowIdx % 2 == 1 ? Color.primary.opacity(0.02) : Color.clear)
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
                        )
                    }

                case .blockquote(let content):
                    HStack(alignment: .top, spacing: 8) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(.quaternary)
                            .frame(width: 2.5)
                        Text(inlineAttributed(content))
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 2)

                case .bullet(let indent, let marker, let content):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(marker)
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(inlineAttributed(content))
                            .font(.body)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(min(indent, 3) * 14))

                case .divider:
                    Divider().opacity(0.45).padding(.vertical, 2)

                case .paragraph(let content):
                    Text(inlineAttributed(content))
                        .font(.body)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func inlineAttributed(_ raw: String) -> AttributedString {
        (try? AttributedString(markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(raw)
    }
}

private enum MarkdownBlock: Sendable {
    case heading(Int, String)
    case codeBlock(String, String)
    case table([String], [[String]])
    case blockquote(String)
    case bullet(Int, String, String)
    case divider
    case paragraph(String)
}

@MainActor
private enum MarkdownBlockCache {
    private static var cache: [Int: (String, [MarkdownBlock])] = [:]

    static func blocks(for raw: String) -> [MarkdownBlock] {
        let key = raw.hashValue
        if let hit = cache[key], hit.0 == raw {
            return hit.1
        }
        let parsed = parse(raw)
        if cache.count > 48 { cache.removeAll(keepingCapacity: true) }
        cache[key] = (raw, parsed)
        return parsed
    }

    private static func parse(_ raw: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var i = 0
        var paragraphBuffer: [String] = []

        func flushParagraph() {
            if !paragraphBuffer.isEmpty {
                blocks.append(.paragraph(paragraphBuffer.joined(separator: "\n")))
                paragraphBuffer.removeAll()
            }
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code block
            if trimmed.hasPrefix("```") {
                flushParagraph()
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                i += 1
                var codeLines: [String] = []
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                blocks.append(.codeBlock(lang, codeLines.joined(separator: "\n")))
                if i < lines.count { i += 1 }
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            // Horizontal rule
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flushParagraph()
                blocks.append(.divider)
                i += 1
                continue
            }

            // GFM Table (header row + separator row containing ---)
            if trimmed.contains("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                flushParagraph()
                let headers = splitTableRow(trimmed)
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let rowLine = lines[i].trimmingCharacters(in: .whitespaces)
                    guard !rowLine.isEmpty, rowLine.contains("|") else { break }
                    rows.append(splitTableRow(rowLine))
                    i += 1
                }
                if !headers.isEmpty {
                    blocks.append(.table(headers, rows))
                    continue
                }
            }

            // Strict heading: 1..6 '#' followed by a space (never turns `#123` into H1)
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix { $0 == "#" }.count
                let after = trimmed.dropFirst(hashes)
                if hashes >= 1, hashes <= 6, after.first == " " {
                    let rest = after.trimmingCharacters(in: .whitespaces)
                    if !rest.isEmpty {
                        flushParagraph()
                        blocks.append(.heading(min(hashes, 3), rest))
                        i += 1
                        continue
                    }
                }
            }

            // Blockquote
            if trimmed.hasPrefix("> ") || trimmed == ">" {
                flushParagraph()
                var qLines: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix("> ") {
                        qLines.append(String(t.dropFirst(2)))
                        i += 1
                    } else if t == ">" {
                        qLines.append("")
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.blockquote(qLines.joined(separator: "\n")))
                continue
            }

            // Unordered list (with indentation depth)
            let leadingSpaces = line.prefix { $0 == " " }.count
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                flushParagraph()
                blocks.append(.bullet(leadingSpaces / 2, "•", String(trimmed.dropFirst(2))))
                i += 1
                continue
            }

            // Ordered list (`1. item`)
            if let dotIdx = trimmed.firstIndex(of: "."),
               dotIdx > trimmed.startIndex,
               trimmed[trimmed.startIndex..<dotIdx].allSatisfy(\.isNumber)
            {
                let afterDot = trimmed.index(after: dotIdx)
                if afterDot < trimmed.endIndex && trimmed[afterDot] == " " {
                    flushParagraph()
                    let num = String(trimmed[trimmed.startIndex...dotIdx])
                    let body = String(trimmed[trimmed.index(after: afterDot)...])
                    blocks.append(.bullet(leadingSpaces / 2, num, body))
                    i += 1
                    continue
                }
            }

            paragraphBuffer.append(line)
            i += 1
        }
        flushParagraph()
        return blocks
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.contains("-") && t.contains("|") else { return false }
        let allowed = CharacterSet(charactersIn: "|-: \t")
        return t.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

private enum SyntaxHighlighter {
    private static let keywords: Set<String> = [
        "func", "let", "var", "struct", "class", "enum", "actor", "protocol", "extension",
        "return", "if", "else", "guard", "switch", "case", "for", "while", "in", "try", "catch",
        "throw", "throws", "async", "await", "import", "public", "private", "package", "static",
        "const", "function", "export", "default", "from", "def", "None", "True", "False",
        "true", "false", "nil", "null", "self", "Self", "fn", "pub", "impl", "match", "type",
    ]

    static func highlight(_ code: String, language: String) -> AttributedString {
        var result = AttributedString(code)
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
        var offset = code.startIndex

        for lineSub in lines {
            let line = String(lineSub)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let lineEnd = code.index(offset, offsetBy: line.count)
            if trimmed.hasPrefix("//") || trimmed.hasPrefix("#") || trimmed.hasPrefix("-- ") {
                if let range = Range(offset..<lineEnd, in: result) {
                    result[range].foregroundColor = .secondary
                }
            } else {
                // Highlight double-quoted strings and keywords simply without regex allocations.
                var cursor = offset
                var inQuote = false
                var quoteStart = offset
                var wordStart: String.Index?

                while cursor < lineEnd {
                    let ch = code[cursor]
                    if ch == "\"" {
                        if inQuote {
                            let end = code.index(after: cursor)
                            if let r = Range(quoteStart..<end, in: result) {
                                result[r].foregroundColor = .orange
                            }
                            inQuote = false
                        } else {
                            wordStart = nil
                            inQuote = true
                            quoteStart = cursor
                        }
                    } else if !inQuote {
                        if ch.isLetter || ch == "_" {
                            if wordStart == nil { wordStart = cursor }
                        } else {
                            if let ws = wordStart {
                                let token = String(code[ws..<cursor])
                                if keywords.contains(token), let r = Range(ws..<cursor, in: result) {
                                    result[r].foregroundColor = .purple
                                }
                                wordStart = nil
                            }
                        }
                    }
                    cursor = code.index(after: cursor)
                }
                if let ws = wordStart, !inQuote {
                    let token = String(code[ws..<lineEnd])
                    if keywords.contains(token), let r = Range(ws..<lineEnd, in: result) {
                        result[r].foregroundColor = .purple
                    }
                }
            }
            offset = lineEnd < code.endIndex ? code.index(after: lineEnd) : lineEnd
        }
        return result
    }
}

// MARK: - Native NSTextView Diff Viewer with Separate Non-Copyable Line-Number Gutter & Full-Width Highlights

package struct NativeDiffView: NSViewRepresentable {
    let patch: String
    let selectedFile: String?
    let hunkNonce: Int
    let hunkDelta: Int
    let onHunkStateChange: (@MainActor (Int, Int) -> Void)?
    let onOpenLine: (@MainActor (String, Int) -> Void)?

    package init(
        patch: String,
        selectedFile: String?,
        hunkNonce: Int = 0,
        hunkDelta: Int = 0,
        onHunkStateChange: (@MainActor (Int, Int) -> Void)? = nil,
        onOpenLine: (@MainActor (String, Int) -> Void)? = nil
    ) {
        self.patch = patch
        self.selectedFile = selectedFile
        self.hunkNonce = hunkNonce
        self.hunkDelta = hunkDelta
        self.onHunkStateChange = onHunkStateChange
        self.onOpenLine = onOpenLine
    }

    package final class Coordinator {
        var lastPatch: String = ""
        var lastFile: String?
        var hunkRanges: [NSRange] = []
        var currentHunkIndex: Int = -1
        var lastHunkNonce: Int = 0
    }

    package func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    package func makeNSView(context: Context) -> NSScrollView {
        let scrollView = DiffScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = NSColor.textBackgroundColor
        scrollView.borderType = .noBorder

        let textView = DiffTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.drawsBackground = true
        textView.backgroundColor = NSColor.textBackgroundColor
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.textContainerInset = NSSize(width: 10, height: 10)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        // Force TextKit 1 so NSRulerView line-fragment enumeration is exact at 60fps on macOS 26.
        _ = textView.layoutManager

        scrollView.documentView = textView

        let ruler = DiffLineNumberRulerView(scrollView: scrollView, textView: textView)
        ruler.onOpenLine = onOpenLine
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true

        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            ruler,
            selector: #selector(DiffLineNumberRulerView.refreshGutter),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )

        return scrollView
    }

    package func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let scrollView = scrollView as? DiffScrollView,
              let textView = scrollView.documentView as? DiffTextView,
              let ruler = scrollView.verticalRulerView as? DiffLineNumberRulerView
        else { return }
        ruler.onOpenLine = onOpenLine
        let coord = context.coordinator

        if coord.lastPatch != patch || coord.lastFile != selectedFile {
            coord.lastPatch = patch
            coord.lastFile = selectedFile
            let filtered = selectedFile.map { TurnDiff.section(of: patch, path: $0) } ?? patch
            let parsed = Self.buildRenderedDiff(diff: filtered)
            coord.hunkRanges = parsed.hunkRanges
            coord.currentHunkIndex = -1
            textView.lineMeta = parsed.lines
            ruler.lineMeta = parsed.lines
            textView.textStorage?.setAttributedString(parsed.attributed)
            scrollView.showStart()
            ruler.needsDisplay = true
            textView.needsDisplay = true

            let total = parsed.hunkRanges.count
            if let callback = onHunkStateChange {
                Task { @MainActor in callback(0, total) }
            }
        }

        if hunkNonce != coord.lastHunkNonce {
            coord.lastHunkNonce = hunkNonce
            let count = coord.hunkRanges.count
            if count > 0 {
                if coord.currentHunkIndex < 0 {
                    coord.currentHunkIndex = hunkDelta >= 0 ? 0 : count - 1
                } else {
                    coord.currentHunkIndex = (coord.currentHunkIndex + hunkDelta + count) % count
                }
                let targetRange = coord.hunkRanges[coord.currentHunkIndex]
                scrollView.show(targetRange, in: textView)
                textView.showFindIndicator(for: targetRange)
                let currentOneBased = coord.currentHunkIndex + 1
                if let callback = onHunkStateChange {
                    Task { @MainActor in callback(currentOneBased, count) }
                }
            }
        }
    }

    // MARK: - Line Metadata & Intra-Line Word-Diff Colorizer

    struct DiffLineMeta {
        let charRange: NSRange
        let kind: DiffLine.Kind
        let number: Int?
        let filePath: String
    }

    private struct RenderedDiff {
        let attributed: NSAttributedString
        let lines: [DiffLineMeta]
        let hunkRanges: [NSRange]
    }

    private static func buildRenderedDiff(diff: String) -> RenderedDiff {
        let l10n = L10n()
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let title = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let code: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        let quiet: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.tertiaryLabelColor]
        let lines = DiffLine.lines(of: diff)
        let result = NSMutableAttributedString()
        var metas: [DiffLineMeta] = []
        var hunks: [NSRange] = []
        metas.reserveCapacity(lines.count)
        result.beginEditing()
        for (index, line) in lines.enumerated() {
            let attributes: [NSAttributedString.Key: Any]
            let text: String
            switch line.kind {
            case .file:
                text = line.text
                attributes = [.font: title, .foregroundColor: NSColor.labelColor]
            case .hunk:
                text = line.text.isEmpty ? "⋯" : "⋯ " + line.text
                attributes = quiet
            case .noText:
                text = l10n.noTextChange
                attributes = quiet
            case .noNewline:
                text = l10n.noNewlineAtEnd
                attributes = quiet
            case .added, .removed, .context:
                text = line.text
                attributes = code
            }
            let start = result.length
            result.append(NSAttributedString(string: index + 1 < lines.count ? text + "\n" : text, attributes: attributes))
            if line.kind == .added || line.kind == .removed {
                let color: NSColor = line.kind == .added ? .systemGreen : .systemRed
                result.addAttribute(.foregroundColor, value: color, range: NSRange(location: start, length: 1))
            }
            let range = NSRange(location: start, length: result.length - start)
            if line.kind == .hunk { hunks.append(range) }
            metas.append(DiffLineMeta(charRange: range, kind: line.kind, number: line.number, filePath: line.path))
            // A line and the one that took its place: the part that differs stands out.
            if line.kind == .added, index > 0, lines[index - 1].kind == .removed, index < 2 || lines[index - 2].kind != .removed,
               let (removed, added) = computeChangedSpan(old: lines[index - 1].text, new: line.text)
            {
                result.addAttribute(.backgroundColor, value: NSColor.systemRed.withAlphaComponent(0.28),
                                    range: NSRange(location: metas[index - 1].charRange.location + removed.location, length: removed.length))
                result.addAttribute(.backgroundColor, value: NSColor.systemGreen.withAlphaComponent(0.28),
                                    range: NSRange(location: start + added.location, length: added.length))
            }
        }
        result.endEditing()
        return RenderedDiff(attributed: result, lines: metas, hunkRanges: hunks)
    }

    private static func computeChangedSpan(old: String, new: String) -> (NSRange, NSRange)? {
        let oldNS = old as NSString
        let newNS = new as NSString
        guard oldNS.length > 1, newNS.length > 1 else { return nil }
        // Skip the leading '-' / '+' prefix character at index 0.
        var prefix = 1
        let maxPrefix = min(oldNS.length, newNS.length)
        while prefix < maxPrefix && oldNS.character(at: prefix) == newNS.character(at: prefix) {
            prefix += 1
        }
        var oldEnd = oldNS.length
        var newEnd = newNS.length
        while oldEnd > prefix && newEnd > prefix && oldNS.character(at: oldEnd - 1) == newNS.character(at: newEnd - 1) {
            oldEnd -= 1
            newEnd -= 1
        }
        let oldLen = oldEnd - prefix
        let newLen = newEnd - prefix
        guard oldLen > 0 || newLen > 0 else { return nil }
        // Skip if almost the entire line changed (noise).
        if oldLen == oldNS.length - 1 && newLen == newNS.length - 1 { return nil }
        return (NSRange(location: prefix, length: oldLen), NSRange(location: prefix, length: newLen))
    }
}

/// Keeps the first column in view: the part beside the gutter, once both have their size.
@MainActor
private final class DiffScrollView: NSScrollView {
    /// New text was set and the view may not have been laid out since.
    private var startPending = false

    func showStart() {
        startPending = true
        scrollToEdge(top: true)
        Task { @MainActor [weak self] in self?.settleStart() }
    }

    func show(_ range: NSRange, in textView: NSTextView) {
        startPending = false
        textView.scrollRangeToVisible(range)
        scrollToEdge(top: false)
    }

    override func tile() {
        super.tile()
        if startPending { scrollToEdge(top: true) }
    }

    override func scrollWheel(with event: NSEvent) {
        startPending = false
        super.scrollWheel(with: event)
    }

    private func settleStart() {
        guard startPending else { return }
        scrollToEdge(top: true)
        // Without a size yet, the first layout does it.
        if contentView.bounds.width > 0 { startPending = false }
    }

    private func scrollToEdge(top: Bool) {
        let clip = contentView
        // The gutter may lie over the clip view, so the first column can start left of zero.
        let far = CGFloat(-100_000)
        let asked = NSRect(origin: NSPoint(x: far, y: top ? far : clip.bounds.minY), size: clip.bounds.size)
        clip.scroll(to: clip.constrainBoundsRect(asked).origin)
        reflectScrolledClipView(clip)
    }
}

/// Custom `NSTextView` that paints full-width row highlight backgrounds cleanly (never ragged text-width boxes).
@MainActor
private final class DiffTextView: NSTextView {
    var lineMeta: [NativeDiffView.DiffLineMeta] = []

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let lm = layoutManager, let tc = textContainer, !lineMeta.isEmpty else { return }

        let inset = textContainerOrigin
        let visibleGlyphs = lm.glyphRange(forBoundingRect: rect.offsetBy(dx: -inset.x, dy: -inset.y), in: tc)
        let visibleChars = lm.characterRange(forGlyphRange: visibleGlyphs, actualGlyphRange: nil)
        let visStart = visibleChars.location
        let visEnd = NSMaxRange(visibleChars)

        // Binary search first line overlapping visible range
        var lo = 0
        var hi = lineMeta.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if NSMaxRange(lineMeta[mid].charRange) <= visStart {
                lo = mid + 1
            } else {
                hi = mid
            }
        }

        for idx in lo..<lineMeta.count {
            let meta = lineMeta[idx]
            if meta.charRange.location > visEnd { break }

            let fillColor: NSColor?
            switch meta.kind {
            case .added: fillColor = NSColor.systemGreen.withAlphaComponent(0.11)
            case .removed: fillColor = NSColor.systemRed.withAlphaComponent(0.12)
            case .file: fillColor = NSColor.labelColor.withAlphaComponent(0.06)
            case .hunk, .context, .noText, .noNewline: fillColor = nil
            }
            guard let fillColor else { continue }

            let glyphRange = lm.glyphRange(forCharacterRange: meta.charRange, actualCharacterRange: nil)
            if glyphRange.length == 0 { continue }
            var lineRect = lm.lineFragmentRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
            lineRect.origin.x = rect.minX
            lineRect.origin.y += inset.y
            lineRect.size.width = max(bounds.width, rect.width)
            fillColor.setFill()
            lineRect.fill()
        }
    }
}

/// Line numbers beside the code, never in what is copied: where a line is now, or was if it is gone.
/// Clicking one opens that line in the running editor.
@MainActor
private final class DiffLineNumberRulerView: NSRulerView {
    weak var textView: DiffTextView?
    var lineMeta: [NativeDiffView.DiffLineMeta] = []
    var onOpenLine: (@MainActor (String, Int) -> Void)?

    private let gutterFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
    private let gutterColor = NSColor.tertiaryLabelColor

    init(scrollView: NSScrollView, textView: DiffTextView) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        self.clientView = textView
        self.ruleThickness = 52
        // Views do not clip by default since macOS 14, and the ruler is asked to draw past its own edge:
        // unclipped, its background would cover the code beside it.
        self.clipsToBounds = true
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    /// Only what is drawn here: the ruler's own border is a dark line beside the code.
    override func draw(_ dirtyRect: NSRect) {
        drawHashMarksAndLabels(in: dirtyRect)
    }

    @objc func refreshGutter() {
        needsDisplay = true
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        rect.intersection(bounds).fill()

        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer, !lineMeta.isEmpty else { return }

        let visibleRect = scrollView?.contentView.bounds ?? tv.visibleRect
        let inset = tv.textContainerOrigin
        let visibleGlyphs = lm.glyphRange(forBoundingRect: visibleRect.offsetBy(dx: -inset.x, dy: -inset.y), in: tc)
        let visibleChars = lm.characterRange(forGlyphRange: visibleGlyphs, actualGlyphRange: nil)
        let visStart = visibleChars.location
        let visEnd = NSMaxRange(visibleChars)

        var lo = 0
        var hi = lineMeta.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if NSMaxRange(lineMeta[mid].charRange) <= visStart {
                lo = mid + 1
            } else {
                hi = mid
            }
        }

        let attrs: [NSAttributedString.Key: Any] = [
            .font: gutterFont,
            .foregroundColor: gutterColor,
        ]

        for idx in lo..<lineMeta.count {
            let meta = lineMeta[idx]
            if meta.charRange.location > visEnd { break }
            let glyphRange = lm.glyphRange(forCharacterRange: meta.charRange, actualCharacterRange: nil)
            if glyphRange.length == 0 { continue }
            let frag = lm.lineFragmentRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
            let y = frag.minY + inset.y - visibleRect.minY
            let h = frag.height

            let bg: NSColor? = switch meta.kind {
            case .added: NSColor.systemGreen.withAlphaComponent(0.11)
            case .removed: NSColor.systemRed.withAlphaComponent(0.12)
            case .file: NSColor.labelColor.withAlphaComponent(0.06)
            case .hunk, .context, .noText, .noNewline: nil
            }
            if let bg {
                bg.setFill()
                NSRect(x: 0, y: y, width: bounds.width, height: h).fill()
            }

            guard let number = meta.number else { continue }
            let label = String(number) as NSString
            let textSize = label.size(withAttributes: attrs)
            let drawY = y + (h - textSize.height) / 2
            label.draw(at: NSPoint(x: bounds.width - textSize.width - 8, y: drawY), withAttributes: attrs)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let tv = textView, let lm = tv.layoutManager, let onOpenLine else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let visibleRect = scrollView?.contentView.bounds ?? tv.visibleRect
        let inset = tv.textContainerOrigin
        let targetY = pt.y + visibleRect.minY - inset.y

        for meta in lineMeta {
            guard let line = meta.number else { continue }
            let glyphRange = lm.glyphRange(forCharacterRange: meta.charRange, actualCharacterRange: nil)
            if glyphRange.length == 0 { continue }
            let frag = lm.lineFragmentRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
            if targetY >= frag.minY && targetY <= frag.maxY {
                onOpenLine(meta.filePath, line)
                return
            }
        }
    }
}
