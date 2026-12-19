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
            baseUrl: "https://api.openai.com",
            protocolType: .openAICompletions,
            models: [],
            isBuiltIn: false,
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
                ]
            },
        ]
    }
}

nonisolated struct ActiveModelSelection: Codable, Equatable, Hashable, Sendable {
    var providerId: String
    var modelId: String
}

/// Four fixed user-editable prompt presets stored in `UserDefaults` with per-preset reset.
/// Native Spoiler Guard and tool safety rules are always injected outside editable text.
nonisolated enum StudyPromptPresetID: String, Codable, CaseIterable, Sendable, Identifiable {
    static let maxCustomChars = 1500
    static let standardPresets: [StudyPromptPresetID] = [.qaTutor, .chapterAnalysis, .mcqQuiz]

    case qaTutor = "qa_tutor"
    case chapterAnalysis = "chapter_analysis"
    case mcqQuiz = "mcq_quiz"
    case guidedStudy = "guided_study"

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
            case .guidedStudy:
                return String(localized: "ai.preset.guidedStudy", defaultValue: "Học chủ động")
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
            case .guidedStudy:
                return String(localized: "ai.preset.guidedStudyShort", defaultValue: "Học sâu")
        }
    }

    var defaultsKey: String {
        switch self {
            case .qaTutor: DefaultsKeys.aiPromptQaTutor
            case .chapterAnalysis: DefaultsKeys.aiPromptChapterAnalysis
            case .mcqQuiz: DefaultsKeys.aiPromptMcqQuiz
            case .guidedStudy: DefaultsKeys.aiPromptGuidedStudy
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
            case .guidedStudy:
                return GuidedStudyPhase.composedPrompt { $0.defaultPrompt }
        }
    }
}

nonisolated struct BookAttachment: Codable, Equatable, Hashable, Sendable, Identifiable {
    static let maxPerConversation = 5
    let alias: String
    let bookKey: String
    let importId: String
    let title: String
    let spoilerGuardEnabled: Bool

    var id: String {
        alias
    }

    var format: BookFormat? {
        if bookKey.hasPrefix("epub:") {
            return .epub
        }
        if bookKey.hasPrefix("pdf:") {
            return .pdf
        }
        return nil
    }

    var slug: String? {
        guard let colon = bookKey.firstIndex(of: ":") else { return nil }
        let raw = String(bookKey[bookKey.index(after: colon)...])
        return raw.isEmpty ? nil : raw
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
    let attachmentAlias: String?
    let bookTitle: String

    init(
        format: BookFormat,
        slug: String,
        importId: String,
        spoilerGuardEnabled: Bool,
        maxAllowedUnit: Int,
        attachmentAlias: String? = nil,
        bookTitle: String = ""
    ) {
        self.format = format
        self.slug = slug
        self.importId = importId
        self.spoilerGuardEnabled = spoilerGuardEnabled
        self.maxAllowedUnit = maxAllowedUnit
        self.attachmentAlias = attachmentAlias
        self.bookTitle = bookTitle
    }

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
    var noteText: String?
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
    let kind: StudySessionKind
    let learning: LearningState?
    let learnSubmissionId: Int?
    let followUp: LearnFollowUpReference?
    let bookKey: String
    let importId: String
    let attachments: [BookAttachment]
    let nextAttachmentAliasIndex: Int
    let title: String
    let createdAt: Double
    let lastActiveAt: Double?
    let spoilerGuardEnabled: Bool
    let presetId: String
    let modelProvider: String
    let modelId: String
    let interruptedTurn: StudyInterruptedTurn?

    init(
        id: Int,
        bookKey: String,
        importId: String,
        attachments: [BookAttachment]? = nil,
        nextAttachmentAliasIndex: Int? = nil,
        title: String,
        createdAt: Double,
        lastActiveAt: Double?,
        spoilerGuardEnabled: Bool,
        presetId: String,
        modelProvider: String,
        modelId: String,
        interruptedTurn: StudyInterruptedTurn?,
        kind: StudySessionKind = .chat,
        learning: LearningState? = nil,
        learnSubmissionId: Int? = nil,
        followUp: LearnFollowUpReference? = nil
    ) {
        let resolvedAttachments: [BookAttachment] = if let attachments {
            attachments
        } else if !bookKey.isEmpty {
            [BookAttachment(
                alias: "b1", bookKey: bookKey, importId: importId, title: "", spoilerGuardEnabled: spoilerGuardEnabled
            )]
        } else {
            []
        }
        let resolvedNextIndex = nextAttachmentAliasIndex ??
            (resolvedAttachments.isEmpty ? 1 : resolvedAttachments.count + 1)
        self.id = id
        self.kind = kind
        self.learning = learning
        self.learnSubmissionId = learnSubmissionId
        self.followUp = followUp
        self.attachments = resolvedAttachments
        self.nextAttachmentAliasIndex = max(1, resolvedNextIndex)
        self.bookKey = resolvedAttachments.first?.bookKey ?? ""
        self.importId = resolvedAttachments.first?.importId ?? ""
        self.title = title
        self.createdAt = createdAt
        self.lastActiveAt = lastActiveAt
        self.spoilerGuardEnabled = resolvedAttachments.first?.spoilerGuardEnabled ?? spoilerGuardEnabled
        self.presetId = presetId
        self.modelProvider = modelProvider
        self.modelId = modelId
        self.interruptedTurn = interruptedTurn
    }

    var primaryAttachment: BookAttachment? {
        attachments.first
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
    let quizId: String?
    let quizPresented: Bool
    let quizDuplicate: Bool
    let lessonProposalId: String?
    let lessonPresented: Bool
    let lessonDuplicate: Bool
    let learnAnswerId: String?
    let sources: [StudySourceReference]

    init(
        id: Int,
        kind: StudyTranscriptItemKind,
        text: String,
        thinking: String,
        toolName: String?,
        isError: Bool,
        errorMessage: String?,
        quizId: String? = nil,
        quizPresented: Bool = false,
        quizDuplicate: Bool = false,
        lessonProposalId: String? = nil,
        lessonPresented: Bool = false,
        lessonDuplicate: Bool = false,
        learnAnswerId: String? = nil,
        sources: [StudySourceReference] = []
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.thinking = thinking
        self.toolName = toolName
        self.isError = isError
        self.errorMessage = errorMessage
        self.quizId = quizId
        self.quizPresented = quizPresented
        self.quizDuplicate = quizDuplicate
        self.lessonProposalId = lessonProposalId
        self.lessonPresented = lessonPresented
        self.lessonDuplicate = lessonDuplicate
        self.learnAnswerId = learnAnswerId
        self.sources = sources
    }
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
