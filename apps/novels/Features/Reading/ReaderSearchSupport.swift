import Foundation
import SwiftUI

struct ZIPSearchOrigin: Equatable {
    let chapterNumber: Int
    let offset: Double
    let aiMode: AIMode

    var returnLabel: String {
        "Ch.\(chapterNumber)"
    }
}

extension ReaderViewModel {
    var isSearchPeeking: Bool {
        searchOrigin != nil
    }

    func jumpToSearchResult(chapterNumber targetChapter: Int, origin: ZIPSearchOrigin) async {
        if searchOrigin == nil {
            searchOrigin = origin
        }
        await applySearchPeek(chapter: targetChapter, mode: .none)
    }

    func returnToSearchOrigin() async -> ZIPSearchOrigin? {
        guard let origin = searchOrigin else { return nil }
        searchOrigin = nil
        await applySearchPeek(chapter: origin.chapterNumber, mode: origin.aiMode)
        return origin
    }

    func confirmStayAtSearchLocation(
        offset: Double,
        visibleParagraph: Int? = nil,
        progressStore: ReadingProgressStore? = nil
    ) {
        guard searchOrigin != nil else { return }
        searchOrigin = nil
        commitSearchPreferences(offset: offset)
        guard let progressStore, !isLoading, !isAIProcessing, errorMessage == nil else { return }
        let anchor = readingAnchor(offset: offset, visibleParagraph: visibleParagraph)
        progressStore.save(bookId: bookId, chapter: chapterNumber, anchor: anchor)
    }

    func saveReadingPosition(
        offset: Double,
        visibleParagraph: Int?,
        progressStore: ReadingProgressStore
    ) {
        guard !isSearchPeeking, !isLoading, !isAIProcessing, errorMessage == nil else { return }
        saveOffset(offset)
        guard let layout = currentReadingLayout() else {
            progressStore.save(bookId: bookId, chapter: chapterNumber, anchor: nil)
            return
        }
        if offset <= 1 {
            progressStore.save(bookId: bookId, chapter: chapterNumber, anchor: nil)
        } else if let index = visibleParagraph, (0 ..< layout.count).contains(index) {
            let anchor = ReadingProgress.Anchor(rendition: layout.rendition, paragraph: index)
            progressStore.save(bookId: bookId, chapter: chapterNumber, anchor: anchor)
        }
    }

    private func readingAnchor(offset: Double, visibleParagraph: Int?) -> ReadingProgress.Anchor? {
        guard offset > 1,
              let layout = currentReadingLayout(),
              let index = visibleParagraph,
              (0 ..< layout.count).contains(index)
        else { return nil }
        return ReadingProgress.Anchor(rendition: layout.rendition, paragraph: index)
    }

    func clearSearchOriginOnTOCSelection() {
        guard searchOrigin != nil else { return }
        searchOrigin = nil
        commitSearchPreferences(offset: nil)
    }

    func currentReadingLayout() -> (rendition: String, count: Int)? {
        if let paragraphs = currentBilingualParagraphs {
            let text = paragraphs.map { "\($0.vi)\u{1E}\($0.en)" }.joined(separator: "\u{1F}")
            return ("bilingual-v1-" + SHA256.hex(text), paragraphs.count)
        }
        if let text = currentProcessedContent {
            return ("processed-v1-" + SHA256.hex(text), ReaderBodySplitter.split(text).count)
        }
        guard !isAIProcessing, !chapterBody.isEmpty else { return nil }
        return ("raw-v1-" + SHA256.hex(chapterBody), ReaderBodySplitter.split(chapterBody).count)
    }
}

struct ReaderBottomFloatingBar: View {
    let theme: ReadingTheme
    let toBottomIdentifier: String
    let typographyIdentifier: String
    let onScrollToBottom: () -> Void
    let onTypography: () -> Void

    var body: some View {
        HStack {
            Spacer()
            ReaderIconButton(symbol: "arrow.down", theme: theme, size: 24, action: onScrollToBottom)
                .accessibilityIdentifier(toBottomIdentifier)
                .accessibilityLabel("Cuộn xuống cuối")
            #if os(iOS)
                .offset(y: 12)
            #endif
            Spacer()
        }
        .overlay(alignment: .trailing) {
            ReaderIconButton(symbol: "textformat.size", theme: theme, iconSize: 13, action: onTypography)
                .accessibilityIdentifier(typographyIdentifier)
                .accessibilityLabel("Cài đặt phông chữ")
        }
        .padding(.horizontal, 16)
        #if os(macOS)
            .padding(.bottom, 12)
        #else
            .padding(.bottom, -6)
        #endif
    }
}
