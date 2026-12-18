// swiftlint:disable switch_case_alignment
import SwiftUI

nonisolated struct StudyMarkdownNumberedItem: Equatable, Sendable {
    let number: String
    let text: String
}

nonisolated enum StudyMarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case bulletList([String])
    case numberedList([StudyMarkdownNumberedItem])
    case codeBlock(language: String?, code: String)
    case blockquote([String])
    case paragraph(String)
}

nonisolated enum StudyMarkdownParser {
    static func parse(_ source: String) -> [StudyMarkdownBlock] {
        let normalized = source
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var blocks: [StudyMarkdownBlock] = []
        var index = 0

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                index += 1
                continue
            }

            if let fence = parseCodeFenceStart(trimmed) {
                let (code, nextIndex) = consumeCodeBlock(lines: lines, startIndex: index + 1, marker: fence.marker)
                blocks.append(.codeBlock(language: fence.language, code: code))
                index = nextIndex
                continue
            }

            if let heading = parseHeading(trimmed) {
                blocks.append(.heading(level: heading.level, text: heading.text))
                index += 1
                continue
            }

            if parseBulletLine(line) != nil {
                let (items, nextIndex) = consumeBulletList(lines: lines, startIndex: index)
                blocks.append(.bulletList(items))
                index = nextIndex
                continue
            }

            if parseNumberedLine(line) != nil {
                let (items, nextIndex) = consumeNumberedList(lines: lines, startIndex: index)
                blocks.append(.numberedList(items))
                index = nextIndex
                continue
            }

            if parseBlockquoteLine(line) != nil {
                let (quoteLines, nextIndex) = consumeBlockquote(lines: lines, startIndex: index)
                blocks.append(.blockquote(quoteLines))
                index = nextIndex
                continue
            }

            let (paragraph, nextIndex) = consumeParagraph(lines: lines, startIndex: index)
            blocks.append(.paragraph(paragraph))
            index = nextIndex
        }

        return blocks
    }

    private static func parseCodeFenceStart(_ trimmed: String) -> (marker: String, language: String?)? {
        let marker: String
        if trimmed.hasPrefix("```") {
            marker = "```"
        } else if trimmed.hasPrefix("~~~") {
            marker = "~~~"
        } else {
            return nil
        }
        let info = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        return (marker, info.isEmpty ? nil : info)
    }

    private static func consumeCodeBlock(
        lines: [String],
        startIndex: Int,
        marker: String
    ) -> (code: String, nextIndex: Int) {
        var codeLines: [String] = []
        var idx = startIndex
        while idx < lines.count {
            if lines[idx].trimmingCharacters(in: .whitespaces).hasPrefix(marker) {
                idx += 1
                break
            }
            codeLines.append(lines[idx])
            idx += 1
        }
        return (codeLines.joined(separator: "\n"), idx)
    }

    private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        var hashes = 0
        for ch in trimmed {
            if ch == "#" {
                hashes += 1
            } else {
                break
            }
        }
        guard (1 ... 6).contains(hashes) else { return nil }
        let rest = trimmed.dropFirst(hashes)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        let title = String(rest).trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        return (min(hashes, 3), title)
    }

    private static func parseBulletLine(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        for prefix in ["- ", "* ", "+ "] where trimmed.hasPrefix(prefix) {
            let content = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            return content.isEmpty ? nil : content
        }
        return nil
    }

    private static func parseNumberedLine(_ line: String) -> StudyMarkdownNumberedItem? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        var digitEnd = trimmed.startIndex
        while digitEnd < trimmed.endIndex, trimmed[digitEnd].isNumber {
            digitEnd = trimmed.index(after: digitEnd)
        }
        guard digitEnd > trimmed.startIndex, digitEnd < trimmed.endIndex else { return nil }
        let sep = trimmed[digitEnd]
        guard sep == "." || sep == ")" else { return nil }
        let afterSep = trimmed.index(after: digitEnd)
        guard afterSep < trimmed.endIndex, trimmed[afterSep] == " " || trimmed[afterSep] == "\t" else { return nil }
        let number = String(trimmed[..<digitEnd])
        let content = String(trimmed[afterSep...]).trimmingCharacters(in: .whitespaces)
        guard !content.isEmpty else { return nil }
        return StudyMarkdownNumberedItem(number: number, text: content)
    }

    private static func parseBlockquoteLine(_ line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(">") else { return nil }
        return String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
    }

    private static func consumeBulletList(lines: [String], startIndex: Int) -> ([String], Int) {
        var items: [String] = []
        var idx = startIndex
        while idx < lines.count, let item = parseBulletLine(lines[idx]) {
            items.append(item)
            idx += 1
        }
        return (items, idx)
    }

    private static func consumeNumberedList(
        lines: [String],
        startIndex: Int
    ) -> ([StudyMarkdownNumberedItem], Int) {
        var items: [StudyMarkdownNumberedItem] = []
        var idx = startIndex
        while idx < lines.count, let item = parseNumberedLine(lines[idx]) {
            items.append(item)
            idx += 1
        }
        return (items, idx)
    }

    private static func consumeBlockquote(lines: [String], startIndex: Int) -> ([String], Int) {
        var result: [String] = []
        var idx = startIndex
        while idx < lines.count, let quote = parseBlockquoteLine(lines[idx]) {
            result.append(quote)
            idx += 1
        }
        return (result, idx)
    }

    private static func consumeParagraph(lines: [String], startIndex: Int) -> (String, Int) {
        var result: [String] = [lines[startIndex]]
        var idx = startIndex + 1
        while idx < lines.count {
            let line = lines[idx]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty
                || parseCodeFenceStart(trimmed) != nil
                || parseHeading(trimmed) != nil
                || parseBulletLine(line) != nil
                || parseNumberedLine(line) != nil
                || parseBlockquoteLine(line) != nil
            { // swiftlint:disable:this opening_brace
                break
            }
            result.append(line)
            idx += 1
        }
        return (result.joined(separator: "\n"), idx)
    }
}

struct StudyMarkdownBlockView: View {
    let source: String

    private var blocks: [StudyMarkdownBlock] {
        StudyMarkdownParser.parse(source)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                blockView(block)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func blockView(_ block: StudyMarkdownBlock) -> some View {
        switch block {
            case let .heading(level, text):
                inlineMarkdownText(text)
                    .font(headingFont(level))
                    .padding(.top, level == 1 ? 4 : 2)
            case let .bulletList(items):
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("•")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                            inlineMarkdownText(item)
                                .font(.subheadline)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            case let .numberedList(items):
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(item.number).")
                                .font(.subheadline.monospacedDigit().weight(.medium))
                                .foregroundStyle(.secondary)
                            inlineMarkdownText(item.text)
                                .font(.subheadline)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            case let .codeBlock(language, code):
                codeBlockView(language: language, code: code)
            case let .blockquote(lines):
                blockquoteView(lines: lines)
            case let .paragraph(text):
                inlineMarkdownText(text)
                    .font(.subheadline)
        }
    }

    private func codeBlockView(language: String?, code: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let language, !language.isEmpty {
                Text(language)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.caption.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private func blockquoteView(lines: [String]) -> some View {
        HStack(alignment: .top, spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(DesignTokens.accent.opacity(0.5))
                .frame(width: 3)
            inlineMarkdownText(lines.joined(separator: "\n"))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
    }

    private func headingFont(_ level: Int) -> Font {
        switch level {
            case 1: .headline
            case 2: .subheadline.weight(.bold)
            default: .subheadline.weight(.semibold)
        }
    }

    private func inlineMarkdownText(_ text: String) -> Text {
        if let attributed = try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return Text(attributed)
        }
        return Text(text)
    }
}

// swiftlint:enable switch_case_alignment
