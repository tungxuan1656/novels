import Foundation
import SwiftUI

/// Pure helper for edge-swipe chapter navigation — testable without UI.
///
/// Convention: swipe right starting within the left 4/5 goes to previous
/// chapter, swipe left starting within the right 4/5 goes to next chapter.
/// The middle 3/5 overlaps and is disambiguated by direction. The far 1/5
/// on the opposite edge acts as a guard against wrong-direction swipes.
/// Anything else (vertical, diagonal, short, wrong direction) is ignored.
enum EdgeSwipeDirection: Equatable {
    case prev
    case next
}

enum EdgeSwipeDecision {
    static let minimumDistance: CGFloat = 60
    static let directionRatio: CGFloat = 2
    static let throttleInterval: TimeInterval = 0.6

    /// Decide navigation from a horizontal drag.
    /// - Parameters:
    ///   - startX: drag start x in content coordinates.
    ///   - width: content width defining the left/right 4/5 zones.
    ///   - dx: horizontal translation (positive = swipe right).
    ///   - dy: vertical translation.
    /// - Returns: `.prev` / `.next` when the gesture matches an edge swipe, else nil.
    static func decision(startX: CGFloat, width: CGFloat, dx: CGFloat, dy: CGFloat) -> EdgeSwipeDirection? {
        guard width > 0 else { return nil }
        guard abs(dx) >= minimumDistance, abs(dx) > directionRatio * abs(dy) else { return nil }
        if startX <= width * 4 / 5, dx > 0 {
            return .prev
        }
        if startX >= width / 5, dx < 0 {
            return .next
        }
        return nil
    }

    /// Throttle: at most one chapter switch per interval.
    static func isThrottleOk(
        now: Date,
        lastSwitch: Date,
        interval: TimeInterval = throttleInterval
    ) -> Bool {
        now.timeIntervalSince(lastSwitch) >= interval
    }
}

/// Helper for font design mapping — testable
enum ReaderFontDesign {
    static func design(for name: String) -> Font.Design {
        // swiftlint:disable switch_case_alignment
        switch name {
            case "Serif": return .serif
            case "Mono": return .monospaced
            default: return .default
        }
        // swiftlint:enable switch_case_alignment
    }
}

/// Helper for custom font mapping to PostScript names
enum ReaderFontMapper {
    // swiftlint:disable trailing_comma
    static let fonts = [
        "System",
        "Serif",
        "Mono",
        "Be Vietnam Pro",
        "Google Sans",
        "Inter",
        "Lora",
        "Merriweather",
        "Noto Sans",
        "Noto Serif",
    ]
    // swiftlint:enable trailing_comma

    /// Normalize a stored/raw font value to its canonical display name.
    /// Trims whitespace, resolves spaceless aliases (e.g. "GoogleSans" -> "Google Sans")
    /// via case- and whitespace-insensitive match, falls back to "System" if invalid.
    static func normalizedFontName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if fonts.contains(trimmed) {
            return trimmed
        }
        let compacted = trimmed.lowercased().filter { !$0.isWhitespace }
        guard !compacted.isEmpty else { return "System" }
        for canonical in fonts {
            let canonicalCompacted = canonical.lowercased().filter { !$0.isWhitespace }
            if canonicalCompacted == compacted {
                return canonical
            }
        }
        return "System"
    }

    // swiftlint:disable switch_case_alignment
    static func font(name: String, size: CGFloat, weight: Font.Weight = .regular) -> Font {
        switch name {
            case "Serif":
                return .system(size: size, weight: weight, design: .serif)
            case "Mono":
                return .system(size: size, weight: weight, design: .monospaced)
            case "System":
                return .system(size: size, weight: weight, design: .default)
            default:
                let psName = postScriptName(for: name)
                return .custom(psName, size: size).weight(weight)
        }
    }

    private static func postScriptName(for displayName: String) -> String {
        switch displayName {
            case "Be Vietnam Pro", "BeVietnamPro": return "BeVietnamPro-Regular"
            case "Google Sans", "GoogleSans": return "GoogleSans-Regular"
            case "Inter": return "Inter-Regular"
            case "Lora": return "Lora-Regular"
            case "Merriweather": return "Merriweather-Regular"
            case "Noto Sans", "NotoSans": return "NotoSans-Regular"
            case "Noto Serif", "NotoSerif": return "NotoSerif-Regular"
            default: return displayName
        }
    }
    // swiftlint:enable switch_case_alignment
}

enum ZIPSearchLanding: Equatable {
    case offset(Double)
    case paragraph(Int?)
}

enum ReaderScrollRestore {
    case offset(chapter: Int, Double)
    case paragraph(chapter: Int, ReadingProgress.Anchor)
    case searchTarget(chapter: Int, target: ZIPSearchLanding, expectedMode: AIMode)

    var chapter: Int {
        switch self {
            // swiftlint:disable:next switch_case_alignment
            case let .offset(chapter, _), let .paragraph(chapter, _), let .searchTarget(chapter, _, _):
                chapter
        }
    }

    var isSearchNavigation: Bool {
        if case .searchTarget = self {
            return true
        }
        return false
    }

    static func local(session: ReadingSession?, bookId: String, chapter: Int) -> Self? {
        guard let session, session.bookId == bookId, session.chapterNumber == chapter,
              session.offset.isFinite, session.offset > 0 else { return nil }
        return .offset(chapter: chapter, session.offset)
    }
}

extension ReaderViewModel {
    var prevPageInfo: ChapterTransitionPageInfo? {
        adjacentPageInfo(delta: -1)
    }

    var nextPageInfo: ChapterTransitionPageInfo? {
        adjacentPageInfo(delta: 1)
    }

    private func adjacentPageInfo(delta: Int) -> ChapterTransitionPageInfo? {
        guard let total = book?.count, total > 0 else { return nil }
        let target = chapterNumber + delta
        guard (1 ... total).contains(target) else { return nil }
        let rawTitle = book?.references.indices.contains(target - 1) == true ? book?.references[target - 1] : nil
        let trimmed = rawTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ChapterTransitionPageInfo(
            counter: "Chương \(target) / \(total)",
            title: trimmed?.isEmpty == false ? trimmed : nil
        )
    }
}
