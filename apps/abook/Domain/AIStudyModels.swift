// swiftlint:disable switch_case_alignment trailing_comma
import Foundation

nonisolated enum AIProviderProtocol: String, Codable, CaseIterable, Sendable, Hashable {
    case openAICompletions = "openai-completions"

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try? container.decode(String.self)
        self = raw.flatMap(Self.init(rawValue:)) ?? .openAICompletions
    }
}

nonisolated enum AIAuthHeaderStyle: String, Codable, Sendable, Hashable {
    case bearer
    case none

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try? container.decode(String.self)
        if raw == Self.none.rawValue {
            self = .none
        } else {
            self = .bearer
        }
    }
}

nonisolated enum AIThinkingLevel: String, Codable, CaseIterable, Sendable, Identifiable, Hashable {
    case off
    case minimal
    case low
    case medium
    case high
    case xhigh

    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
            case .off:
                return String(localized: "ai.thinking.off", defaultValue: "Tắt")
            case .minimal:
                return String(localized: "ai.thinking.minimal", defaultValue: "Tối thiểu")
            case .low:
                return String(localized: "ai.thinking.low", defaultValue: "Thấp")
            case .medium:
                return String(localized: "ai.thinking.medium", defaultValue: "Trung bình")
            case .high:
                return String(localized: "ai.thinking.high", defaultValue: "Cao")
            case .xhigh:
                return String(localized: "ai.thinking.xhigh", defaultValue: "Rất cao")
        }
    }
}

nonisolated struct AIModelConfig: Codable, Equatable, Hashable, Sendable, Identifiable {
    let id: String
    var name: String
    var contextWindow: Int
    var maxTokens: Int
    var reasoning: Bool

    init(
        id: String,
        name: String? = nil,
        contextWindow: Int = 128_000,
        maxTokens: Int = 4096,
        reasoning: Bool = false
    ) {
        self.id = id
        self.name = name ?? id
        self.contextWindow = contextWindow
        self.maxTokens = maxTokens
        self.reasoning = reasoning
    }

    static func infersReasoningSupport(modelId: String) -> Bool {
        let lower = modelId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = lower.split(separator: "/").last.map(String.init) ?? lower
        let exactPrefixes = ["o1", "o3", "o4", "gpt-5", "qwq", "qwen3", "glm-z1", "glm-4.5", "gemini-2.5"]
        if exactPrefixes.contains(where: { base == $0 || base.hasPrefix("\($0)-") || base.hasPrefix("\($0):") }) {
            return true
        }
        let tokens = ["reasoner", "thinking", "-r1", ":r1", "claude-3-7", "claude-sonnet-4", "claude-opus-4"]
        return tokens.contains { lower.contains($0) }
    }

    var supportedThinkingLevels: [AIThinkingLevel] {
        guard reasoning else { return [.off] }
        let lower = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = lower.split(separator: "/").last.map(String.init) ?? lower
        if base == "gpt-5" || base.hasPrefix("gpt-5-") || base.hasPrefix("gpt-5.") {
            return [.off, .minimal, .low, .medium, .high, .xhigh]
        }
        return [.off, .low, .medium, .high]
    }

    func clampedThinkingLevel(_ requested: AIThinkingLevel) -> AIThinkingLevel {
        let supported = supportedThinkingLevels
        if supported.contains(requested) {
            return requested
        }
        if requested == .off || supported.count <= 1 {
            return .off
        }
        let all = AIThinkingLevel.allCases
        guard let requestedIdx = all.firstIndex(of: requested) else { return .off }
        for idx in requestedIdx ..< all.count where supported.contains(all[idx]) {
            return all[idx]
        }
        for idx in stride(from: requestedIdx - 1, through: 0, by: -1) where supported.contains(all[idx]) {
            return all[idx]
        }
        return .off
    }
}

/// Non-secret OpenAI-compatible provider configuration persisted in `UserDefaults`.
/// API keys are NEVER stored in this struct; they live exclusively in `KeychainService`.
nonisolated struct AIProviderConfig: Codable, Equatable, Hashable, Sendable, Identifiable {
    let id: String
    var name: String
    var baseUrl: String
    var protocolType: AIProviderProtocol
    var models: [AIModelConfig]
    var isBuiltIn: Bool
    var requiresAPIKey: Bool
    var authHeaderStyle: AIAuthHeaderStyle
    var useExactRequestURL: Bool

    init(
        id: String,
        name: String,
        baseUrl: String,
        protocolType: AIProviderProtocol = .openAICompletions,
        models: [AIModelConfig],
        isBuiltIn: Bool = false,
        requiresAPIKey: Bool = true,
        authHeaderStyle: AIAuthHeaderStyle = .bearer,
        useExactRequestURL: Bool = false
    ) {
        self.id = id
        self.name = name
        self.baseUrl = baseUrl
        self.protocolType = protocolType
        self.models = models
        self.isBuiltIn = isBuiltIn
        self.requiresAPIKey = requiresAPIKey
        self.authHeaderStyle = authHeaderStyle
        self.useExactRequestURL = useExactRequestURL
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case baseUrl
        case protocolType
        case models
        case isBuiltIn
        case requiresAPIKey
        case authHeaderStyle
        case useExactRequestURL
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        baseUrl = try container.decode(String.self, forKey: .baseUrl)
        protocolType = (try? container.decode(AIProviderProtocol.self, forKey: .protocolType)) ?? .openAICompletions
        models = try container.decode([AIModelConfig].self, forKey: .models)
        isBuiltIn = try container.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
        requiresAPIKey = try container.decodeIfPresent(Bool.self, forKey: .requiresAPIKey) ?? true
        authHeaderStyle = (try? container.decode(AIAuthHeaderStyle.self, forKey: .authHeaderStyle)) ?? .bearer
        useExactRequestURL = try container.decodeIfPresent(Bool.self, forKey: .useExactRequestURL) ?? false
    }

    static let builtInProviders: [AIProviderConfig] = [
        AIProviderConfig(
            id: "openai",
            name: "OpenAI",
            baseUrl: "https://api.openai.com/v1",
            protocolType: .openAICompletions,
            models: [
                AIModelConfig(id: "gpt-4.1-mini", name: "GPT-4.1 mini", contextWindow: 1_047_576, maxTokens: 16384),
                AIModelConfig(id: "gpt-4.1", name: "GPT-4.1", contextWindow: 1_047_576, maxTokens: 16384),
                AIModelConfig(
                    id: "o4-mini",
                    name: "o4-mini",
                    contextWindow: 200_000,
                    maxTokens: 16384,
                    reasoning: true
                ),
            ],
            isBuiltIn: true,
            requiresAPIKey: true,
            authHeaderStyle: .bearer,
            useExactRequestURL: false
        ),
    ]

    var resolvedEngineBaseURLString: String {
        if let resolved = try? AIProviderURLResolver.resolve(
            baseUrl: baseUrl,
            useExactRequestURL: useExactRequestURL
        ) {
            return resolved.engineBaseURL.absoluteString
        }
        return baseUrl.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var finalChatCompletionsURLString: String {
        AIProviderURLResolver.previewFinalRequestURL(baseUrl: baseUrl, useExactRequestURL: useExactRequestURL)
    }

    func toEngineDictionary() -> [String: Any] {
        [
            "id": id,
            "name": name,
            "baseUrl": resolvedEngineBaseURLString,
            "protocol": AIProviderProtocol.openAICompletions.rawValue,
            "useExactRequestURL": useExactRequestURL,
            "models": models.map { model -> [String: Any] in
                [
                    "id": model.id,
                    "name": model.name,
                    "contextWindow": model.contextWindow,
                    "maxTokens": model.maxTokens,
                    "reasoning": model.reasoning,
                    "supportedThinkingLevels": model.supportedThinkingLevels.map(\.rawValue),
                ]
            },
        ]
    }
}

nonisolated struct ActiveModelSelection: Codable, Equatable, Hashable, Sendable {
    var providerId: String
    var modelId: String
}

/// Three fixed user-editable prompt presets stored in `UserDefaults` with per-preset reset.
/// Native Spoiler Guard and tool safety rules are always injected outside editable text.
nonisolated enum StudyPromptPresetID: String, Codable, CaseIterable, Sendable, Identifiable {
    case qaTutor = "qa_tutor"
    case chapterAnalysis = "chapter_analysis"
    case mcqQuiz = "mcq_quiz"

    var id: String {
        rawValue
    }

    var displayName: String {
        switch self {
            case .qaTutor:
                return String(localized: "ai.preset.qaTutor", defaultValue: "Hỏi đáp & Gia sư")
            case .chapterAnalysis:
                return String(localized: "ai.preset.chapterAnalysis", defaultValue: "Phân tích chương")
            case .mcqQuiz:
                return String(localized: "ai.preset.mcqQuiz", defaultValue: "Tạo câu hỏi ôn tập")
        }
    }

    var shortName: String {
        switch self {
            case .qaTutor:
                return String(localized: "ai.preset.qaTutorShort", defaultValue: "Gia sư")
            case .chapterAnalysis:
                return String(localized: "ai.preset.chapterAnalysisShort", defaultValue: "Phân tích")
            case .mcqQuiz:
                return String(localized: "ai.preset.mcqQuizShort", defaultValue: "Trắc nghiệm")
        }
    }

    var defaultsKey: String {
        switch self {
            case .qaTutor: DefaultsKeys.aiPromptQaTutor
            case .chapterAnalysis: DefaultsKeys.aiPromptChapterAnalysis
            case .mcqQuiz: DefaultsKeys.aiPromptMcqQuiz
        }
    }

    var defaultPrompt: String {
        switch self {
            case .qaTutor:
                return """
                Trả lời câu hỏi của người đọc dựa trên nội dung thực tế trong sách, giải thích rõ ràng, \
                dẫn nguồn chương hoặc trang dưới dạng văn bản thuần, và gợi mở câu hỏi ôn tập khi phù hợp.
                """
            case .chapterAnalysis:
                return """
                Phân tích có cấu trúc cho chương hoặc phần hiện tại: luận điểm chính, thuật ngữ quan trọng, \
                mối liên hệ giữa các ý và 3–5 điểm cốt lõi cần ghi nhớ, kèm dẫn nguồn chương/trang.
                """
            case .mcqQuiz:
                return """
                Tạo 3–5 câu hỏi trắc nghiệm kiểm tra mức độ hiểu sâu nội dung đã đọc bằng công cụ \
                study_present_quiz, kèm giải thích ngắn gọn và dẫn nguồn chương/trang cho từng câu.
                """
        }
    }
}

nonisolated struct TurnBookContext: Equatable, Sendable {
    let format: BookFormat
    let slug: String
    let importId: String
    let spoilerGuardEnabled: Bool
    /// Committed reading unit index (`spineIndex` for EPUB, `pageIndex` for PDF).
    /// Un-committed search peeks MUST NOT advance this value.
    let maxAllowedUnit: Int

    var bookKey: String {
        "\(format.rawValue):\(slug)"
    }
}

/// Provenance-stamped passage selected by the reader for `"Hỏi AI"`.
/// Validated against committed Spoiler Guard bounds both on selection and again right before Send.
nonisolated struct PassageSelection: Equatable, Sendable {
    let bookKey: String
    let importId: String
    let unitIndex: Int
    let text: String
}

nonisolated struct TurnCapability: Equatable, Sendable {
    let generation: Int
    let turnId: String
    let providerId: String
    let capabilityToken: String
}

nonisolated struct StudyInterruptedTurn: Codable, Equatable, Sendable {
    let requestId: String
    let timestamp: Double
    let reason: String
}

nonisolated struct StudySessionSummary: Codable, Equatable, Identifiable, Sendable {
    let id: Int
    let bookKey: String
    let importId: String
    let title: String
    let createdAt: Double
    let lastActiveAt: Double?
    let spoilerGuardEnabled: Bool
    let presetId: String
    let modelProvider: String
    let modelId: String
    let interruptedTurn: StudyInterruptedTurn?
}

nonisolated struct StudyQuizQuestion: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let question: String
    let options: [String]
    let correctIndex: Int
    let explanation: String
    let citation: String?
}

nonisolated struct StudyQuizPresentation: Codable, Equatable, Identifiable, Sendable {
    let sessionId: Int
    let bookKey: String
    let quizId: String
    let questions: [StudyQuizQuestion]

    init(sessionId: Int, bookKey: String = "", quizId: String, questions: [StudyQuizQuestion]) {
        self.sessionId = sessionId
        self.bookKey = bookKey
        self.quizId = quizId
        self.questions = questions
    }

    var id: String {
        "\(sessionId)::\(quizId)"
    }
}

nonisolated enum StudyTranscriptItemKind: String, Codable, Sendable {
    case user
    case assistant
    case tool
    case compaction
}

nonisolated struct StudyTranscriptItem: Equatable, Identifiable, Sendable {
    let id: Int
    let kind: StudyTranscriptItemKind
    let text: String
    let thinking: String
    let toolName: String?
    let isError: Bool
    let errorMessage: String?
}

nonisolated enum PiEngineStreamEvent: Equatable, Sendable {
    case ready
    case textDelta(generation: Int, sessionId: Int, turnId: String, delta: String)
    case thinkingDelta(generation: Int, sessionId: Int, turnId: String, delta: String)
    case quizPresented(generation: Int, sessionId: Int, turnId: String, quiz: StudyQuizPresentation)
    case turnDone(generation: Int, sessionId: Int, turnId: String, text: String, error: String?)
    case turnAborted(generation: Int, sessionId: Int, turnId: String)
    case turnError(generation: Int, sessionId: Int, turnId: String, error: String)
}

// swiftlint:enable switch_case_alignment trailing_comma
