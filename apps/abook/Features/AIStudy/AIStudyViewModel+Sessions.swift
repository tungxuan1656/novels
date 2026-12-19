import Foundation

extension AIStudyViewModel {
    func refreshSessions(selectFirstIfNeeded: Bool, changedSessionId: Int? = nil) async throws {
        guard !isCreatingSession else { return }
        sessionListGeneration += 1
        let listGen = sessionListGeneration
        let hadSelectedSession = selectedSessionId != nil
        let previousSelected = selectedSession
        let filterKey: String? = isStandaloneMode ? nil : bookKey
        let loaded = try await coordinator.listSessions(bookKey: filterKey).filter { $0.kind == sessionKind }
        guard sessionListGeneration == listGen, !isCreatingSession else { return }

        if isStandaloneMode, let pinnedId = pinnedSessionId {
            await applyStandaloneRefresh(
                loaded: loaded,
                pinnedId: pinnedId,
                previousSelected: previousSelected,
                changedSessionId: changedSessionId
            )
            return
        }

        sessions = loaded.sorted { ($0.lastActiveAt ?? $0.createdAt) > ($1.lastActiveAt ?? $1.createdAt) }
        if let currentId = selectedSessionId,
           let updatedSelected = sessions.first(where: { $0.id == currentId })
        { // swiftlint:disable:this opening_brace
            if hasAttachmentChanged(previous: previousSelected, updated: updatedSelected) {
                invalidatePendingConsentAndPassages()
            }
            refreshAttachmentStatus()
            if shouldReloadTranscript(
                sessionId: currentId,
                changedSessionId: changedSessionId,
                previous: previousSelected,
                updated: updatedSelected
            ) {
                await loadTranscript(sessionId: currentId)
            }
        } else if selectFirstIfNeeded, let first = sessions.first {
            selectedSessionId = first.id
            loadedTranscriptSessionId = nil
            spoilerGuardEnabled = true
            refreshAttachmentStatus()
            await loadTranscript(sessionId: first.id)
        } else {
            selectedSessionId = nil
            invalidatePendingConsentAndPassages()
            clearLoadedSessionState(resetSpoiler: hadSelectedSession)
        }
    }

    private func applyStandaloneRefresh(
        loaded: [StudySessionSummary],
        pinnedId: Int,
        previousSelected: StudySessionSummary?,
        changedSessionId: Int?
    ) async {
        guard let pinned = loaded.first(where: { $0.id == pinnedId }) else {
            sessions = []
            selectedSessionId = nil
            invalidatePendingConsentAndPassages()
            clearLoadedSessionState(resetSpoiler: true)
            didDeletePinnedSession = true
            return
        }
        sessions = [pinned]
        selectedSessionId = pinned.id
        let attachmentsChanged = hasAttachmentChanged(previous: previousSelected, updated: pinned)
        if attachmentsChanged {
            invalidatePendingConsentAndPassages(preserveLearnPassage: true)
        }
        refreshAttachmentStatus()
        if attachmentsChanged, sessionKind == .learn {
            _ = validateAttachedPassage(attachedPassage, contexts: makeTurnContexts())
        }
        if shouldReloadTranscript(
            sessionId: pinned.id,
            changedSessionId: changedSessionId,
            previous: previousSelected,
            updated: pinned
        ) {
            await loadTranscript(sessionId: pinned.id)
        }
    }

    private func hasAttachmentChanged(previous: StudySessionSummary?, updated: StudySessionSummary) -> Bool {
        previous.map {
            $0.attachments != updated.attachments || $0.nextAttachmentAliasIndex != updated.nextAttachmentAliasIndex
        } ?? false
    }

    private func shouldReloadTranscript(
        sessionId: Int,
        changedSessionId: Int?,
        previous: StudySessionSummary?,
        updated: StudySessionSummary
    ) -> Bool {
        changedSessionId == nil
            || changedSessionId == sessionId
            || loadedTranscriptSessionId != sessionId
            || previous != updated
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
        let pending = unresolvedLearnDraftAdmission.flatMap { $0.sessionId == sessionId ? $0 : nil }
        do {
            let snap = try await coordinator.transcript(
                sessionId: sessionId,
                limit: Self.transcriptPageSize,
                beforeEntryId: nil,
                learnRequestId: pending?.requestId
            )
            guard transcriptLoadGeneration == gen, selectedSessionId == sessionId else { return }
            guard let session = snap.session else {
                if isStandaloneMode {
                    sessions = []
                    selectedSessionId = nil
                    didDeletePinnedSession = true
                }
                invalidatePendingConsentAndPassages()
                clearLoadedSessionState(resetSpoiler: true)
                return
            }
            let attachmentsChanged = hasAttachmentChanged(previous: selectedSession, updated: session)
            if let idx = sessions.firstIndex(where: { $0.id == session.id }) {
                sessions[idx] = session
                if attachmentsChanged {
                    invalidatePendingConsentAndPassages(preserveLearnPassage: true)
                }
            }
            replaceTranscriptItems(with: snap.items)
            quizzes = snap.quizzes
            pendingLiveQuizzes = []
            lessonProposals = snap.lessonProposals
            proposalSaveErrors = [:]
            refreshSavedProposalKeys()
            hasMoreOlderTranscript = snap.hasMoreOlder
            oldestTranscriptEntryId = snap.oldestEntryId
            isSessionInterrupted = snap.interrupted || (sessionKind != .learn && session.interruptedTurn != nil)
            if !isStreaming {
                spoilerGuardEnabled = session.spoilerGuardEnabled
            }
            refreshAttachmentStatus()
            reconcileLearnDraftAdmission(pending, admitted: snap.admittedLearnRequest)
            if attachmentsChanged, sessionKind == .learn {
                _ = validateAttachedPassage(attachedPassage, contexts: makeTurnContexts())
            }
            loadedTranscriptSessionId = sessionId
        } catch {
            guard transcriptLoadGeneration == gen else { return }
            loadedTranscriptSessionId = nil
            spoilerGuardEnabled = true
            errorMessage = error.localizedDescription
        }
    }

    private func replaceTranscriptItems(with items: [StudyTranscriptItem]) {
        if let pending = pendingChatMessage,
           items
           .contains(where: { $0.kind == .user && $0.id > (transcriptItems.last?.id ?? 0) && $0.text == pending.text })
        { // swiftlint:disable:this opening_brace
            pendingChatMessage = nil
        }
        transcriptItems = items
    }

    func reloadLearningTranscript() async {
        guard sessionKind == .learn, !isBusyForTurn else { return }
        await onPanelOpened()
    }

    private func reconcileLearnDraftAdmission(_ checked: LearnDraftSubmission?, admitted: Bool) {
        guard let checked, unresolvedLearnDraftAdmission?.requestId == checked.requestId else { return }
        unresolvedLearnDraftAdmission = nil
        if admitted {
            clearSubmittedLearnDraft(checked)
        }
    }

    func clearSubmittedLearnDraft(_ submitted: LearnDraftSubmission) {
        if draftText == submitted.text {
            draftText = ""
        }
        if attachedPassage == submitted.passage {
            attachedPassage = nil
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
        errorMessage = nil
        await performCreateNewSession(model: model)
        isCreatingSession = false
        await drainPendingSessionRefreshIfIdle()
    }

    private func performCreateNewSession(model: ActiveModelSelection) async {
        do {
            _ = try await coordinator.ensureStarted(providers: settingsStore.allProviders())
            guard !isBookDeleted, !isBookRevisionStale else {
                errorMessage = BookToolError.revisionMismatch.localizedDescription
                return
            }
            spoilerGuardEnabled = true
            let created = try await coordinator.createSession(
                context: makeTurnContexts(forSessionCreation: true).first,
                bookTitle: bookTitle,
                title: String(
                    localized: "conversations.defaultTitle",
                    defaultValue: "Phiên hội thoại \(sessions.count + 1)"
                ),
                presetId: .qaTutor,
                model: model
            )
            sessionListGeneration += 1
            transcriptLoadGeneration += 1
            isLoadingTranscript = false
            sessions.insert(created, at: 0)
            selectedSessionId = created.id
            loadedTranscriptSessionId = created.id
            spoilerGuardEnabled = created.spoilerGuardEnabled
            transcriptItems = []
            quizzes = []
            pendingLiveQuizzes = []
            lessonProposals = []
            savedProposalKeys = []
            proposalSaveErrors = [:]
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
        await drainPendingSessionRefreshIfIdle()
    }

    func clearLoadedSessionState(resetSpoiler: Bool) {
        unresolvedLearnDraftAdmission = nil
        loadedTranscriptSessionId = nil
        transcriptItems = []
        quizzes = []
        pendingLiveQuizzes = []
        lessonProposals = []
        savedProposalKeys = []
        proposalSaveErrors = [:]
        hasMoreOlderTranscript = false
        oldestTranscriptEntryId = nil
        isSessionInterrupted = false
        attachmentStatuses = []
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
                if self.sessionKind == .learn {
                    self.loadedTranscriptSessionId = nil
                    Task { await self.loadTranscript(sessionId: currentId) }
                } else {
                    self.isSessionInterrupted = snapshot.interruptedIds.contains(currentId)
                }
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
                self.libraryVersion += 1
                let attachedKeys = Set(self.selectedSession?.attachments.map(\.bookKey) ?? [])
                let matchesReaderBook = !self.isStandaloneMode && !self.bookKey.isEmpty && changedKey == self.bookKey
                let matchesAttachment = changedKey.map { attachedKeys.contains($0) } ?? false
                guard matchesReaderBook || matchesAttachment else { return }
                if action == "deleted" {
                    if matchesReaderBook {
                        self.isBookDeleted = true
                    }
                    if self.sessionKind != .learn, self.attachedPassage?.bookKey == changedKey {
                        self.attachedPassage = nil
                    }
                    if self.pendingSpoilerPassage?.bookKey == changedKey {
                        self.pendingSpoilerPassage = nil
                    }
                    self.refreshAttachmentStatus()
                } else if action == "overwritten" {
                    if matchesReaderBook, newImportId == nil || newImportId != self.currentImportId {
                        self.isBookRevisionStale = true
                    }
                    if self.sessionKind != .learn, let passage = self.attachedPassage,
                       passage.bookKey == changedKey,
                       newImportId == nil || newImportId != passage.importId
                    { // swiftlint:disable:this opening_brace
                        self.attachedPassage = nil
                    }
                    if let pending = self.pendingSpoilerPassage,
                       pending.bookKey == changedKey,
                       newImportId == nil || newImportId != pending.importId
                    { // swiftlint:disable:this opening_brace
                        self.pendingSpoilerPassage = nil
                    }
                    self.refreshAttachmentStatus()
                }
            }
        }
    }

    func invalidatePendingConsentAndPassages(preserveLearnPassage: Bool = false) {
        if !preserveLearnPassage || sessionKind != .learn {
            attachedPassage = nil
        }
        pendingSpoilerPassage = nil
        pendingConsentAction = nil
        pendingConsentAttachmentSignature = nil
        outboundConsentProvider = nil
        showOutboundConsentAlert = false
    }

    func drainPendingSessionRefreshIfIdle() async {
        guard pendingSessionRefresh,
              !isStreaming,
              !isBooting,
              !isCreatingSession,
              !isUpdatingAttachment
        else { return }
        pendingSessionRefresh = false
        let selectFirst = !isStandaloneMode && selectedSessionId == nil
        try? await refreshSessions(selectFirstIfNeeded: selectFirst)
    }

    func observeSessionChanges() {
        sessionsObserver = notificationCenter.addObserver(
            forName: .abookStudySessionsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let changedSessionId = notification.userInfo?["sessionId"] as? Int
            MainActor.assumeIsolated {
                guard let self,
                      self.hasOpenedPanel || self.loadedTranscriptSessionId != nil || !self.sessions.isEmpty
                else { return }
                if self.isStreaming || self.isBooting || self.isCreatingSession || self.isUpdatingAttachment {
                    // Never drop a sibling-window change while busy; drain once idle.
                    self.pendingSessionRefresh = true
                    return
                }
                if self.isStandaloneMode,
                   let changedSessionId,
                   changedSessionId != self.pinnedSessionId
                { // swiftlint:disable:this opening_brace
                    return
                }
                let selectFirst = !self.isStandaloneMode && self.selectedSessionId == nil
                Task {
                    try? await self.refreshSessions(
                        selectFirstIfNeeded: selectFirst,
                        changedSessionId: changedSessionId
                    )
                }
            }
        }
    }
}
