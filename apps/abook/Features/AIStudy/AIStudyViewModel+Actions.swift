import Foundation

extension AIStudyViewModel {
    var thinkingLevel: AIThinkingLevel {
        _ = configurationVersion
        return settingsStore.aiThinkingLevel
    }

    func setThinkingLevel(_ level: AIThinkingLevel) {
        settingsStore.aiThinkingLevel = level
        settingsStore.save()
        configurationVersion += 1
    }

    func requestAskAI(passage: PassageSelection) {
        guard !isStreaming, !isStandaloneMode else { return }
        errorMessage = nil
        guard passage.bookKey == bookKey, passage.importId == currentImportId else { return }
        let trimmed = passage.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let cleaned = PassageSelection(
            bookKey: passage.bookKey,
            importId: passage.importId,
            unitIndex: passage.unitIndex,
            text: trimmed
        )

        guard let context = makeTurnContext(forSessionCreation: true) else { return }
        let result = bookToolService.validatePassageSelection(
            context: context,
            unitIndex: cleaned.unitIndex,
            selectedText: cleaned.text
        )
        // swiftlint:disable switch_case_alignment
        switch result {
            case .allowed:
                attachedPassage = cleaned
                pendingSpoilerPassage = nil
            case .spoilerBlocked:
                pendingSpoilerPassage = cleaned
            case .witnessMismatch:
                errorMessage = String(
                    localized: "ai.error.passageMismatch",
                    defaultValue: "Đoạn trích không khớp với nội dung chương/trang hiện tại."
                )
            case .revisionMismatch:
                errorMessage = BookToolError.revisionMismatch.localizedDescription
        }
        // swiftlint:enable switch_case_alignment
    }

    func confirmUnlockSpoilerForPassage() {
        guard !isStreaming, let passage = pendingSpoilerPassage else { return }
        spoilerGuardEnabled = false
        pendingSpoilerPassage = nil
        guard let context = makeTurnContext(forSessionCreation: true) else { return }
        let result = bookToolService.validatePassageSelection(
            context: context,
            unitIndex: passage.unitIndex,
            selectedText: passage.text
        )
        // swiftlint:disable switch_case_alignment
        switch result {
            case .allowed:
                attachedPassage = passage
            case .spoilerBlocked:
                pendingSpoilerPassage = passage
            case .witnessMismatch:
                errorMessage = String(
                    localized: "ai.error.passageMismatch",
                    defaultValue: "Đoạn trích không khớp với nội dung chương/trang hiện tại."
                )
            case .revisionMismatch:
                errorMessage = BookToolError.revisionMismatch.localizedDescription
        }
        // swiftlint:enable switch_case_alignment
    }

    func cancelUnlockSpoilerForPassage() {
        pendingSpoilerPassage = nil
    }

    func removeAttachedPassage() {
        guard !isStreaming else { return }
        attachedPassage = nil
    }

    func sendDraft() async {
        await submitAction(.draft)
    }

    func retryInterruptedTurn() async {
        await submitAction(.continueInterrupted)
    }

    func dismissInterruptedBanner() {
        isSessionInterrupted = false
    }

    func acceptOutboundConsentAndContinue() async {
        guard let provider = outboundConsentProvider, let action = pendingConsentAction else {
            cancelOutboundConsent()
            return
        }
        guard pendingConsentAttachmentSignature == currentAttachmentSignature else {
            cancelOutboundConsent()
            return
        }
        settingsStore.recordConsent(forProvider: provider)
        showOutboundConsentAlert = false
        outboundConsentProvider = nil
        pendingConsentAction = nil
        pendingConsentAttachmentSignature = nil
        await submitAction(action)
    }

    func cancelOutboundConsent() {
        showOutboundConsentAlert = false
        outboundConsentProvider = nil
        pendingConsentAction = nil
        pendingConsentAttachmentSignature = nil
    }

    func stopStreaming() async {
        let stoppedGen = activeSendGeneration
        cancelledSendGeneration = stoppedGen
        await coordinator.stopTurn(ownerId: ownerId, sessionId: selectedSessionId)
        if activeSendGeneration == stoppedGen {
            streamingText = ""
            streamingThinking = ""
        }
    }

    func selectQuizOption(quizId: String, questionId: String, optionIndex: Int) {
        quizSelections["\(quizId)::\(questionId)"] = optionIndex
    }

    func selectedOption(quizId: String, questionId: String) -> Int? {
        quizSelections["\(quizId)::\(questionId)"]
    }

    func resetQuiz(_ quiz: StudyQuizPresentation) {
        for question in quiz.questions {
            quizSelections.removeValue(forKey: "\(quiz.id)::\(question.id)")
        }
    }

    func isProviderReady(_ provider: AIProviderConfig) -> Bool {
        guard !provider.models.isEmpty else { return false }
        if !provider.requiresAPIKey {
            return true
        }
        let key = try? keyStore.readKey(forProvider: provider.id)
        return !(key ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func fallbackModelForSessionCreation() -> ActiveModelSelection? {
        let provider = settingsStore.allProviders().first { !$0.models.isEmpty }
            ?? AIProviderConfig.builtInProviders.first
        guard let provider, let firstModel = provider.models.first else { return nil }
        return ActiveModelSelection(providerId: provider.id, modelId: firstModel.id)
    }

    func makeTurnContext(forSessionCreation: Bool = false) -> TurnBookContext? {
        if isStandaloneMode {
            guard let att = selectedSession?.primaryAttachment else { return nil }
            let unit = StudyAttachmentResolver.resolveCommittedUnit(
                for: att,
                epubRepository: epubRepository,
                pdfRepository: pdfRepository,
                progressStore: progressStore
            )
            return StudyAttachmentResolver.makeLiveTurnContext(
                for: att,
                spoilerGuardEnabled: spoilerGuardEnabled,
                committedUnit: unit
            )
        }
        if !forSessionCreation, let session = selectedSession, session.primaryAttachment == nil {
            return nil
        }
        return TurnBookContext(
            format: format,
            slug: slug,
            importId: currentImportId,
            spoilerGuardEnabled: spoilerGuardEnabled,
            maxAllowedUnit: committedSpoilerUnit,
            attachmentAlias: forSessionCreation ? nil : selectedSession?.primaryAttachment?.alias
        )
    }
}

private extension AIStudyViewModel {
    func submitAction(_ action: PendingAISendAction) async {
        guard !isStreaming,
              !isBooting,
              !isCreatingSession,
              !isUpdatingAttachment,
              isSelectedSessionTranscriptReady
        else { return }
        refreshAttachmentStatus()
        guard !isSelectedSessionReadOnly else {
            errorMessage = readOnlyStatusMessage
            return
        }
        guard let model = activeModelSelection, let provider = activeProvider, isProviderReady(provider) else {
            showSettingsSheet = true
            return
        }

        if action == .draft, !validateAttachedPassage(attachedPassage, context: makeTurnContext()) {
            return
        }
        if !settingsStore.hasConsented(toProvider: provider) {
            outboundConsentProvider = provider
            pendingConsentAction = action
            pendingConsentAttachmentSignature = currentAttachmentSignature
            showOutboundConsentAlert = true
            return
        }
        await executeSend(action: action, model: model, provider: provider)
    }

    var readOnlyStatusMessage: String {
        // swiftlint:disable switch_case_alignment
        switch activeAttachmentStatus {
            case .missingBook:
                return String(
                    localized: "ai.error.missingAttachedBook",
                    defaultValue: "Sách đính kèm không còn trên máy. Hãy gỡ đính kèm để tiếp tục trò chuyện."
                )
            case .repositoryError:
                return String(
                    localized: "ai.error.bookReadFailed",
                    defaultValue: "Không thể đọc sách đính kèm. Vui lòng thử lại sau."
                )
            case .staleRevision, .live, .none:
                return String(
                    localized: "ai.error.readOnlyRevision",
                    defaultValue: """
                    Phiên này thuộc bản sách cũ và chỉ có thể xem. Hãy cập nhật bản mới hoặc tạo phiên mới.
                    """
                )
        }
        // swiftlint:enable switch_case_alignment
    }

    func validateAttachedPassage(_ passage: PassageSelection?, context: TurnBookContext?) -> Bool {
        guard let passage else { return true }
        guard let context, passage.bookKey == context.bookKey, passage.importId == context.importId else {
            attachedPassage = nil
            errorMessage = BookToolError.revisionMismatch.localizedDescription
            return false
        }
        let result = bookToolService.validatePassageSelection(
            context: context,
            unitIndex: passage.unitIndex,
            selectedText: passage.text
        )
        // swiftlint:disable switch_case_alignment
        switch result {
            case .allowed:
                return true
            case .spoilerBlocked:
                pendingSpoilerPassage = passage
                return false
            case .witnessMismatch:
                attachedPassage = nil
                errorMessage = String(
                    localized: "ai.error.passageMismatch",
                    defaultValue: "Đoạn trích không khớp với nội dung chương/trang hiện tại."
                )
                return false
            case .revisionMismatch:
                attachedPassage = nil
                errorMessage = BookToolError.revisionMismatch.localizedDescription
                return false
        }
        // swiftlint:enable switch_case_alignment
    }

    func executeSend(action: PendingAISendAction, model: ActiveModelSelection, provider: AIProviderConfig) async {
        errorMessage = nil
        let previousDraft = draftText
        let previousPassage = attachedPassage
        let trimmedDraft = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        if action == .draft, trimmedDraft.isEmpty, previousPassage == nil {
            return
        }

        activeSendGeneration += 1
        let attemptGen = activeSendGeneration
        let admissionSignature = selectedSessionId == nil ? nil : currentAttachmentSignature
        isStreaming = true
        streamingText = ""
        streamingThinking = ""
        defer {
            if activeSendGeneration == attemptGen {
                isStreaming = false
                streamingText = ""
                streamingThinking = ""
            }
        }

        let didSend = await performSendAttempt(
            action: action,
            attemptGen: attemptGen,
            admissionSignature: admissionSignature,
            trimmedDraft: trimmedDraft,
            previousDraft: previousDraft,
            previousPassage: previousPassage,
            model: model,
            provider: provider
        )
        guard didSend, activeSendGeneration == attemptGen else { return }

        // Refresh sessions separately so a post-send refresh error never restores an already-sent draft.
        do {
            try await refreshSessions(selectFirstIfNeeded: false)
        } catch {
            if activeSendGeneration == attemptGen {
                errorMessage = error.localizedDescription
            }
        }
    }

    // swiftlint:disable:next function_parameter_count
    func performSendAttempt(
        action: PendingAISendAction,
        attemptGen: Int,
        admissionSignature: String?,
        trimmedDraft: String,
        previousDraft: String,
        previousPassage: PassageSelection?,
        model: ActiveModelSelection,
        provider: AIProviderConfig
    ) async -> Bool {
        do {
            _ = try await coordinator.ensureStarted(providers: settingsStore.allProviders())
            guard cancelledSendGeneration < attemptGen, activeSendGeneration == attemptGen else { return false }
            // The session/attachment the user approved must be unchanged through admission.
            if let admissionSignature, admissionSignature != currentAttachmentSignature {
                errorMessage = BookToolError.revisionMismatch.localizedDescription
                return false
            }
            guard !isSelectedSessionReadOnly, !isBookDeleted, !isBookRevisionStale else {
                errorMessage = BookToolError.revisionMismatch.localizedDescription
                return false
            }
            let context = makeTurnContext()
            if action == .draft, !validateAttachedPassage(previousPassage, context: context) {
                return false
            }
            let composedText = action == .draft ? composeUserPrompt(draft: trimmedDraft, passage: previousPassage) : nil
            let sessionId = try await resolveSessionIdForSend(context: context, model: model)
            let finalContext = makeTurnContext()
            if let admissionSignature, admissionSignature != currentAttachmentSignature {
                errorMessage = BookToolError.revisionMismatch.localizedDescription
                return false
            }
            guard cancelledSendGeneration < attemptGen, activeSendGeneration == attemptGen else { return false }
            guard let immutableSnapshot = verifyConsentedProviderSnapshot(for: provider, action: action) else {
                return false
            }
            if action == .draft {
                draftText = ""
                attachedPassage = nil
            }
            let result = try await coordinator.sendTurn(
                ownerId: ownerId,
                sessionId: sessionId,
                context: finalContext,
                text: composedText,
                continueInterrupted: action == .continueInterrupted,
                presetId: selectedPreset,
                presetPrompt: settingsStore.promptText(for: selectedPreset),
                model: model,
                provider: immutableSnapshot.provider,
                providers: immutableSnapshot.providers,
                thinkingLevel: settingsStore.aiThinkingLevel
            )
            handleCompletedSendResult(
                result,
                attemptGen: attemptGen,
                action: action,
                previousDraft: previousDraft,
                previousPassage: previousPassage
            )
            return result.reason != "pre_admission_aborted"
        } catch {
            if activeSendGeneration == attemptGen {
                restoreDraftIfEmpty(action: action, previousDraft: previousDraft, previousPassage: previousPassage)
                errorMessage = error.localizedDescription
            }
            return false
        }
    }

    func verifyConsentedProviderSnapshot(
        for originalProvider: AIProviderConfig,
        action: PendingAISendAction
    ) -> (provider: AIProviderConfig, providers: [AIProviderConfig])? {
        let providersSnapshot = settingsStore.allProviders()
        guard let liveProvider = providersSnapshot.first(where: { $0.id == originalProvider.id }) else {
            showSettingsSheet = true
            return nil
        }
        let originalKey = settingsStore.destinationKey(for: originalProvider)
        let liveKey = settingsStore.destinationKey(for: liveProvider)
        if liveKey != originalKey || !settingsStore.hasConsented(toProvider: liveProvider) {
            outboundConsentProvider = liveProvider
            pendingConsentAction = action
            pendingConsentAttachmentSignature = currentAttachmentSignature
            showOutboundConsentAlert = true
            return nil
        }
        return (liveProvider, providersSnapshot)
    }

    func handleCompletedSendResult(
        _ result: PiTurnResult,
        attemptGen: Int,
        action: PendingAISendAction,
        previousDraft: String,
        previousPassage: PassageSelection?
    ) {
        guard activeSendGeneration == attemptGen else { return }
        if result.reason == "pre_admission_aborted" {
            restoreDraftIfEmpty(action: action, previousDraft: previousDraft, previousPassage: previousPassage)
            return
        }
        if result.status != "done", result.reason != "aborted" {
            restoreDraftIfEmpty(action: action, previousDraft: previousDraft, previousPassage: previousPassage)
            errorMessage = (result.error?.isEmpty == false)
                ? result.error
                : String(localized: "ai.error.turnFailed", defaultValue: "Yêu cầu AI chưa hoàn tất. Vui lòng thử lại.")
            return
        }
        isSessionInterrupted = false
    }

    func restoreDraftIfEmpty(
        action: PendingAISendAction,
        previousDraft: String,
        previousPassage: PassageSelection?
    ) {
        guard action == .draft else { return }
        if draftText.isEmpty {
            draftText = previousDraft
        }
        if attachedPassage == nil,
           let previousPassage,
           !isBookDeleted,
           !isBookRevisionStale,
           previousPassage.bookKey == bookKey,
           previousPassage.importId == currentImportId
        { // swiftlint:disable:this opening_brace
            attachedPassage = previousPassage
        }
    }

    func resolveSessionIdForSend(context: TurnBookContext?, model: ActiveModelSelection) async throws -> Int {
        if let existingId = selectedSessionId {
            return existingId
        }
        let created = try await coordinator.createSession(
            context: context,
            bookTitle: bookTitle,
            title: String(localized: "ai.session.defaultTitle", defaultValue: "Phiên học \(sessions.count + 1)"),
            presetId: selectedPreset,
            model: model
        )
        sessionListGeneration += 1
        transcriptLoadGeneration += 1
        isLoadingTranscript = false
        sessions.insert(created, at: 0)
        selectedSessionId = created.id
        loadedTranscriptSessionId = created.id
        refreshAttachmentStatus()
        return created.id
    }

    func composeUserPrompt(draft: String, passage: PassageSelection?) -> String {
        guard let passage else { return draft }
        let unitLabel = format == .epub
            ? String(localized: "ai.passage.chapterUnit", defaultValue: "Chương \(passage.unitIndex + 1)")
            : String(localized: "ai.passage.pageUnit", defaultValue: "Trang \(passage.unitIndex + 1)")
        let quoteBlock = "> [\(unitLabel)] \(passage.text)"
        if draft.isEmpty {
            let defaultQuestion = String(
                localized: "ai.passage.defaultPrompt",
                defaultValue: "Hãy giải thích đoạn trích này."
            )
            return "\(quoteBlock)\n\n\(defaultQuestion)"
        }
        return "\(quoteBlock)\n\n\(draft)"
    }
}
