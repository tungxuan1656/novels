import Foundation

enum LibrarySearchMatcher {
    static func normalize(_ text: String) -> String {
        text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "Đ", with: "d")
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }

    static func matches(item: LibraryItem, normalizedQuery: String) -> Bool {
        guard !normalizedQuery.isEmpty else { return true }
        if normalize(item.sortTitle).contains(normalizedQuery) {
            return true
        }
        if let author = item.authorText, normalize(author).contains(normalizedQuery) {
            return true
        }
        return false
    }
}
