import Foundation
import Observation

@MainActor
@Observable
final class SettingsStore {
    private enum Defaults {
        static let readingTheme = ReadingTheme.sach
        static let epubTextAlignment = EPUBTextAlignment.original
        static let legacyDefaultOpenAIModelIDs = ["gpt-4.1-mini", "gpt-4.1", "o4-mini"]
    }

    let userDefaults: UserDefaults
    let notificationCenter: NotificationCenter

    var readingTheme: ReadingTheme
    var epubTextAlignment: EPUBTextAlignment
    var typography: TypographySetting
    var aiActiveModel: ActiveModelSelection?
    var aiProviders: [AIProviderConfig]
    var aiCustomProviders: [AIProviderConfig]
    var aiThinkingLevel: AIThinkingLevel
    var aiOutboundConsentAccepted: Bool
    var aiConsentedDestinations: Set<String>
    var promptOverrides: [StudyPromptPresetID: String]
    var guidedPhaseOverrides: [GuidedStudyPhase: String]

    static let shared = SettingsStore()

    init(
        userDefaults: UserDefaults = .standard,
        notificationCenter: NotificationCenter = .default
    ) {
        self.userDefaults = userDefaults
        self.notificationCenter = notificationCenter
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
        guidedPhaseOverrides = [:]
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

    func destinationKey(for provider: AIProviderConfig) -> String {
        if provider.useExactRequestURL {
            return "exact|\(normalizedDestinationKey(for: provider.baseUrl))"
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
            aiProviders = AIProviderConfig.builtInProviders
        }

        let didStripLegacyModels = stripLegacyDefaultOpenAIModels()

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
        loadPromptOverrides()
        if didStripLegacyModels {
            saveAISettings()
        }
    }

    private func stripLegacyDefaultOpenAIModels() -> Bool {
        var didStrip = false
        for idx in aiProviders.indices {
            let models = aiProviders[idx].models
            let isLegacySeed = models.map(\.id) == Defaults.legacyDefaultOpenAIModelIDs
                && models.first?.contextWindow == 1_047_576
            guard isLegacySeed else { continue }
            aiProviders[idx].models = []
            aiProviders[idx].isBuiltIn = false
            if aiActiveModel?.providerId == aiProviders[idx].id {
                aiActiveModel = nil
            }
            didStrip = true
        }
        return didStrip
    }

    func saveAISettings() {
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
        for preset in StudyPromptPresetID.standardPresets {
            if let value = promptOverrides[preset] {
                userDefaults.set(value, forKey: preset.defaultsKey)
            } else {
                userDefaults.removeObject(forKey: preset.defaultsKey)
            }
        }
        for phase in GuidedStudyPhase.allCases {
            if let value = guidedPhaseOverrides[phase] {
                userDefaults.set(value, forKey: phase.defaultsKey)
            } else {
                userDefaults.removeObject(forKey: phase.defaultsKey)
            }
        }
    }

    func notifySettingsDidChange() {
        notificationCenter.post(name: .abookSettingsDidChange, object: self)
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

extension SettingsStore {
    func promptText(for preset: StudyPromptPresetID) -> String {
        if preset == .guidedStudy {
            return GuidedStudyPhase.composedPrompt { guidedPhasePrompt(for: $0) }
        }
        if let override = promptOverrides[preset],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        { // swiftlint:disable:this opening_brace
            return Self.clampedPrompt(override, maxChars: StudyPromptPresetID.maxCustomChars)
        }
        return preset.defaultPrompt
    }

    func setPromptText(_ text: String, for preset: StudyPromptPresetID) {
        let clamped = Self.clampedPrompt(text, maxChars: StudyPromptPresetID.maxCustomChars)
        let trimmed = clamped.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == preset.defaultPrompt.trimmingCharacters(in: .whitespacesAndNewlines) {
            promptOverrides.removeValue(forKey: preset)
        } else {
            promptOverrides[preset] = clamped
        }
        saveAISettings()
    }

    func resetPrompt(for preset: StudyPromptPresetID) {
        if preset == .guidedStudy {
            resetAllGuidedPhasePrompts()
            return
        }
        promptOverrides.removeValue(forKey: preset)
        userDefaults.removeObject(forKey: preset.defaultsKey)
    }

    func guidedPhasePrompt(for phase: GuidedStudyPhase) -> String {
        if let override = guidedPhaseOverrides[phase],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        { // swiftlint:disable:this opening_brace
            return Self.clampedPrompt(override, maxChars: GuidedStudyPhase.maxCustomChars)
        }
        return phase.defaultPrompt
    }

    func setGuidedPhasePrompt(_ text: String, for phase: GuidedStudyPhase) {
        let clamped = Self.clampedPrompt(text, maxChars: GuidedStudyPhase.maxCustomChars)
        let trimmed = clamped.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == phase.defaultPrompt.trimmingCharacters(in: .whitespacesAndNewlines) {
            guidedPhaseOverrides.removeValue(forKey: phase)
        } else {
            guidedPhaseOverrides[phase] = clamped
        }
        saveAISettings()
    }

    func resetGuidedPhasePrompt(for phase: GuidedStudyPhase) {
        guidedPhaseOverrides.removeValue(forKey: phase)
        userDefaults.removeObject(forKey: phase.defaultsKey)
    }

    func resetAllGuidedPhasePrompts() {
        guidedPhaseOverrides.removeAll()
        for phase in GuidedStudyPhase.allCases {
            userDefaults.removeObject(forKey: phase.defaultsKey)
        }
    }

    func loadPromptOverrides() {
        var loadedPrompts: [StudyPromptPresetID: String] = [:]
        for preset in StudyPromptPresetID.standardPresets {
            if let value = userDefaults.string(forKey: preset.defaultsKey),
               !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            { // swiftlint:disable:this opening_brace
                loadedPrompts[preset] = Self.clampedPrompt(value, maxChars: StudyPromptPresetID.maxCustomChars)
            }
        }
        promptOverrides = loadedPrompts
        var loadedPhases: [GuidedStudyPhase: String] = [:]
        for phase in GuidedStudyPhase.allCases {
            if let value = userDefaults.string(forKey: phase.defaultsKey),
               !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            { // swiftlint:disable:this opening_brace
                loadedPhases[phase] = Self.clampedPrompt(value, maxChars: GuidedStudyPhase.maxCustomChars)
            }
        }
        guidedPhaseOverrides = loadedPhases
    }

    private static func clampedPrompt(_ text: String, maxChars: Int) -> String {
        text.count > maxChars ? String(text.prefix(maxChars)) : text
    }
}
