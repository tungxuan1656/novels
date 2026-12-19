import Foundation

extension AIStudyViewModel {
    var visibleLearnQuestion: LearningState.Question? {
        // Only a fresh snapshot can re-open a question after an ambiguous submission.
        guard sessionKind == .learn, !isStreaming, isSelectedSessionTranscriptReady else { return nil }
        return selectedSession?.learning?.pendingQuestion
    }

    var emptyPrompt: (title: String, subtitle: String) {
        if sessionKind == .learn {
            return (
                String(localized: "learn.empty.title", defaultValue: "Chưa có bài học"),
                String(
                    localized: "learn.empty.description",
                    defaultValue: "Chọn mục tiêu. AI sẽ hỏi từng câu và điều chỉnh theo câu trả lời."
                )
            )
        }
        if sessionKind == .followUp {
            return (
                String(localized: "learn.followUp.emptyTitle", defaultValue: "Hỏi thêm về bài học"),
                String(localized: "learn.followUp.emptySubtitle", defaultValue: "Nhập câu hỏi về phần giải thích này.")
            )
        }
        return (
            String(localized: "ai.empty.title", defaultValue: "Hỏi, trao đổi hoặc tìm hiểu sâu hơn cùng AI"),
            String(
                localized: "ai.empty.subtitle",
                defaultValue: "Bôi đen đoạn văn trong sách để chọn “Hỏi AI” hoặc nhập câu hỏi bên dưới."
            )
        )
    }

    func applyReaderGoal(_ goal: LearnReaderGoal) -> Bool {
        guard isSelectedSessionTranscriptReady, draftText.isEmpty, pendingSpoilerPassage == nil else { return false }
        if let passage = goal.passage {
            requestAskAI(passage: passage)
            if attachedPassage != nil {
                draftText = goal.text
            }
        } else {
            guard let context = makeTurnContexts().first(where: {
                $0.bookKey == goal.bookKey && $0.importId == goal.importId
            }) else {
                errorMessage = BookToolError.revisionMismatch.localizedDescription
                return false
            }
            if context.spoilerGuardEnabled, goal.unitIndex > context.maxAllowedUnit {
                return true
            }
            draftText = goal.text
        }
        return false
    }

    func unlockReaderUnit(_ goal: LearnReaderGoal) async {
        guard let attachment = selectedSession?.attachments.first(where: goal.matches) else {
            errorMessage = BookToolError.revisionMismatch.localizedDescription
            return
        }
        if attachment.spoilerGuardEnabled {
            guard await toggleSpoilerGuard(for: attachment, enabled: false) else { return }
        }
        if draftText.isEmpty {
            draftText = goal.text
        }
    }

    func openLearnFollowUp(entryId: Int) async -> StudySessionSummary? {
        guard sessionKind == .learn, !isStreaming, !isCreatingSession,
              let sessionId = selectedSessionId else { return nil }
        isCreatingSession = true
        defer {
            isCreatingSession = false
            if pendingSessionRefresh {
                Task { await drainPendingSessionRefreshIfIdle() }
            }
        }
        do {
            let reference = LearnFollowUpReference(sessionId: sessionId, entryId: entryId)
            let sessions = try await coordinator.listSessions(bookKey: nil)
            if let existing = sessions.first(where: { $0.followUp == reference }) {
                return existing
            }
            guard !isSelectedSessionReadOnly else {
                errorMessage = readOnlyStatusMessage
                return nil
            }
            guard let model = activeModelSelection ?? fallbackModelForSessionCreation() else {
                showSettingsSheet = true
                return nil
            }
            return try await coordinator.createSession(
                context: nil,
                title: String(localized: "learn.followUp", defaultValue: "Hỏi thêm về đoạn này"),
                presetId: .qaTutor,
                model: model,
                kind: .followUp,
                followUp: reference
            )
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func turnMode(for action: PendingAISendAction, requestId: String) -> StudyTurnMode? {
        if sessionKind == .followUp {
            return .followUp
        }
        guard sessionKind == .learn else { return .chat }
        if case let .learnAnswer(answer) = action {
            return .learn(answer, requestId: requestId)
        }
        return .learn(nil, requestId: requestId)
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
}
