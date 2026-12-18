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
    var aiActiveModel: ActiveModelSelection?
    var aiProviders: [AIProviderConfig]
    var aiCustomProviders: [AIProviderConfig]
    var aiThinkingLevel: AIThinkingLevel
    var aiOutboundConsentAccepted: Bool
    var aiConsentedDestinations: Set<String>
    private var promptOverrides: [StudyPromptPresetID: String]

    static let shared = SettingsStore()

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        readingTheme = Defaults.readingTheme
        epubTextAlignment = Defaults.epubTextAlignment
        typography = .default
        aiActiveModel = nil
        aiProviders = AIProviderConfig.builtInProviders
        aiCustomProviders = []
        aiThinkingLevel = .off
        aiOutboundConsentAccepted = false
        aiConsentedDestinations = []
        promptOverrides = [:]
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
        loadAISettings()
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
        saveAISettings()
    }

    func allProviders() -> [AIProviderConfig] {
        var merged = aiProviders
        for custom in aiCustomProviders {
            if let idx = merged.firstIndex(where: { $0.id == custom.id }) {
                merged[idx] = custom
            } else {
                merged.append(custom)
            }
        }
        return merged
    }

    func provider(withId id: String) -> AIProviderConfig? {
        allProviders().first { $0.id == id }
    }

    /// Inserts or replaces a single provider inside live storage without clobbering sibling providers.
    func upsertProvider(_ provider: AIProviderConfig) {
        consolidateLegacyCustomProvidersIfNeeded()
        if let idx = aiProviders.firstIndex(where: { $0.id == provider.id }) {
            aiProviders[idx] = provider
        } else {
            aiProviders.append(provider)
        }
        saveAISettings()
    }

    /// Mutates a single live provider only if it still exists and (when specified) matches `expectedAuthority`.
    /// Prevents a stale Settings window from overwriting a newer origin edit from another window.
    @discardableResult
    func updateProvider(
        id: String,
        expectedAuthority: String?,
        mutate: (inout AIProviderConfig) -> Void
    ) -> AIProviderConfig? {
        consolidateLegacyCustomProvidersIfNeeded()
        guard let idx = aiProviders.firstIndex(where: { $0.id == id }) else { return nil }
        if let expectedAuthority {
            let liveAuthority = AIProviderURLResolver.authorityKey(for: aiProviders[idx].baseUrl)
            guard liveAuthority == expectedAuthority else { return nil }
        }
        var updated = aiProviders[idx]
        mutate(&updated)
        aiProviders[idx] = updated
        saveAISettings()
        return updated
    }

    /// Removes a single provider by ID without overwriting unrelated providers edited in another window.
    func removeProvider(id: String) {
        consolidateLegacyCustomProvidersIfNeeded()
        aiProviders.removeAll { $0.id == id }
        if aiActiveModel?.providerId == id {
            aiActiveModel = nil
        }
        saveAISettings()
    }

    private func consolidateLegacyCustomProvidersIfNeeded() {
        guard !aiCustomProviders.isEmpty else { return }
        aiProviders = allProviders()
        aiCustomProviders = []
    }

    func destinationKey(for provider: AIProviderConfig) -> String {
        if provider.useExactRequestURL {
            let wireKey = AIProviderURLResolver.exactWireKey(for: provider.baseUrl)
                ?? provider.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            return "exact-v2|\(wireKey)"
        }
        return normalizedDestinationKey(for: provider.resolvedEngineBaseURLString)
    }

    func hasConsented(toProvider provider: AIProviderConfig) -> Bool {
        aiConsentedDestinations.contains(destinationKey(for: provider))
    }

    func recordConsent(forProvider provider: AIProviderConfig) {
        aiConsentedDestinations.insert(destinationKey(for: provider))
        aiOutboundConsentAccepted = true
        saveAISettings()
    }

    func normalizedDestinationKey(for baseUrl: String) -> String {
        let trimmed = baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let rawScheme = components.scheme?.lowercased(),
              rawScheme == "http" || rawScheme == "https",
              let rawHost = components.host?.lowercased(),
              !rawHost.isEmpty
        else {
            return trimmed
        }
        let defaultPort = rawScheme == "https" ? 443 : 80
        let portSuffix = if let port = components.port, port != defaultPort {
            ":\(port)"
        } else {
            ""
        }
        var rawPath = components.percentEncodedPath
        while rawPath.hasSuffix("/"), rawPath.count > 1 {
            rawPath.removeLast()
        }
        if rawPath == "/" {
            rawPath = ""
        }
        return "\(rawScheme)://\(rawHost)\(portSuffix)\(rawPath)"
    }

    func hasConsented(toDestination baseUrl: String) -> Bool {
        aiConsentedDestinations.contains(normalizedDestinationKey(for: baseUrl))
    }

    func recordConsent(forDestination baseUrl: String) {
        aiConsentedDestinations.insert(normalizedDestinationKey(for: baseUrl))
        aiOutboundConsentAccepted = true
        saveAISettings()
    }

    func promptText(for preset: StudyPromptPresetID) -> String {
        if let override = promptOverrides[preset],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        { // swiftlint:disable:this opening_brace
            return override
        }
        return preset.defaultPrompt
    }

    func setPromptText(_ text: String, for preset: StudyPromptPresetID) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == preset.defaultPrompt.trimmingCharacters(in: .whitespacesAndNewlines) {
            promptOverrides.removeValue(forKey: preset)
        } else {
            promptOverrides[preset] = text
        }
        saveAISettings()
    }

    func resetPrompt(for preset: StudyPromptPresetID) {
        promptOverrides.removeValue(forKey: preset)
        userDefaults.removeObject(forKey: preset.defaultsKey)
    }

    private func loadAISettings() {
        if let data = userDefaults.data(forKey: DefaultsKeys.aiActiveModel),
           let decoded = try? JSONDecoder().decode(ActiveModelSelection.self, from: data)
        { // swiftlint:disable:this opening_brace
            aiActiveModel = decoded
        } else {
            aiActiveModel = nil
        }

        if let data = userDefaults.data(forKey: DefaultsKeys.aiCustomProviders),
           let decoded = try? JSONDecoder().decode([AIProviderConfig].self, from: data)
        { // swiftlint:disable:this opening_brace
            aiCustomProviders = decoded
        } else {
            aiCustomProviders = []
        }

        if let data = userDefaults.data(forKey: DefaultsKeys.aiProviders),
           let decoded = try? JSONDecoder().decode([AIProviderConfig].self, from: data)
        { // swiftlint:disable:this opening_brace
            aiProviders = decoded
        } else {
            let migratedLegacy = aiCustomProviders.map(Self.migrateLegacyCustomProvider)
            aiProviders = AIProviderConfig.builtInProviders + migratedLegacy
            aiCustomProviders = []
        }

        if let active = aiActiveModel, !allProviders().contains(where: { $0.id == active.providerId }) {
            aiActiveModel = nil
        }

        if let rawThinking = userDefaults.string(forKey: DefaultsKeys.aiThinkingLevel),
           let level = AIThinkingLevel(rawValue: rawThinking)
        { // swiftlint:disable:this opening_brace
            aiThinkingLevel = level
        } else {
            aiThinkingLevel = .off
        }

        aiOutboundConsentAccepted = userDefaults.bool(forKey: DefaultsKeys.aiOutboundConsentAccepted)
        if let data = userDefaults.data(forKey: DefaultsKeys.aiConsentedDestinations),
           let decoded = try? JSONDecoder().decode([String].self, from: data)
        { // swiftlint:disable:this opening_brace
            aiConsentedDestinations = Set(decoded)
        } else {
            aiConsentedDestinations = []
        }
        var loadedPrompts: [StudyPromptPresetID: String] = [:]
        for preset in StudyPromptPresetID.allCases {
            if let value = userDefaults.string(forKey: preset.defaultsKey),
               !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            { // swiftlint:disable:this opening_brace
                loadedPrompts[preset] = value
            }
        }
        promptOverrides = loadedPrompts
    }

    private func saveAISettings() {
        if let aiActiveModel, let data = try? JSONEncoder().encode(aiActiveModel) {
            userDefaults.set(data, forKey: DefaultsKeys.aiActiveModel)
        } else {
            userDefaults.removeObject(forKey: DefaultsKeys.aiActiveModel)
        }
        if let data = try? JSONEncoder().encode(aiProviders) {
            userDefaults.set(data, forKey: DefaultsKeys.aiProviders)
        }
        if let data = try? JSONEncoder().encode(aiCustomProviders) {
            userDefaults.set(data, forKey: DefaultsKeys.aiCustomProviders)
        }
        userDefaults.set(aiThinkingLevel.rawValue, forKey: DefaultsKeys.aiThinkingLevel)
        userDefaults.set(aiOutboundConsentAccepted, forKey: DefaultsKeys.aiOutboundConsentAccepted)
        if let data = try? JSONEncoder().encode(Array(aiConsentedDestinations).sorted()) {
            userDefaults.set(data, forKey: DefaultsKeys.aiConsentedDestinations)
        }
        for preset in StudyPromptPresetID.allCases {
            if let value = promptOverrides[preset] {
                userDefaults.set(value, forKey: preset.defaultsKey)
            } else {
                userDefaults.removeObject(forKey: preset.defaultsKey)
            }
        }
    }

    private static func migrateLegacyCustomProvider(_ provider: AIProviderConfig) -> AIProviderConfig {
        guard !provider.useExactRequestURL else { return provider }
        let trimmed = provider.baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !AIProviderURLResolver.hasVersionSuffix(rawURL: trimmed) else { return provider }
        let stripped = trimmed.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        let exactChatURL = stripped.lowercased().hasSuffix("/chat/completions")
            ? stripped
            : "\(stripped)/chat/completions"
        var migrated = provider
        migrated.baseUrl = exactChatURL
        migrated.useExactRequestURL = true
        return migrated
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
