import SwiftUI

struct BookAttachmentPickerSheet: View {
    let epubRepository: any EPUBBookRepository
    let pdfRepository: any PDFBookRepository
    let onSelect: (LibraryItem) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var items: [LibraryItem] = []
    @State private var isLoading = true
    @State private var searchText = ""

    private var filteredItems: [LibraryItem] {
        let query = LibrarySearchMatcher.normalize(searchText)
        guard !query.isEmpty else { return items }
        return items.filter { LibrarySearchMatcher.matches(item: $0, normalizedQuery: query) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if items.isEmpty {
                    ContentUnavailableView(
                        String(
                            localized: "conversations.attach.emptyTitle",
                            defaultValue: "Chưa có sách trong thư viện"
                        ),
                        systemImage: "books.vertical",
                        description: Text(
                            String(
                                localized: "conversations.attach.emptySubtitle",
                                defaultValue: "Hãy nhập tệp EPUB hoặc PDF ở tab Thư viện trước."
                            )
                        )
                    )
                } else if filteredItems.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    List(filteredItems) { item in
                        Button {
                            onSelect(item)
                            dismiss()
                        } label: {
                            HStack(spacing: DesignTokens.spacing8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.sortTitle)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(DesignTokens.text)
                                        .lineLimit(2)
                                    if let author = item.authorText, !author.isEmpty {
                                        Text(author)
                                            .font(.caption)
                                            .foregroundStyle(DesignTokens.muted)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer()
                                Text(item.formatBadgeLabel)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(DesignTokens.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(DesignTokens.accent.opacity(0.12), in: Capsule())
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .navigationTitle(String(localized: "conversations.attach.title", defaultValue: "Chọn sách đính kèm"))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .searchable(
                    text: $searchText,
                    prompt: String(
                        localized: "library.search.placeholder",
                        defaultValue: "Tìm theo tên sách hoặc tác giả"
                    )
                )
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "common.cancel", defaultValue: "Hủy")) {
                            dismiss()
                        }
                    }
                }
        }
        .task {
            await loadBooks()
        }
    }

    private func loadBooks() async {
        isLoading = true
        defer { isLoading = false }
        let epubs = (try? await epubRepository.listBooksInBackground()) ?? []
        let pdfs = (try? await pdfRepository.listBooksInBackground()) ?? []
        items = (epubs.map(LibraryItem.epub) + pdfs.map(LibraryItem.pdf)).sorted {
            $0.sortTitle.localizedCaseInsensitiveCompare($1.sortTitle) == .orderedAscending
        }
    }
}
