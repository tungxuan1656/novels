import SwiftUI

extension EPUBReaderView {
    func headerBar(width: CGFloat) -> some View {
        #if os(iOS)
        let usesOverflow = width < 370
        #else
        let usesOverflow = width < 290
        #endif
        return VStack(spacing: 0) {
            HStack {
                Text("【\(viewModel.displayChapterCounter)】 \(viewModel.currentChapterTitle)")
                    .font(DesignTokens.Typography.caption2)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                    .accessibilityIdentifier("epubChapterText")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 2)
            .background(theme.headerBackground)

            HStack(spacing: ReaderHeaderLayout.spacing) {
                ReaderIconButton(symbol: "chevron.left", theme: theme, iconSize: 13) {
                    exitReader()
                }
                .keyboardShortcut(isActive ? KeyboardShortcut("[") : nil)
                .accessibilityIdentifier("epubBackButton")
                .accessibilityLabel(String(localized: "reader.backToLibrary", defaultValue: "Quay lại Thư viện"))

                Spacer(minLength: 0)

                headerActions(usesOverflow: usesOverflow)
            }
            .padding(.horizontal, ReaderHeaderLayout.sidePadding)
        }
    }

    private func headerActions(usesOverflow: Bool) -> some View {
        HStack(spacing: ReaderHeaderLayout.actionSpacing) {
            HStack(spacing: ReaderHeaderLayout.pairSpacing) {
                if !usesOverflow {
                    annotationsHeaderButton
                }
                ReaderPillButton(symbol: "magnifyingglass", theme: theme, glyphShift: usesOverflow ? 6 : -6) {
                    showSearch = true
                }
                .disabled(viewModel.book == nil)
                .keyboardShortcut(isActive ? KeyboardShortcut("f", modifiers: .command) : nil)
                .accessibilityIdentifier("epubSearchButton")
                .accessibilityLabel(String(localized: "reader.search", defaultValue: "Tìm kiếm"))
                if usesOverflow {
                    readAloudHeaderButton
                }
            }
            .readerHeaderPill(theme: theme)

            if usesOverflow {
                headerOverflowMenu
            } else {
                HStack(spacing: ReaderHeaderLayout.pairSpacing) {
                    ReaderPillButton(symbol: "textformat.size", theme: theme, glyphShift: 6) { showSheet = true }
                        .disabled(viewModel.book == nil)
                        .accessibilityIdentifier("epubTypographyButton")
                        .accessibilityLabel(String(
                            localized: "reader.appearance",
                            defaultValue: "Cài đặt phông chữ"
                        ))
                    readAloudHeaderButton
                }
                .readerHeaderPill(theme: theme)
            }

            HStack(spacing: ReaderHeaderLayout.pairSpacing) {
                ReaderPillButton(symbol: "chevron.left", theme: theme, isNavigation: true, glyphShift: 6) {
                    viewModel.goPrev()
                }
                .disabled(!viewModel.canGoPrev)
                .accessibilityIdentifier("epubPrevButton")
                .accessibilityLabel(String(localized: "reader.previousChapter", defaultValue: "Chương trước"))

                ReaderPillButton(symbol: "chevron.right", theme: theme, isNavigation: true, glyphShift: -6) {
                    viewModel.goNext()
                }
                .disabled(!viewModel.canGoNext)
                .accessibilityIdentifier("epubNextButton")
                .accessibilityLabel(String(localized: "reader.nextChapter", defaultValue: "Chương sau"))
            }
            .readerHeaderPill(theme: theme)

            ReaderIconButton(symbol: "list.bullet", theme: theme) {
                openContents()
            }
            .disabled(viewModel.book == nil)
            .accessibilityIdentifier("epubTocButton")
            .accessibilityLabel(String(localized: "reader.contents", defaultValue: "Mục lục"))
        }
    }

    private var annotationsHeaderButton: some View {
        ReaderPillButton(symbol: "note.text", theme: theme, glyphShift: 6, action: openAnnotationsFromHeader)
            .disabled(viewModel.book == nil)
            .accessibilityIdentifier("epubAnnotationsButton")
            .accessibilityLabel(String(localized: "annotations.title", defaultValue: "Ghi chú & Đánh dấu"))
    }

    private var readAloudHeaderButton: some View {
        ReaderPillButton(symbol: "speaker.wave.2", theme: theme, glyphShift: -6) {
            readAloudSource = viewModel.readAloudSource()
        }
        .disabled(!viewModel.canReadAloud)
        .accessibilityIdentifier("epubReadAloudButton")
        .accessibilityLabel(String(localized: "readAloud.title", defaultValue: "Đọc thành tiếng"))
    }

    private var headerOverflowMenu: some View {
        Menu {
            Button(action: openAnnotationsFromHeader) {
                Label(
                    String(localized: "annotations.title", defaultValue: "Ghi chú & Đánh dấu"),
                    systemImage: "note.text"
                )
            }
            Button { showSheet = true } label: {
                Label(
                    String(localized: "reader.appearance", defaultValue: "Cài đặt phông chữ"),
                    systemImage: "textformat.size"
                )
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(theme.iconTint.opacity(viewModel.book == nil ? theme.disabledIconOpacity : 1))
                .frame(width: 28, height: 28)
                .background(theme.chipBackground, in: Circle())
            #if os(iOS)
                .a11yHitTarget()
            #endif
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        #endif
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(viewModel.book == nil)
        .accessibilityLabel(String(localized: "readAloud.readerOptions", defaultValue: "Tùy chọn đọc sách"))
    }

    private func openAnnotationsFromHeader() {
        loadAnnotationsIfReady()
        showAnnotations = true
    }
}
