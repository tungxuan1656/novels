import SwiftUI

struct ReaderChapterContentView: View {
    let viewModel: ReaderViewModel
    let settingsStore: SettingsStore
    let theme: ReadingTheme
    let onSelectParagraph: (BilingualParagraph) -> Void

    var body: some View {
        if viewModel.aiMode != .none {
            aiSection
        } else if (viewModel.chapterTitle?.isEmpty ?? true) && viewModel.chapterBody.isEmpty {
            Text(viewModel.errorMessage ?? "Không tìm thấy chương").foregroundStyle(theme.textMuted)
        } else {
            rawContent
        }
    }

    private var aiSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing12) {
            if let paragraphs = viewModel.currentBilingualParagraphs {
                titleView
                BilingualReaderBody(
                    paragraphs: paragraphs, typography: settingsStore.typography, theme: theme,
                    englishPrimary: settingsStore.bilingualEnglishPrimary,
                    hideOption: settingsStore.bilingualHideOption,
                    onSelect: onSelectParagraph
                )
            } else if let processed = viewModel.currentProcessedContent, !processed.isEmpty {
                titleView
                ReaderTextBody(text: processed, typography: settingsStore.typography, theme: theme)
                    .accessibilityIdentifier("aiContent")
            } else if (viewModel.chapterTitle?.isEmpty ?? true) && viewModel.chapterBody.isEmpty {
                Text(viewModel.errorMessage ?? "Không tìm thấy chương").foregroundStyle(theme.textMuted)
            } else {
                rawContent
            }
        }
    }

    private var rawContent: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing12) {
            titleView
            if !viewModel.chapterBody.isEmpty {
                ReaderTextBody(text: viewModel.chapterBody, typography: settingsStore.typography, theme: theme)
            }
        }
    }

    private var titleView: some View {
        ReaderChapterTitleView(title: viewModel.chapterTitle, typography: settingsStore.typography, theme: theme)
    }
}

struct ReaderChapterTitleView: View {
    let title: String?
    let typography: TypographySetting
    let theme: ReadingTheme

    var body: some View {
        if let title, !title.isEmpty {
            Text(title)
                .font(ReaderFontMapper.font(
                    name: typography.font,
                    size: CGFloat(typography.fontSize) + 8,
                    weight: .bold
                ))
                .foregroundStyle(theme.textPrimary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 32)
        }
    }
}

struct ReaderTextBody: View {
    let text: String
    let typography: TypographySetting
    let theme: ReadingTheme

    var body: some View {
        let font = ReaderFontMapper.font(name: typography.font, size: typography.fontSize)
        let chunks = ReaderBodySplitter.split(text)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(chunks.enumerated()), id: \.offset) { entry in
                Text(verbatim: entry.element)
                    .font(font)
                    .foregroundStyle(theme.textPrimary)
                    .lineSpacing(typography.lineHeight)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, typography.fontSize + typography.lineHeight)
                    .id(entry.offset)
            }
        }
        .scrollTargetLayout()
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
