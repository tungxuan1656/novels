import SwiftUI

struct EPUBFlatTOCEntry: Identifiable, Equatable {
    let id: String
    let title: String
    let depth: Int
    let spineIndex: Int?
    let fragment: String?
}

struct EPUBContentsView: View {
    let book: EPUBBook
    let currentSpineIndex: Int
    let onSelect: (Int, String?) -> Void
    let onDismiss: () -> Void

    private var entries: [EPUBFlatTOCEntry] {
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
                if let active = entries.first(where: { $0.spineIndex == currentSpineIndex }) {
                    proxy.scrollTo(active.id, anchor: .center)
                }
            }
        }
        .background(DesignTokens.backgroundWhite)
        .navigationTitle(String(localized: "reader.contents", defaultValue: "Mục lục"))
        .toolbarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func rowView(for entry: EPUBFlatTOCEntry) -> some View {
        let indent = CGFloat(min(entry.depth, 4)) * 16
        let isCurrent = entry.spineIndex == currentSpineIndex

        if let targetIndex = entry.spineIndex {
            Button {
                onSelect(targetIndex, entry.fragment)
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
            .accessibilityIdentifier("epub-toc-\(entry.id)")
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

    static func flattenedEntries(for book: EPUBBook) -> [EPUBFlatTOCEntry] {
        if !book.toc.isEmpty {
            var output: [EPUBFlatTOCEntry] = []
            func walk(_ items: [EPUBTOCItem], depth: Int) {
                for item in items {
                    output.append(EPUBFlatTOCEntry(
                        id: item.id,
                        title: item.title,
                        depth: depth,
                        spineIndex: item.spineIndex,
                        fragment: item.fragment
                    ))
                    walk(item.children, depth: depth + 1)
                }
            }
            walk(book.toc, depth: 0)
            return output
        }
        return book.linearSpineIndices.enumerated().map { offset, spineIndex in
            let spineItem = book.spine[spineIndex]
            return EPUBFlatTOCEntry(
                id: "spine-\(spineIndex)",
                title: spineItem.title ?? String(
                    localized: "reader.chapterNumber",
                    defaultValue: "Chương \(offset + 1)"
                ),
                depth: 0,
                spineIndex: spineIndex,
                fragment: nil
            )
        }
    }
}
