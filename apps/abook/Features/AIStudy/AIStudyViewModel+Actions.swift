import Foundation

extension AIStudyViewModel {
    func requestAskAI(passage: PassageSelection) {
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

        let result = bookToolService.validatePassageSelection(
            context: makeTurnContext(),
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
        guard let passage = pendingSpoilerPassage else { return }
        spoilerGuardEnabled = false
        pendingSpoilerPassage = nil
        let result = bookToolService.validatePassageSelection(
            context: makeTurnContext(),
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
            showOutboundConsentAlert = false
            return
        }
        settingsStore.recordConsent(forDestination: provider.baseUrl)
        showOutboundConsentAlert = false
        outboundConsentProvider = nil
        pendingConsentAction = nil
        await submitAction(action)
    }

    func cancelOutboundConsent() {
        showOutboundConsentAlert = false
        outboundConsentProvider = nil
        pendingConsentAction = nil
    }

    func stopStreaming() async {
        guard let sessionId = selectedSessionId else { return }
        await coordinator.stopTurn(ownerId: ownerId, sessionId: sessionId)
        isStreaming = false
        streamingText = ""
        streamingThinking = ""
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
        if let firstBuiltIn = AIProviderConfig.builtInProviders.first,
           let firstModel = firstBuiltIn.models.first
        { // swiftlint:disable:this opening_brace
            return ActiveModelSelection(providerId: firstBuiltIn.id, modelId: firstModel.id)
        }
        return nil
    }

    func makeTurnContext() -> TurnBookContext {
        TurnBookContext(
            format: format,
            slug: slug,
            importId: currentImportId,
            spoilerGuardEnabled: spoilerGuardEnabled,
            maxAllowedUnit: committedSpoilerUnit
        )
    }

    func bindCoordinatorHandlers() {
        coordinator.registerEventHandler(ownerId: ownerId) { [weak self] event in
            guard let self else { return }
            // swiftlint:disable switch_case_alignment
            switch event {
                case let .textDelta(_, sessionId, _, delta) where sessionId == self.selectedSessionId:
                    self.streamingText += delta
                case let .thinkingDelta(_, sessionId, _, delta) where sessionId == self.selectedSessionId:
                    self.streamingThinking += delta
                case let .quizPresented(_, sessionId, _, quiz) where sessionId == self.selectedSessionId:
                    if !self.quizzes.contains(where: { $0.id == quiz.id }) {
                        self.quizzes.append(quiz)
                    }
                case let .turnError(_, sessionId, _, error) where sessionId == self.selectedSessionId:
                    self.errorMessage = error
                default:
                    break
            }
            // swiftlint:enable switch_case_alignment
        }

        coordinator.registerTerminationHandler(ownerId: ownerId) { [weak self] snapshot in
            guard let self else { return }
            self.isStreaming = false
            self.streamingText = ""
            self.streamingThinking = ""
            if let snapshot, let currentId = self.selectedSessionId {
                self.isSessionInterrupted = snapshot.interruptedIds.contains(currentId)
            } else if snapshot == nil {
                self.errorMessage = String(
                    localized: "ai.error.engineRestartFailed",
                    defaultValue: "Không thể khởi động lại công cụ AI. Vui lòng thử lại."
                )
            }
        }
    }

    func observeLibraryChanges() {
        libraryObserver = notificationCenter.addObserver(
            forName: .abookLibraryDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let changedKey = notification.userInfo?["bookKey"] as? String
            let action = notification.userInfo?["action"] as? String
            MainActor.assumeIsolated {
                guard let self, changedKey == self.bookKey else { return }
                if action == "deleted" {
                    self.isBookDeleted = true
                    self.attachedPassage = nil
                    self.sessions = []
                    self.selectedSessionId = nil
                    self.transcriptItems = []
                    self.quizzes = []
                } else if action == "overwritten" {
                    let newImportId = notification.userInfo?["importId"] as? String
                    if newImportId == nil || newImportId != self.currentImportId {
                        self.isBookRevisionStale = true
                        self.attachedPassage = nil
                        self.pendingSpoilerPassage = nil
                    }
                }
            }
        }
    }
}

private extension AIStudyViewModel {
    func submitAction(_ action: PendingAISendAction) async {
        guard !isStreaming, !isBooting else { return }
        guard !isSelectedSessionReadOnly else {
            errorMessage = String(
                localized: "ai.error.readOnlyRevision",
                defaultValue: "Phiên này thuộc bản sách cũ và chỉ có thể xem. Hãy tạo phiên mới."
            )
            return
        }
        guard let model = activeModelSelection, let provider = activeProvider, isProviderReady(provider) else {
            showSettingsSheet = true
            return
        }

        if action == .draft, !revalidateAttachedPassageBeforeSend() {
            return
        }
        if !settingsStore.hasConsented(toDestination: provider.baseUrl) {
            outboundConsentProvider = provider
            pendingConsentAction = action
            showOutboundConsentAlert = true
            return
        }
        await executeSend(action: action, model: model, provider: provider)
    }

    func revalidateAttachedPassageBeforeSend() -> Bool {
        guard let passage = attachedPassage else { return true }
        guard passage.bookKey == bookKey, passage.importId == currentImportId else {
            attachedPassage = nil
            errorMessage = BookToolError.revisionMismatch.localizedDescription
            return false
        }
        let result = bookToolService.validatePassageSelection(
            context: makeTurnContext(),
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
        let composedText: String?
        if action == .draft {
            let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty || attachedPassage != nil else { return }
            composedText = composeUserPrompt(draft: trimmed, passage: attachedPassage)
        } else {
            composedText = nil
        }

        isStreaming = true
        streamingText = ""
        streamingThinking = ""
        defer {
            isStreaming = false
            streamingText = ""
            streamingThinking = ""
        }

        do {
            _ = try await coordinator.ensureStarted(providers: settingsStore.allProviders())
            let context = makeTurnContext()
            let sessionId = try await resolveSessionIdForSend(context: context, model: model)
            if action == .draft {
                draftText = ""
                attachedPassage = nil
            }
            let result = try await coordinator.sendTurn(
                ownerId: ownerId,
                sessionId: sessionId,
                context: context,
                text: composedText,
                continueInterrupted: action == .continueInterrupted,
                presetId: selectedPreset,
                presetPrompt: settingsStore.promptText(for: selectedPreset),
                model: model,
                provider: provider,
                providers: settingsStore.allProviders()
            )
            if result.status != "done", result.reason != "aborted", let err = result.error, !err.isEmpty {
                errorMessage = err
            }
            isSessionInterrupted = false
            try await refreshSessions(selectFirstIfNeeded: false)
        } catch {
            if action == .draft, draftText.isEmpty {
                draftText = previousDraft
                attachedPassage = previousPassage
            }
            errorMessage = error.localizedDescription
        }
    }

    func resolveSessionIdForSend(context: TurnBookContext, model: ActiveModelSelection) async throws -> Int {
        if let existingId = selectedSessionId {
            return existingId
        }
        let created = try await coordinator.createSession(
            context: context,
            title: String(localized: "ai.session.defaultTitle", defaultValue: "Phiên học \(sessions.count + 1)"),
            presetId: selectedPreset,
            model: model
        )
        sessions.insert(created, at: 0)
        selectedSessionId = created.id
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
