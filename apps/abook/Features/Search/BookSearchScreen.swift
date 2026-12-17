import SwiftUI

struct BookSearchScreen: View {
    @Bindable var session: BookSearchSession
    let source: BookSearchSource?
    let bookTitle: String
    let theme: ReadingTheme
    var showsRawSourceNote = false
    let onSelect: (BookSearchMatch) -> Void
    let onDismiss: () -> Void

    @FocusState private var isSearchFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchControls
                Divider()
                resultsBody
            }
            .background(DesignTokens.backgroundWhite)
            .navigationTitle(String(localized: "search.title", defaultValue: "Tìm kiếm"))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button(role: .close) {
                            session.cancelActiveSearch()
                            onDismiss()
                        }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("searchCloseButton")
                    }
                }
        }
        .preferredColorScheme(theme.preferredColorScheme)
        #if os(iOS)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        #else
            .frame(minWidth: 540, idealWidth: 620, minHeight: 520, idealHeight: 640)
        #endif
            .onAppear {
                if session.matches.isEmpty {
                    isSearchFocused = true
                }
                session.resumeIfNeededOnAppear(source: source)
            }
            .onChange(of: session.query) { _, _ in
                session.onInputChanged(source: source)
            }
            .onChange(of: session.ignoreDiacritics) { _, _ in
                if session.trimmedQuery.isEmpty {
                    session.onInputChanged(source: source)
                } else {
                    session.submitImmediately(source: source)
                }
            }
    }
}

private extension BookSearchScreen {
    var searchControls: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing8) {
            HStack(spacing: DesignTokens.spacing8) {
                HStack(spacing: DesignTokens.spacing8) {
                    Image(systemName: "magnifyingglass")
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.muted)
                        .accessibilityHidden(true)

                    TextField(
                        String(localized: "search.placeholder", defaultValue: "Tìm trong sách..."),
                        text: $session.query
                    )
                    .textFieldStyle(.plain)
                    .foregroundStyle(DesignTokens.text)
                    .submitLabel(.search)
                    .focused($isSearchFocused)
                    .onSubmit {
                        session.submitImmediately(source: source)
                    }
                    .accessibilityIdentifier("bookSearchField")

                    if !session.query.isEmpty {
                        Button {
                            session.clearQuery()
                            isSearchFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(DesignTokens.muted)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "search.clearQuery", defaultValue: "Xóa từ khóa"))
                        .accessibilityIdentifier("bookSearchClearButton")
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(DesignTokens.surface, in: Capsule())
                .overlay(Capsule().strokeBorder(DesignTokens.border, lineWidth: 0.5))

                diacriticsButton
            }

            if session.phase != .idle {
                HStack(spacing: DesignTokens.spacing8) {
                    Spacer(minLength: 0)
                    statusSummary
                }
            }

            if case let .scanning(scanned, total) = session.phase, total > 0 {
                ProgressView(value: Double(min(scanned, total)), total: Double(total))
                    .tint(theme.accentColor)
                    .accessibilityLabel(String(localized: "search.progress", defaultValue: "Tiến trình tìm kiếm"))
            }

            if showsRawSourceNote {
                Text(
                    String(
                        localized: "search.rawSourceNote",
                        defaultValue: "Tìm trên bản gốc. Chọn kết quả sẽ tạm chuyển sang Bản gốc."
                    )
                )
                .font(.caption)
                .foregroundStyle(DesignTokens.muted)
            }
        }
        .padding(.horizontal, DesignTokens.spacing16)
        .padding(.vertical, DesignTokens.spacing12)
        .background(DesignTokens.backgroundWhite)
    }

    var diacriticsButton: some View {
        let matchDiacritics = !session.ignoreDiacritics
        return Button {
            session.ignoreDiacritics.toggle()
        } label: {
            Text("ăá")
                .font(.body.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .foregroundStyle(matchDiacritics ? theme.accentColor : DesignTokens.muted)
                .background(
                    matchDiacritics ? theme.accentColor.opacity(0.1) : DesignTokens.surface,
                    in: Capsule()
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            matchDiacritics ? theme.accentColor : DesignTokens.border,
                            lineWidth: matchDiacritics ? 1 : 0.5
                        )
                )
        }
        .buttonStyle(.plain)
        .help(
            matchDiacritics
                ? String(
                    localized: "search.diacritics.helpOn",
                    defaultValue: "Đang tìm có dấu — nhấn để tìm không dấu"
                )
                : String(
                    localized: "search.diacritics.helpOff",
                    defaultValue: "Đang tìm không dấu — nhấn để tìm có dấu"
                )
        )
        .accessibilityLabel(String(localized: "search.diacritics.label", defaultValue: "Tìm có dấu"))
        .accessibilityValue(
            matchDiacritics
                ? String(localized: "common.enabled", defaultValue: "Đang bật")
                : String(localized: "common.disabled", defaultValue: "Đang tắt")
        )
        .accessibilityIdentifier("bookSearchIgnoreDiacriticsToggle")
    }

    @ViewBuilder
    var statusSummary: some View {
        // swiftlint:disable switch_case_alignment
        switch session.phase {
            case .idle:
                EmptyView()
            case let .scanning(scanned, total):
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    if total > 0 {
                        Text(
                            session.matches.isEmpty
                                ? String(
                                    localized: "search.scanningProgress",
                                    defaultValue: "Đang tìm \(scanned)/\(total)"
                                )
                                : String(
                                    localized: "search.scanningMatches",
                                    defaultValue: "\(session.matches.count) kết quả · \(scanned)/\(total)"
                                )
                        )
                        .font(.caption)
                        .foregroundStyle(DesignTokens.muted)
                    } else {
                        Text(String(localized: "search.scanning", defaultValue: "Đang tìm..."))
                            .font(.caption)
                            .foregroundStyle(DesignTokens.muted)
                    }
                }
                .accessibilityIdentifier("bookSearchProgressLabel")
            case let .finished(_, _, reachedLimit):
                Text(finishedSummaryText(reachedLimit: reachedLimit))
                    .font(.caption)
                    .foregroundStyle(DesignTokens.muted)
                    .accessibilityIdentifier("bookSearchCountLabel")
            case let .interrupted(scanned, total):
                HStack(spacing: DesignTokens.spacing8) {
                    Text(
                        String(
                            localized: "search.interruptedSummary",
                            defaultValue: "\(session.matches.count) kết quả (tạm dừng \(scanned)/\(total))"
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(DesignTokens.muted)
                    .accessibilityIdentifier("bookSearchCountLabel")
                    Button(String(localized: "search.resumeFull", defaultValue: "Tìm đầy đủ")) {
                        session.submitImmediately(source: source)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.accentColor)
                    .buttonStyle(.plain)
                }
        }
        // swiftlint:enable switch_case_alignment
    }

    func finishedSummaryText(reachedLimit: Bool) -> String {
        let base = reachedLimit
            ? String(
                localized: "search.limitReached",
                defaultValue: "Đã đạt giới hạn \(BookSearchService.defaultMaxResults) kết quả"
            )
            : String(
                localized: "search.resultCount",
                defaultValue: "\(session.matches.count) kết quả"
            )
        guard session.ignoreDiacritics else { return base }
        return String(localized: "search.resultCountNoDiacritics", defaultValue: "\(base) · Không dấu")
    }

    @ViewBuilder
    var resultsBody: some View {
        // swiftlint:disable switch_case_alignment
        switch session.phase {
            case .idle:
                emptyPromptView
            case .scanning where session.matches.isEmpty:
                VStack(spacing: DesignTokens.spacing12) {
                    Spacer()
                    ProgressView()
                    Text(
                        String(
                            localized: "search.scanningBook",
                            defaultValue: "Đang quét “\(bookTitle)”..."
                        )
                    )
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.muted)
                    .multilineTextAlignment(.center)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, DesignTokens.spacing24)
            case .finished where session.matches.isEmpty, .interrupted where session.matches.isEmpty:
                noMatchesView
            default:
                matchesList
        }
        // swiftlint:enable switch_case_alignment
    }

    var emptyPromptView: some View {
        VStack(spacing: DesignTokens.spacing8) {
            Spacer()
            Image(systemName: "magnifyingglass")
                .font(.title2)
                .foregroundStyle(DesignTokens.muted)
                .accessibilityHidden(true)
            Text(
                session.trimmedQuery.count == 1
                    ? String(
                        localized: "search.prompt.short",
                        defaultValue: "Nhấn Tìm trên bàn phím hoặc nhập thêm ký tự"
                    )
                    : String(
                        localized: "search.prompt.empty",
                        defaultValue: "Nhập từ khóa để tìm trong toàn bộ sách"
                    )
            )
            .font(.subheadline)
            .foregroundStyle(DesignTokens.muted)
            .multilineTextAlignment(.center)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, DesignTokens.spacing24)
    }

    var noMatchesView: some View {
        VStack(spacing: DesignTokens.spacing8) {
            Spacer()
            if !session.hasExtractableText {
                Text(
                    String(
                        localized: "search.noExtractableText.title",
                        defaultValue: "Tệp PDF này không có lớp văn bản để tìm kiếm"
                    )
                )
                .font(.subheadline.weight(.medium))
                .foregroundStyle(DesignTokens.text)
                .multilineTextAlignment(.center)
                Text(
                    String(
                        localized: "search.noExtractableText.hint",
                        defaultValue: "Sách dạng ảnh scan chưa hỗ trợ nhận diện chữ (OCR)."
                    )
                )
                .font(.caption)
                .foregroundStyle(DesignTokens.muted)
                .multilineTextAlignment(.center)
            } else {
                Text(
                    String(
                        localized: "search.noMatches",
                        defaultValue: "Không tìm thấy “\(session.trimmedQuery)”"
                    )
                )
                .font(.subheadline.weight(.medium))
                .foregroundStyle(DesignTokens.text)
                .multilineTextAlignment(.center)
                if !session.ignoreDiacritics {
                    Text(
                        String(
                            localized: "search.noMatchesHint",
                            defaultValue: "Thử tắt “ăá” để tìm không dấu hoặc kiểm tra lại từ khóa."
                        )
                    )
                    .font(.caption)
                    .foregroundStyle(DesignTokens.muted)
                    .multilineTextAlignment(.center)
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, DesignTokens.spacing24)
    }

    var matchesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(session.matches) { match in
                        BookSearchMatchRow(
                            match: match,
                            isSelected: session.selectedMatchID == match.id,
                            accentColor: theme.accentColor,
                            onSelect: {
                                isSearchFocused = false
                                session.selectedMatchID = match.id
                                session.cancelActiveSearch()
                                onSelect(match)
                            }
                        )
                        .id(match.id)
                    }
                    if session.reachedResultLimit {
                        Text(
                            String(
                                localized: "search.limitReachedFooter",
                                defaultValue: "Đã đạt giới hạn \(BookSearchService.defaultMaxResults) kết quả. Hãy nhập từ khóa cụ thể hơn."
                            )
                        )
                        .font(.caption)
                        .foregroundStyle(DesignTokens.muted)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.horizontal, DesignTokens.spacing16)
                        .padding(.vertical, DesignTokens.spacing16)
                    }
                }
            }
            .onAppear {
                if let selectedID = session.selectedMatchID {
                    proxy.scrollTo(selectedID, anchor: .center)
                }
            }
        }
    }
}

private struct BookSearchMatchRow: View {
    let match: BookSearchMatch
    let isSelected: Bool
    let accentColor: Color
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: DesignTokens.spacing8) {
                    Text(match.sectionTitle)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isSelected ? accentColor : DesignTokens.muted)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if isSelected {
                        Image(systemName: "arrow.right.circle.fill")
                            .font(.caption)
                            .foregroundStyle(accentColor)
                            .accessibilityHidden(true)
                    }
                }

                Text(highlightedSnippet)
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.text)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, DesignTokens.spacing16)
            .padding(.vertical, DesignTokens.spacing12)
            .background(isSelected ? accentColor.opacity(0.08) : Color.clear)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                Divider()
                    .padding(.leading, DesignTokens.spacing16)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("searchMatch-\(match.id)")
    }

    private var highlightedSnippet: AttributedString {
        var attributed = AttributedString(match.snippet)
        guard let range = match.matchRangeInSnippet,
              let start = AttributedString.Index(range.lowerBound, within: attributed),
              let end = AttributedString.Index(range.upperBound, within: attributed),
              start < end
        else { return attributed }
        attributed[start ..< end].inlinePresentationIntent = .stronglyEmphasized
        attributed[start ..< end].foregroundColor = accentColor
        return attributed
    }
}
