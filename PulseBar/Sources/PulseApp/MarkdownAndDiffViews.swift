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
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { idx, block in
                switch block {
                case .heading(let level, let content):
                    Text(inlineAttributed(content))
                        .font(level == 1 ? Font.title3.weight(.semibold) : Font.headline)
                        .accessibilityAddTraits(.isHeader)
                        .textSelection(.enabled)
                        .padding(.top, idx == 0 ? 0 : 8)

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
                        .padding(.horizontal, 14)
                        .padding(.top, 9)
                        .padding(.bottom, 6)
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(SyntaxHighlighter.highlight(code, language: lang))
                                .font(.callout.monospaced())
                                .textSelection(.enabled)
                                .lineSpacing(3)
                                .padding(.horizontal, 14)
                                .padding(.bottom, 13)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .card()

                case .table(let headers, let rows):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                            GridRow {
                                ForEach(Array(headers.enumerated()), id: \.offset) { _, cell in
                                    tableCell(cell)
                                        .fontWeight(.semibold)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                                Divider()
                                    .gridCellUnsizedAxes(.horizontal)
                                GridRow {
                                    ForEach(0..<headers.count, id: \.self) { tableCell($0 < row.count ? row[$0] : "") }
                                }
                            }
                        }
                        .card()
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
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(marker)
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 14, alignment: .trailing)
                        Text(inlineAttributed(content))
                            .font(.body)
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(min(indent, 3) * 20))
                    .padding(.top, followsItem(blocks, idx) ? -5 : 0)

                case .divider:
                    Divider().opacity(0.45).padding(.vertical, 2)

                case .paragraph(let content):
                    Text(inlineAttributed(content))
                        .font(.body)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// As wide as its column.
    private func tableCell(_ text: String) -> some View {
        Text(inlineAttributed(text))
            .font(.callout)
            .textSelection(.enabled)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minWidth: 90, maxWidth: .infinity, alignment: .leading)
    }

    /// Items of one list stand closer together than paragraphs do.
    private func followsItem(_ blocks: [MarkdownBlock], _ index: Int) -> Bool {
        if index > 0, case .bullet = blocks[index - 1] { return true }
        return false
    }

    private func inlineAttributed(_ raw: String) -> AttributedString {
        guard var text = try? AttributedString(markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else { return AttributedString(raw) }
        // Monospaced letters look a size larger than the words around them.
        let code = text.runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }.map(\.range)
        for range in code { text[range].font = Font.callout.monospaced() }
        return text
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

    private static let slashCommentLanguages: Set<String> = [
        "swift", "c", "cpp", "c++", "cc", "cxx", "h", "hpp", "m", "mm", "objc", "objective-c",
        "rs", "rust", "js", "javascript", "ts", "typescript", "jsx", "tsx", "go", "java",
        "kt", "kotlin", "cs", "csharp", "css", "scss", "less", "dart", "zig",
    ]

    private static func isHashComment(_ trimmed: String, language: String) -> Bool {
        guard trimmed.hasPrefix("#") else { return false }
        let lang = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if slashCommentLanguages.contains(lang) { return false }
        if lang.isEmpty {
            let directives = [
                "#if", "#else", "#elseif", "#endif", "#expect", "#require", "#warning", "#error",
                "#include", "#define", "#ifdef", "#ifndef", "#pragma", "#import", "#available",
                "#unavailable", "#sourceLocation", "#selector", "#keyPath", "#[", "#!",
            ]
            if directives.contains(where: { trimmed.hasPrefix($0) }) { return false }
        }
        return true
    }

    static func highlight(_ code: String, language: String) -> AttributedString {
        var result = AttributedString(code)
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
        var offset = code.startIndex

        for lineSub in lines {
            let line = String(lineSub)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let lineEnd = code.index(offset, offsetBy: line.count)
            if trimmed.hasPrefix("//") || isHashComment(trimmed, language: language) || trimmed.hasPrefix("-- ") {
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
    let onHunkCount: (@MainActor (Int) -> Void)?
    let onOpenLine: (@MainActor (String, Int) -> Void)?

    package init(
        patch: String,
        selectedFile: String?,
        hunkNonce: Int = 0,
        hunkDelta: Int = 0,
        onHunkCount: (@MainActor (Int) -> Void)? = nil,
        onOpenLine: (@MainActor (String, Int) -> Void)? = nil
    ) {
        self.patch = patch
        self.selectedFile = selectedFile
        self.hunkNonce = hunkNonce
        self.hunkDelta = hunkDelta
        self.onHunkCount = onHunkCount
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
        let coordinator = Coordinator()
        // A jump made in another turn's code is not one to make here: this one opens at its start.
        coordinator.lastHunkNonce = hunkNonce
        return coordinator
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
        textView.textContainerInset = NSSize(width: 6, height: 0)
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

    /// Whatever room there is: the code scrolls, and asks for no width of its own.
    package func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 320, height: 240))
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
            if let onHunkCount { Task { @MainActor in onHunkCount(total) } }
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
        /// Rows of one height, the letters in the middle of theirs.
        func row(_ height: CGFloat, _ font: NSFont, _ color: NSColor) -> [NSAttributedString.Key: Any] {
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = height
            style.maximumLineHeight = height
            let natural = font.ascender - font.descender + font.leading
            return [.font: font, .foregroundColor: color, .paragraphStyle: style, .baselineOffset: ((height - natural) / 2).rounded(.down)]
        }
        let code = row(18, font, .labelColor)
        let quiet = row(24, font, .tertiaryLabelColor)
        let lines = DiffLine.lines(of: diff)
        let result = NSMutableAttributedString()
        var metas: [DiffLineMeta] = []
        var hunks: [NSRange] = []
        metas.reserveCapacity(lines.count)
        result.beginEditing()
        var opensHunk = false
        for (index, line) in lines.enumerated() {
            // Nothing was left out above a file's first line, so no mark says so.
            if line.kind == .hunk, line.text.isEmpty, index + 1 < lines.count, lines[index + 1].number == 1 {
                opensHunk = true
                continue
            }
            let attributes: [NSAttributedString.Key: Any]
            let text: String
            switch line.kind {
            case .file:
                text = line.text
                attributes = row(30, title, .labelColor)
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
            // The mark stands apart from the code; copying strips the column-0 diff marker.
            if [.added, .removed, .context].contains(line.kind), result.length > start {
                result.addAttribute(.kern, value: 6, range: NSRange(location: start, length: 1))
            }
            if line.kind == .added || line.kind == .removed {
                let color: NSColor = line.kind == .added ? .systemGreen : .systemRed
                result.addAttribute(.foregroundColor, value: color, range: NSRange(location: start, length: 1))
            }
            let range = NSRange(location: start, length: result.length - start)
            if line.kind == .hunk || opensHunk { hunks.append(range) }
            opensHunk = false
            metas.append(DiffLineMeta(charRange: range, kind: line.kind, number: line.number, filePath: line.path))
            // A line and the one that took its place: the part that differs stands out.
            if line.kind == .added, index > 0, lines[index - 1].kind == .removed, index < 2 || lines[index - 2].kind != .removed,
               let before = metas.dropLast().last,
               let (removed, added) = computeChangedSpan(old: lines[index - 1].text, new: line.text)
            {
                result.addAttribute(.backgroundColor, value: NSColor.systemRed.withAlphaComponent(0.28),
                                    range: NSRange(location: before.charRange.location + removed.location, length: removed.length))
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

/// Custom `NSTextView` that paints full-width row highlight backgrounds cleanly and copies code without column-0 diff markers.
@MainActor
private final class DiffTextView: NSTextView {
    var lineMeta: [NativeDiffView.DiffLineMeta] = []

    override func copy(_ sender: Any?) {
        let full = string as NSString
        let ranges = selectedRanges.map(\.rangeValue).filter { $0.length > 0 && NSMaxRange($0) <= full.length }
        guard !ranges.isEmpty, !lineMeta.isEmpty else {
            super.copy(sender)
            return
        }
        let cleaned = ranges.map { Self.cleanSelection(in: full, range: $0, lineMeta: lineMeta) }.joined(separator: "\n")
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(cleaned, forType: .string)
    }

    private static func cleanSelection(in full: NSString, range: NSRange, lineMeta: [NativeDiffView.DiffLineMeta]) -> String {
        var lo = 0
        var hi = lineMeta.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if NSMaxRange(lineMeta[mid].charRange) <= range.location {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        var out = ""
        let selEnd = NSMaxRange(range)
        for idx in lo..<lineMeta.count {
            let meta = lineMeta[idx]
            if meta.charRange.location >= selEnd { break }
            var inter = NSIntersectionRange(range, meta.charRange)
            guard inter.length > 0 else { continue }
            if [.added, .removed, .context].contains(meta.kind), inter.location == meta.charRange.location {
                inter.location += 1
                inter.length -= 1
            }
            if inter.length > 0 {
                out += full.substring(with: inter)
            }
        }
        return out
    }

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
            case .file: fillColor = NSColor.quaternarySystemFill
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
        self.ruleThickness = 42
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
            case .file: NSColor.quaternarySystemFill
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
        guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer, !lineMeta.isEmpty, let onOpenLine else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let visibleRect = scrollView?.contentView.bounds ?? tv.visibleRect
        let inset = tv.textContainerOrigin
        let targetY = pt.y + visibleRect.minY - inset.y

        let glyphIdx = lm.glyphIndex(for: NSPoint(x: 0, y: max(0, targetY)), in: tc)
        guard glyphIdx < lm.numberOfGlyphs else { return }
        let charIdx = lm.characterIndexForGlyph(at: glyphIdx)
        var lo = 0
        var hi = lineMeta.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if NSMaxRange(lineMeta[mid].charRange) <= charIdx {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        let meta = lineMeta[lo]
        let glyphRange = lm.glyphRange(forCharacterRange: meta.charRange, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { return }
        let frag = lm.lineFragmentRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
        guard targetY >= frag.minY && targetY <= frag.maxY else { return }

        if meta.kind == .removed {
            // A removed line no longer exists in the working file: open the nearest surviving line in the same file.
            let liveLine = nearestLiveLine(around: lo, filePath: meta.filePath) ?? meta.number
            if let liveLine { onOpenLine(meta.filePath, liveLine) }
        } else if let line = meta.number {
            onOpenLine(meta.filePath, line)
        }
    }

    private func nearestLiveLine(around index: Int, filePath: String) -> Int? {
        for delta in 1..<lineMeta.count {
            let fwd = index + delta
            if fwd < lineMeta.count, lineMeta[fwd].filePath == filePath,
               lineMeta[fwd].kind == .added || lineMeta[fwd].kind == .context,
               let num = lineMeta[fwd].number
            {
                return num
            }
            let bwd = index - delta
            if bwd >= 0, lineMeta[bwd].filePath == filePath,
               lineMeta[bwd].kind == .added || lineMeta[bwd].kind == .context,
               let num = lineMeta[bwd].number
            {
                return num
            }
        }
        return nil
    }
}
