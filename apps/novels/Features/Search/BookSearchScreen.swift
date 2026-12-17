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
                Divider().overlay(theme.borderColor)
                resultsBody
            }
            .background(theme.background)
            .navigationTitle("Tìm kiếm")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Đóng") {
                            session.cancelActiveSearch()
                            onDismiss()
                        }
                        .foregroundStyle(theme.accentColor)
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

    private var searchControls: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing8) {
            HStack(spacing: DesignTokens.spacing8) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(theme.textMuted)
                    .accessibilityHidden(true)

                TextField("Tìm trong sách...", text: $session.query)
                    .textFieldStyle(.plain)
                    .foregroundStyle(theme.textPrimary)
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
                            .foregroundStyle(theme.textMuted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Xóa từ khóa")
                    .accessibilityIdentifier("bookSearchClearButton")
                }
            }
            .padding(.horizontal, DesignTokens.spacing12)
            .padding(.vertical, 10)
            .background(theme.chipBackground, in: RoundedRectangle(cornerRadius: 10))

            HStack(spacing: DesignTokens.spacing8) {
                Button {
                    session.ignoreDiacritics.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: session.ignoreDiacritics ? "checkmark.circle.fill" : "circle")
                            .font(.caption)
                        Text("Không dấu")
                            .font(.caption.weight(.medium))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .foregroundStyle(session.ignoreDiacritics ? theme.accentColor : theme.textMuted)
                    .background(theme.chipBackground, in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                session.ignoreDiacritics ? theme.accentColor : theme.borderColor,
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Tìm không dấu")
                .accessibilityValue(session.ignoreDiacritics ? "Đang bật" : "Đang tắt")
                .accessibilityIdentifier("bookSearchIgnoreDiacriticsToggle")

                Spacer(minLength: DesignTokens.spacing8)

                statusSummary
            }

            if case let .scanning(scanned, total) = session.phase, total > 0 {
                ProgressView(value: Double(min(scanned, total)), total: Double(total))
                    .tint(theme.accentColor)
                    .accessibilityLabel("Tiến trình tìm kiếm")
            }

            if showsRawSourceNote {
                Text("Tìm trên bản gốc. Chọn kết quả sẽ tạm chuyển sang Bản gốc.")
                    .font(.caption)
                    .foregroundStyle(theme.textMuted)
            }
        }
        .padding(.horizontal, DesignTokens.spacing16)
        .padding(.vertical, DesignTokens.spacing12)
        .background(theme.background)
    }

    @ViewBuilder
    private var statusSummary: some View {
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
                                ? "Đang tìm \(scanned)/\(total)"
                                : "\(session.matches.count) kết quả · \(scanned)/\(total)"
                        )
                        .font(.caption)
                        .foregroundStyle(theme.textMuted)
                    } else {
                        Text("Đang tìm...")
                            .font(.caption)
                            .foregroundStyle(theme.textMuted)
                    }
                }
                .accessibilityIdentifier("bookSearchProgressLabel")
            case let .finished(_, _, reachedLimit):
                Text(reachedLimit ? "Đã đạt giới hạn \(BookSearchService.defaultMaxResults) kết quả" :
                    "\(session.matches.count) kết quả")
                    .font(.caption)
                    .foregroundStyle(theme.textMuted)
                    .accessibilityIdentifier("bookSearchCountLabel")
            case let .interrupted(scanned, total):
                HStack(spacing: DesignTokens.spacing8) {
                    Text("\(session.matches.count) kết quả (tạm dừng \(scanned)/\(total))")
                        .font(.caption)
                        .foregroundStyle(theme.textMuted)
                        .accessibilityIdentifier("bookSearchCountLabel")
                    Button("Tìm đầy đủ") {
                        session.submitImmediately(source: source)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.accentColor)
                    .buttonStyle(.plain)
                }
        }
        // swiftlint:enable switch_case_alignment
    }

    @ViewBuilder
    private var resultsBody: some View {
        // swiftlint:disable switch_case_alignment
        switch session.phase {
            case .idle:
                emptyPromptView
            case .scanning where session.matches.isEmpty:
                VStack(spacing: DesignTokens.spacing12) {
                    Spacer()
                    ProgressView()
                    Text("Đang quét “\(bookTitle)”...")
                        .font(.subheadline)
                        .foregroundStyle(theme.textMuted)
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

    private var emptyPromptView: some View {
        VStack(spacing: DesignTokens.spacing8) {
            Spacer()
            Image(systemName: "magnifyingglass")
                .font(.title2)
                .foregroundStyle(theme.textMuted)
                .accessibilityHidden(true)
            Text(
                session.trimmedQuery.count == 1
                    ? "Nhấn Tìm trên bàn phím hoặc nhập thêm ký tự"
                    : "Nhập từ khóa để tìm trong toàn bộ sách"
            )
            .font(.subheadline)
            .foregroundStyle(theme.textMuted)
            .multilineTextAlignment(.center)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, DesignTokens.spacing24)
    }

    private var noMatchesView: some View {
        VStack(spacing: DesignTokens.spacing8) {
            Spacer()
            Text("Không tìm thấy “\(session.trimmedQuery)”")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(theme.textPrimary)
                .multilineTextAlignment(.center)
            if !session.ignoreDiacritics {
                Text("Thử bật “Không dấu” hoặc kiểm tra lại từ khóa.")
                    .font(.caption)
                    .foregroundStyle(theme.textMuted)
                    .multilineTextAlignment(.center)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, DesignTokens.spacing24)
    }

    private var matchesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(session.matches) { match in
                        BookSearchMatchRow(
                            match: match,
                            isSelected: session.selectedMatchID == match.id,
                            theme: theme,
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
                            "Đã đạt giới hạn \(BookSearchService.defaultMaxResults) kết quả. Hãy nhập từ khóa cụ thể hơn."
                        )
                        .font(.caption)
                        .foregroundStyle(theme.textMuted)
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
    let theme: ReadingTheme
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: DesignTokens.spacing8) {
                    Text(match.sectionTitle)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isSelected ? theme.accentColor : theme.textMuted)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if isSelected {
                        Image(systemName: "arrow.right.circle.fill")
                            .font(.caption)
                            .foregroundStyle(theme.accentColor)
                            .accessibilityHidden(true)
                    }
                }

                Text(highlightedSnippet)
                    .font(.subheadline)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, DesignTokens.spacing16)
            .padding(.vertical, DesignTokens.spacing12)
            .background(isSelected ? theme.chipBackground.opacity(0.6) : Color.clear)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                Divider()
                    .overlay(theme.borderColor)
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
        attributed[start ..< end].foregroundColor = theme.accentColor
        return attributed
    }
}
