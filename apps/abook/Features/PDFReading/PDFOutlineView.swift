import SwiftUI

struct PDFFlatOutlineEntry: Identifiable, Equatable {
    let id: String
    let title: String
    let depth: Int
    let pageIndex: Int?
}

struct PDFOutlineView: View {
    let book: PDFBook
    let currentPageIndex: Int
    let onSelect: (Int) -> Void
    let onDismiss: () -> Void

    private var entries: [PDFFlatOutlineEntry] {
        Self.flattenedEntries(for: book)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(entries) { entry in
                        rowView(for: entry)
                            .id(entry.id)
                    }
                }
            }
            .onAppear {
                if let active = entries.last(where: { ($0.pageIndex ?? Int.max) <= currentPageIndex }) {
                    proxy.scrollTo(active.id, anchor: .center)
                }
            }
        }
        .background(DesignTokens.backgroundWhite)
        .navigationTitle(String(localized: "reader.contents", defaultValue: "Mục lục"))
        .toolbarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func rowView(for entry: PDFFlatOutlineEntry) -> some View {
        let indent = CGFloat(min(entry.depth, 4)) * 16
        let isCurrent = entry.pageIndex == currentPageIndex

        if let targetPage = entry.pageIndex {
            Button {
                onSelect(targetPage)
                onDismiss()
            } label: {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Text(entry.title)
                            .font(isCurrent ? .body.weight(.semibold) : .body)
                            .foregroundStyle(DesignTokens.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer()
                        Text("\(targetPage + 1)")
                            .font(.caption)
                            .foregroundStyle(DesignTokens.muted)
                        if isCurrent {
                            Image(systemName: "checkmark")
                                .font(.subheadline.bold())
                                .foregroundStyle(DesignTokens.accent)
                        }
                    }
                    .padding(.leading, DesignTokens.spacing16 + indent)
                    .padding(.trailing, DesignTokens.spacing16)
                    .padding(.vertical, 12)

                    Divider()
                        .padding(.leading, DesignTokens.spacing16 + indent)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pdf-outline-\(entry.id)")
        } else {
            VStack(spacing: 0) {
                HStack {
                    Text(entry.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(DesignTokens.muted)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.leading, DesignTokens.spacing16 + indent)
                .padding(.trailing, DesignTokens.spacing16)
                .padding(.vertical, 10)

                Divider()
                    .padding(.leading, DesignTokens.spacing16 + indent)
            }
        }
    }

    static func flattenedEntries(for book: PDFBook) -> [PDFFlatOutlineEntry] {
        if !book.outline.isEmpty {
            var output: [PDFFlatOutlineEntry] = []
            func walk(_ items: [PDFOutlineItem], depth: Int) {
                for item in items {
                    output.append(PDFFlatOutlineEntry(
                        id: item.id,
                        title: item.title,
                        depth: depth,
                        pageIndex: item.pageIndex
                    ))
                    walk(item.children, depth: depth + 1)
                }
            }
            walk(book.outline, depth: 0)
            return output
        }
        return (0 ..< book.pageCount).map { pageIndex in
            PDFFlatOutlineEntry(
                id: "page-\(pageIndex)",
                title: String(localized: "pdf.pageNumber", defaultValue: "Trang \(pageIndex + 1)"),
                depth: 0,
                pageIndex: pageIndex
            )
        }
    }
}
