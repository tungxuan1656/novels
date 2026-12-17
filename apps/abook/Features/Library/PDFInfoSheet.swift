import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

struct PDFInfoSheet: View {
    let book: PDFBook
    let coverURL: URL?
    @Environment(\.dismiss) private var dismiss

    private var entries: [PDFFlatOutlineEntry] {
        PDFOutlineView.flattenedEntries(for: book)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.spacing16) {
                    infoCard
                    if !book.outline.isEmpty {
                        outlineCard
                    }
                }
                .padding(DesignTokens.spacing16)
            }
            .background(DesignTokens.backgroundGrouped)
            .navigationTitle(String(localized: "bookInfo.title", defaultValue: "Thông tin sách"))
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline)
                            .foregroundStyle(DesignTokens.muted)
                    }
                    .accessibilityLabel(String(localized: "common.close", defaultValue: "Đóng"))
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 360)
        #endif
    }

    private var infoCard: some View {
        HStack(alignment: .top, spacing: DesignTokens.spacing16) {
            if let coverImage = loadCoverImage() {
                coverImage
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 92, maxHeight: 136)
                    .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radiusSmall))
                    .overlay(
                        RoundedRectangle(cornerRadius: DesignTokens.radiusSmall)
                            .stroke(DesignTokens.border, lineWidth: 1)
                    )
            }

            VStack(alignment: .leading, spacing: DesignTokens.spacing8) {
                Text("PDF")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(DesignTokens.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(DesignTokens.accent.opacity(0.12), in: Capsule())

                Text(book.title)
                    .font(.title3)
                    .bold()
                    .foregroundStyle(DesignTokens.text)
                    .lineLimit(3)

                if let author = book.author, !author.isEmpty {
                    Label(author, systemImage: "person")
                        .font(.subheadline)
                        .foregroundStyle(DesignTokens.muted)
                }
                Label(
                    String(localized: "library.row.pageCount", defaultValue: "\(book.pageCount) trang"),
                    systemImage: "doc.text"
                )
                .font(.subheadline)
                .foregroundStyle(DesignTokens.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(DesignTokens.spacing16)
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radiusLarge))
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.radiusLarge)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
    }

    private var outlineCard: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing8) {
            Text(String(localized: "reader.contents", defaultValue: "Mục lục"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(DesignTokens.text)
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    VStack(spacing: 0) {
                        HStack {
                            Text(entry.title)
                                .font(entry.pageIndex == nil ? .footnote.weight(.semibold) : .body)
                                .foregroundStyle(entry.pageIndex == nil ? DesignTokens.muted : DesignTokens.text)
                                .lineLimit(1)
                            Spacer()
                            if let pageIndex = entry.pageIndex {
                                Text("\(pageIndex + 1)")
                                    .font(.caption)
                                    .foregroundStyle(DesignTokens.muted)
                            }
                        }
                        .padding(.leading, CGFloat(min(entry.depth, 3)) * 12)
                        .padding(.vertical, 10)
                        if index < entries.count - 1 {
                            Divider()
                                .background(DesignTokens.border)
                        }
                    }
                }
            }
        }
        .padding(DesignTokens.spacing16)
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.radiusLarge))
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.radiusLarge)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
    }

    private func loadCoverImage() -> Image? {
        guard let coverURL else { return nil }
        #if os(iOS)
        guard let image = UIImage(contentsOfFile: coverURL.path) else { return nil }
        return Image(uiImage: image)
        #else
        guard let image = NSImage(contentsOfFile: coverURL.path) else { return nil }
        return Image(nsImage: image)
        #endif
    }
}
