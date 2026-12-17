import Foundation

nonisolated enum SlugValidator {
    static func isValid(_ slug: String) -> Bool {
        if slug.isEmpty {
            return false
        }
        if slug == "." || slug == ".." {
            return false
        }
        if slug.hasPrefix("/") {
            return false
        }
        if slug.contains("/") || slug.contains("\\") {
            return false
        }
        if slug.contains("..") {
            return false
        }
        return true
    }

    static func slugify(_ string: String) -> String {
        // Pinned to vi_VN for predictable Vietnamese diacritic folding across device locales.
        let folded = string.folding(options: .diacriticInsensitive, locale: Locale(identifier: "vi_VN")).lowercased()
        var result = ""
        var needDash = false
        for char in folded {
            if char.isLetter || char.isNumber {
                result.append(char)
                needDash = false
            } else if !needDash {
                result.append("-")
                needDash = true
            }
        }
        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "book" : trimmed
    }
}
