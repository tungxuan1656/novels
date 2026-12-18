import Foundation

extension AIStudyViewModel {
    func refreshSessions(selectFirstIfNeeded: Bool) async throws {
        guard !isCreatingSession else { return }
        sessionListGeneration += 1
        let listGen = sessionListGeneration
        let hadSelectedSession = selectedSessionId != nil
        let filterKey: String? = isStandaloneMode ? nil : bookKey
        let loaded = try await coordinator.listSessions(bookKey: filterKey)
        guard sessionListGeneration == listGen, !isCreatingSession else { return }

        if isStandaloneMode, let pinnedId = pinnedSessionId {
            if let pinned = loaded.first(where: { $0.id == pinnedId }) {
                sessions = [pinned]
                selectedSessionId = pinned.id
                refreshAttachmentStatus()
                await loadTranscript(sessionId: pinned.id)
            } else {
                clearLoadedSessionState(resetSpoiler: true)
            }
            return
        }

        sessions = loaded.sorted { ($0.lastActiveAt ?? $0.createdAt) > ($1.lastActiveAt ?? $1.createdAt) }
        if let currentId = selectedSessionId, sessions.contains(where: { $0.id == currentId }) {
            refreshAttachmentStatus()
            await loadTranscript(sessionId: currentId)
        } else if selectFirstIfNeeded, let first = sessions.first {
            selectedSessionId = first.id
            loadedTranscriptSessionId = nil
            spoilerGuardEnabled = true
            refreshAttachmentStatus()
            await loadTranscript(sessionId: first.id)
        } else {
            selectedSessionId = nil
            clearLoadedSessionState(resetSpoiler: hadSelectedSession)
        }
    }

    func selectSession(_ sessionId: Int) async {
        guard !isStandaloneMode, !isStreaming, !isCreatingSession, !isUpdatingAttachment else { return }
        selectedSessionId = sessionId
        loadedTranscriptSessionId = nil
        // Fail closed until the selected session's saved Spoiler Guard finishes loading.
        spoilerGuardEnabled = true
        errorMessage = nil
        refreshAttachmentStatus()
        await loadTranscript(sessionId: sessionId)
    }

    func loadTranscript(sessionId: Int) async {
        transcriptLoadGeneration += 1
        let gen = transcriptLoadGeneration
        isLoadingTranscript = true
        defer {
            if transcriptLoadGeneration == gen {
                isLoadingTranscript = false
            }
        }
        do {
            let snap = try await coordinator.transcript(
                sessionId: sessionId,
                limit: Self.transcriptPageSize,
                beforeEntryId: nil
            )
            guard transcriptLoadGeneration == gen, selectedSessionId == sessionId else { return }
            guard let session = snap.session else {
                clearLoadedSessionState(resetSpoiler: true)
                return
            }
            if let idx = sessions.firstIndex(where: { $0.id == session.id }) {
                sessions[idx] = session
            }
            transcriptItems = snap.items
            quizzes = snap.quizzes
            pendingLiveQuizzes = []
            hasMoreOlderTranscript = snap.hasMoreOlder
            oldestTranscriptEntryId = snap.oldestEntryId
            isSessionInterrupted = snap.interrupted || (session.interruptedTurn != nil)
            if !isStreaming {
                spoilerGuardEnabled = session.spoilerGuardEnabled
                if let preset = StudyPromptPresetID(rawValue: session.presetId) {
                    selectedPreset = preset
                }
            }
            refreshAttachmentStatus()
            loadedTranscriptSessionId = sessionId
        } catch {
            guard transcriptLoadGeneration == gen else { return }
            loadedTranscriptSessionId = nil
            spoilerGuardEnabled = true
            errorMessage = error.localizedDescription
        }
    }

    func createNewSession() async {
        guard !isStandaloneMode,
              !isStreaming,
              !isBooting,
              !isLoadingTranscript,
              !isCreatingSession,
              !isUpdatingAttachment,
              !isBookDeleted,
              !isBookRevisionStale
        else { return }
        guard let model = activeModelSelection ?? fallbackModelForSessionCreation() else {
            showSettingsSheet = true
            return
        }
        isCreatingSession = true
        defer { isCreatingSession = false }
        errorMessage = nil
        do {
            _ = try await coordinator.ensureStarted(providers: settingsStore.allProviders())
            guard !isBookDeleted, !isBookRevisionStale else {
                errorMessage = BookToolError.revisionMismatch.localizedDescription
                return
            }
            spoilerGuardEnabled = true
            let created = try await coordinator.createSession(
                context: makeTurnContext(forSessionCreation: true),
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
            spoilerGuardEnabled = created.spoilerGuardEnabled
            if let preset = StudyPromptPresetID(rawValue: created.presetId) {
                selectedPreset = preset
            }
            transcriptItems = []
            quizzes = []
            pendingLiveQuizzes = []
            hasMoreOlderTranscript = false
            oldestTranscriptEntryId = nil
            isSessionInterrupted = false
            refreshAttachmentStatus()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteSelectedSession() async {
        guard let sessionId = selectedSessionId, !isStreaming, !isCreatingSession, !isUpdatingAttachment else { return }
        errorMessage = nil
        do {
            try await coordinator.deleteSession(sessionId: sessionId)
            sessionListGeneration += 1
            sessions.removeAll { $0.id == sessionId }
            if isStandaloneMode {
                selectedSessionId = nil
                clearLoadedSessionState(resetSpoiler: true)
                didDeletePinnedSession = true
                return
            }
            selectedSessionId = sessions.first?.id
            loadedTranscriptSessionId = nil
            spoilerGuardEnabled = true
            refreshAttachmentStatus()
            if let nextId = selectedSessionId {
                await loadTranscript(sessionId: nextId)
            } else {
                clearLoadedSessionState(resetSpoiler: false)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func clearLoadedSessionState(resetSpoiler: Bool) {
        loadedTranscriptSessionId = nil
        transcriptItems = []
        quizzes = []
        pendingLiveQuizzes = []
        hasMoreOlderTranscript = false
        oldestTranscriptEntryId = nil
        isSessionInterrupted = false
        activeAttachmentStatus = .none
        if resetSpoiler {
            spoilerGuardEnabled = true
        }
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
                    if !self.quizzes.contains(where: { $0.id == quiz.id }),
                       !self.pendingLiveQuizzes.contains(where: { $0.id == quiz.id })
                    { // swiftlint:disable:this opening_brace
                        self.pendingLiveQuizzes.append(quiz)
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
            self.pendingLiveQuizzes = []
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
            let newImportId = notification.userInfo?["importId"] as? String
            MainActor.assumeIsolated {
                guard let self else { return }
                let relevantKey = self.bookKey
                guard !relevantKey.isEmpty, changedKey == relevantKey else { return }
                if action == "deleted" {
                    // Independent conversations survive book deletion: preserve sessions, transcript & quizzes.
                    if !self.isStandaloneMode {
                        self.isBookDeleted = true
                    }
                    self.attachedPassage = nil
                    self.pendingSpoilerPassage = nil
                    self.refreshAttachmentStatus()
                } else if action == "overwritten" {
                    if !self.isStandaloneMode, newImportId == nil || newImportId != self.currentImportId {
                        self.isBookRevisionStale = true
                        self.attachedPassage = nil
                        self.pendingSpoilerPassage = nil
                    }
                    self.refreshAttachmentStatus()
                }
            }
        }
    }

    func observeSessionChanges() {
        sessionsObserver = notificationCenter.addObserver(
            forName: .abookStudySessionsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,
                      !self.isStreaming,
                      !self.isBooting,
                      !self.isCreatingSession,
                      !self.isUpdatingAttachment,
                      self.loadedTranscriptSessionId != nil || !self.sessions.isEmpty
                else { return }
                Task { try? await self.refreshSessions(selectFirstIfNeeded: false) }
            }
        }
    }
}
