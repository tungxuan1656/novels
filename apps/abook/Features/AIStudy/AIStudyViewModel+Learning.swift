import Foundation

extension AIStudyViewModel {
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

    func turnMode(for action: PendingAISendAction) -> StudyTurnMode? {
        if sessionKind == .followUp {
            return .followUp
        }
        guard sessionKind == .learn else { return .chat }
        if case let .learnAnswer(answer) = action {
            return .learn(answer)
        }
        return .learn(nil)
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
