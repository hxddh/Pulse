import AppKit
import Foundation
import PulseKit
import SwiftUI

// MARK: - Crisp Vector 3-Tier Lamp Renderer (Zero Bitmap Blur)

package enum LampRenderer {
    @MainActor
    package static func statusBarImage(for lamp: LampState, size: CGFloat = 15) -> NSImage {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let inset = rect.insetBy(dx: 2.0, dy: 2.0)
            switch lamp {
            case .needsYou:
                NSColor.systemRed.setFill()
                NSBezierPath(ovalIn: inset).fill()

            case .ready(_, let hasFailure):
                NSColor.systemBlue.setFill()
                NSBezierPath(ovalIn: inset).fill()
                NSColor.white.setStroke()
                if hasFailure {
                    // Crisp exclamation mark inside blue dot
                    let stem = NSBezierPath()
                    stem.lineWidth = 1.6
                    stem.lineCapStyle = .round
                    stem.move(to: NSPoint(x: rect.midX, y: rect.midY + 2.6))
                    stem.line(to: NSPoint(x: rect.midX, y: rect.midY - 0.5))
                    stem.stroke()
                    NSColor.white.setFill()
                    NSBezierPath(ovalIn: NSRect(x: rect.midX - 0.9, y: rect.midY - 3.3, width: 1.8, height: 1.8)).fill()
                } else {
                    // Crisp checkmark inside blue dot
                    let check = NSBezierPath()
                    check.lineWidth = 1.6
                    check.lineCapStyle = .round
                    check.lineJoinStyle = .round
                    check.move(to: NSPoint(x: rect.midX - 2.6, y: rect.midY - 0.1))
                    check.line(to: NSPoint(x: rect.midX - 0.6, y: rect.midY - 2.1))
                    check.line(to: NSPoint(x: rect.midX + 2.8, y: rect.midY + 2.1))
                    check.stroke()
                }

            case .active:
                NSColor.systemGreen.setStroke()
                let ring = NSBezierPath(ovalIn: inset.insetBy(dx: 0.9, dy: 0.9))
                ring.lineWidth = 1.9
                ring.stroke()

            case .quiet:
                NSColor.labelColor.setStroke()
                let ring = NSBezierPath(ovalIn: inset.insetBy(dx: 1.0, dy: 1.0))
                ring.lineWidth = 1.4
                ring.stroke()
            }
            return true
        }
        img.isTemplate = (lamp == .quiet)
        return img
    }
}

package struct StatusDotBadge: View {
    let status: SessionStatus

    package var body: some View {
        ZStack {
            switch status {
            case .waiting:
                Circle().fill(Color.red)
            case .ready(let outcome):
                Circle().fill(Color.blue)
                Image(systemName: outcome.failed ? "exclamationmark" : "checkmark")
                    .font(.system(size: 6, weight: .bold))
                    .foregroundStyle(.white)
            case .working:
                Circle()
                    .strokeBorder(Color.green, lineWidth: 1.8)
                    .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
            case .idle(.discovered):
                Circle()
                    .strokeBorder(Color.secondary.opacity(0.7), style: StrokeStyle(lineWidth: 1.2, dash: [2, 1.5]))
                    .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
            case .idle:
                Circle()
                    .strokeBorder(Color.secondary.opacity(0.8), lineWidth: 1.3)
                    .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
            }
        }
        .frame(width: 10, height: 10)
    }
}

// MARK: - Native Markdown Renderer (Headings, Lists, Code Blocks, Inline Markdown)

package struct MarkdownMessageView: View {
    let text: String
    let isError: Bool

    package var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(parseBlocks(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let level, let content):
                    Text(inlineAttributed(content))
                        .font(level <= 2 ? .system(size: 13.5, weight: .semibold) : .system(size: 12.5, weight: .semibold))
                        .foregroundStyle(isError ? Color.orange : Color.primary)
                        .textSelection(.enabled)

                case .codeBlock(let code):
                    ScrollView(.horizontal, showsIndicators: true) {
                        Text(code)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )

                case .bullet(let content):
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("•")
                            .foregroundStyle(.secondary)
                        Text(inlineAttributed(content))
                            .font(.system(size: 12.5))
                            .foregroundStyle(isError ? Color.orange : Color.primary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                case .paragraph(let content):
                    Text(inlineAttributed(content))
                        .font(.system(size: 12.5))
                        .foregroundStyle(isError ? Color.orange : Color.primary)
                        .lineSpacing(2.5)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private enum Block {
        case heading(Int, String)
        case codeBlock(String)
        case bullet(String)
        case paragraph(String)
    }

    private func parseBlocks(_ raw: String) -> [Block] {
        var blocks: [Block] = []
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

            if trimmed.hasPrefix("```") {
                flushParagraph()
                i += 1
                var codeLines: [String] = []
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                blocks.append(.codeBlock(codeLines.joined(separator: "\n")))
                i += 1
                continue
            }

            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            if trimmed.hasPrefix("#") {
                flushParagraph()
                let hashes = trimmed.prefix { $0 == "#" }.count
                let rest = trimmed.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty {
                    blocks.append(.heading(min(hashes, 3), rest))
                }
                i += 1
                continue
            }

            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                flushParagraph()
                blocks.append(.bullet(String(trimmed.dropFirst(2))))
                i += 1
                continue
            }

            paragraphBuffer.append(line)
            i += 1
        }
        flushParagraph()
        return blocks
    }

    private func inlineAttributed(_ raw: String) -> AttributedString {
        (try? AttributedString(markdown: raw, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(raw)
    }
}

// MARK: - Native NSTextView Unified Diff Viewer (Dual Line Numbers, Hunk Navigation & 60fps Scroll)

package struct NativeDiffView: NSViewRepresentable {
    let patch: String
    let selectedFile: String?
    let hunkNonce: Int
    let hunkDelta: Int

    package init(patch: String, selectedFile: String?, hunkNonce: Int = 0, hunkDelta: Int = 0) {
        self.patch = patch
        self.selectedFile = selectedFile
        self.hunkNonce = hunkNonce
        self.hunkDelta = hunkDelta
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
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isHorizontallyResizable = true
        textView.isVerticallyResizable = true
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

        scrollView.documentView = textView
        return scrollView
    }

    package func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        let coord = context.coordinator

        if coord.lastPatch != patch || coord.lastFile != selectedFile {
            coord.lastPatch = patch
            coord.lastFile = selectedFile
            let filtered = filterPatch(patch, file: selectedFile)
            let (attributed, hunks) = Self.colorizeWithLineNumbers(diff: filtered)
            coord.hunkRanges = hunks
            coord.currentHunkIndex = -1
            textView.textStorage?.setAttributedString(attributed)
            textView.scrollToBeginningOfDocument(nil)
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
                textView.scrollRangeToVisible(targetRange)
                textView.showFindIndicator(for: targetRange)
            }
        }
    }

    private func filterPatch(_ full: String, file: String?) -> String {
        guard let file, !file.isEmpty else { return full }
        let sections = full.components(separatedBy: "\ndiff --git ")
        var matched: [String] = []
        for (idx, sec) in sections.enumerated() {
            let chunk = idx == 0 ? sec : "diff --git " + sec
            if chunk.contains(" b/\(file)\n") || chunk.contains(" a/\(file) ") || chunk.contains("+++ b/\(file)") {
                matched.append(chunk)
            }
        }
        return matched.isEmpty ? full : matched.joined(separator: "\n")
    }

    private static func colorizeWithLineNumbers(diff: String) -> (NSAttributedString, [NSRange]) {
        let font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        let boldFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold)
        let gutterFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        let result = NSMutableAttributedString()
        var hunks: [NSRange] = []

        let addBg = NSColor.systemGreen.withAlphaComponent(0.14)
        let delBg = NSColor.systemRed.withAlphaComponent(0.14)
        let hunkBg = NSColor.systemBlue.withAlphaComponent(0.10)
        let gutterColor = NSColor.tertiaryLabelColor

        var oldLine = 0
        var newLine = 0
        var inHunk = false

        let lines = diff.split(separator: "\n", omittingEmptySubsequences: false)
        for (idx, rawLine) in lines.enumerated() {
            let text = String(rawLine)
            let newline = idx + 1 < lines.count ? "\n" : ""

            if text.hasPrefix("diff --git ") || text.hasPrefix("+++ ") || text.hasPrefix("--- ") || text.hasPrefix("index ") || text.hasPrefix("new file") || text.hasPrefix("deleted file") {
                inHunk = false
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: boldFont,
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
                result.append(NSAttributedString(string: text + newline, attributes: attrs))
                continue
            }

            if text.hasPrefix("@@") {
                if let (o, n) = parseHunkHeader(text) {
                    oldLine = o
                    newLine = n
                    inHunk = true
                }
                let startLoc = result.length
                let full = "          │ " + text + newline
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: NSColor.systemBlue,
                    .backgroundColor: hunkBg,
                ]
                result.append(NSAttributedString(string: full, attributes: attrs))
                hunks.append(NSRange(location: startLoc, length: (full as NSString).length))
                continue
            }

            if inHunk {
                let gutter: String
                var codeAttrs: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: NSColor.labelColor,
                ]
                var bgColor: NSColor?

                if text.hasPrefix("+") {
                    gutter = String(format: "     %4d │ ", newLine)
                    newLine += 1
                    codeAttrs[.foregroundColor] = NSColor.systemGreen
                    bgColor = addBg
                } else if text.hasPrefix("-") {
                    gutter = String(format: "%4d      │ ", oldLine)
                    oldLine += 1
                    codeAttrs[.foregroundColor] = NSColor.systemRed
                    bgColor = delBg
                } else if text.hasPrefix("\\") {
                    gutter = "          │ "
                    codeAttrs[.foregroundColor] = NSColor.tertiaryLabelColor
                } else {
                    gutter = String(format: "%4d %4d │ ", oldLine, newLine)
                    oldLine += 1
                    newLine += 1
                }

                var gutterAttrs: [NSAttributedString.Key: Any] = [
                    .font: gutterFont,
                    .foregroundColor: gutterColor,
                ]
                if let bgColor {
                    gutterAttrs[.backgroundColor] = bgColor
                    codeAttrs[.backgroundColor] = bgColor
                }
                result.append(NSAttributedString(string: gutter, attributes: gutterAttrs))
                result.append(NSAttributedString(string: text + newline, attributes: codeAttrs))
            } else {
                result.append(NSAttributedString(string: text + newline, attributes: [
                    .font: font,
                    .foregroundColor: NSColor.labelColor,
                ]))
            }
        }
        return (result, hunks)
    }

    private static func parseHunkHeader(_ header: String) -> (Int, Int)? {
        // Parses `@@ -oldStart[,oldCount] +newStart[,newCount] @@`
        let pattern = #"@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: header, range: NSRange(header.startIndex..<header.endIndex, in: header)),
              let oldRange = Range(match.range(at: 1), in: header),
              let newRange = Range(match.range(at: 2), in: header),
              let oldVal = Int(header[oldRange]),
              let newVal = Int(header[newRange])
        else { return nil }
        return (oldVal, newVal)
    }
}
