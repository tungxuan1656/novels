import Foundation
import Observation

@MainActor
@Observable
final class SettingsStore {
    private enum Defaults {
        static let readingTheme = ReadingTheme.sach
        static let epubTextAlignment = EPUBTextAlignment.original
    }

    private let userDefaults: UserDefaults

    var readingTheme: ReadingTheme
    var epubTextAlignment: EPUBTextAlignment
    var typography: TypographySetting

    static let shared = SettingsStore()

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        readingTheme = Defaults.readingTheme
        epubTextAlignment = Defaults.epubTextAlignment
        typography = .default
        load()
        sanitize()
    }

    func load() {
        if let raw = userDefaults.string(forKey: DefaultsKeys.readingTheme),
           let theme = ReadingTheme(rawValue: raw)
        { // swiftlint:disable:this opening_brace
            readingTheme = theme
        } else {
            readingTheme = Defaults.readingTheme
        }

        if let raw = userDefaults.string(forKey: DefaultsKeys.epubTextAlignment),
           let alignment = EPUBTextAlignment(rawValue: raw)
        { // swiftlint:disable:this opening_brace
            epubTextAlignment = alignment
        } else {
            epubTextAlignment = Defaults.epubTextAlignment
        }

        if let value = userDefaults.string(forKey: DefaultsKeys.font) {
            typography.font = ReaderFontMapper.normalizedFontName(value)
        }
        if let value = doubleValue(forKey: DefaultsKeys.fontSize) {
            typography.fontSize = value
        }
        if let value = doubleValue(forKey: DefaultsKeys.lineHeight) {
            typography.lineHeight = value
        }
    }

    func sanitize() {
        typography.font = ReaderFontMapper.normalizedFontName(typography.font)
        if !typography.fontSize.isFinite || typography.fontSize < 12 || typography.fontSize > 40 {
            typography.fontSize = TypographySetting.default.fontSize
        }
        if !typography.lineHeight.isFinite || typography.lineHeight < 1.0 || typography.lineHeight > 50 {
            typography.lineHeight = TypographySetting.default.lineHeight
        }
    }

    func save() {
        sanitize()
        userDefaults.set(readingTheme.rawValue, forKey: DefaultsKeys.readingTheme)
        userDefaults.set(epubTextAlignment.rawValue, forKey: DefaultsKeys.epubTextAlignment)
        userDefaults.set(typography.font, forKey: DefaultsKeys.font)
        userDefaults.set(typography.fontSize, forKey: DefaultsKeys.fontSize)
        userDefaults.set(typography.lineHeight, forKey: DefaultsKeys.lineHeight)
    }

    private func doubleValue(forKey key: String) -> Double? {
        guard let raw = userDefaults.object(forKey: key) else { return nil }
        if let number = raw as? NSNumber {
            return number.doubleValue
        }
        if let text = raw as? String {
            return Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }
}
