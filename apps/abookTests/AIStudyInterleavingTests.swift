@testable import abook
import Foundation
import XCTest

extension AIStudyRegressionTests {
    func testAskAIDuringStopSettlementCannotDiscardUnsentDraftOrPassage() async throws {
        try keyStore.saveKey("sk-test", forProvider: "openai")
        settingsStore.recordConsent(forDestination: "https://api.openai.com/v1")
        let (book, vm) = try makeBookAndViewModel()
        defer { vm.teardown() }
        let bookKey = BookFormat.pdf.bookKey(slug: book.id)

        let passageA = PassageSelection(
            bookKey: bookKey,
            importId: book.importId.uuidString,
            unitIndex: 0,
            text: "Nội dung trang một."
        )
        let passageB = PassageSelection(
            bookKey: bookKey,
            importId: book.importId.uuidString,
            unitIndex: 0,
            text: "trang một"
        )
        controller.shouldSuspendSendTurn = true
        controller.nextSendResult = PiTurnResult(
            status: "unanswered",
            text: "",
            error: "aborted",
            reason: "pre_admission_aborted"
        )
        vm.draftText = "Nháp A"
        vm.attachedPassage = passageA
        let sendTask = Task { await vm.sendDraft() }
        while controller.sendTurnGate == nil {
            await Task.yield()
        }

        await vm.stopStreaming()
        // Reader calls requestAskAI while Stop is still settling -> MUST be ignored so unsent draft + passage restore
        vm.requestAskAI(passage: passageB)
        XCTAssertNil(vm.attachedPassage)

        controller.sendTurnGate?.resume()
        controller.sendTurnGate = nil
        await sendTask.value

        XCTAssertEqual(vm.draftText, "Nháp A")
        XCTAssertEqual(vm.attachedPassage, passageA)
    }

    func testStaleRefreshSessionsDoesNotReplaceNewlyCreatedGuardOnSession() async throws {
        try keyStore.saveKey("sk-test", forProvider: "openai")
        let (book, vm) = try makeBookAndViewModel()
        defer { vm.teardown() }
        let bookKey = BookFormat.pdf.bookKey(slug: book.id)

        let oldSession = StudySessionSummary(
            id: 9,
            bookKey: bookKey,
            importId: book.importId.uuidString,
            title: "Phiên cũ",
            createdAt: 9,
            lastActiveAt: 9,
            spoilerGuardEnabled: false,
            presetId: StudyPromptPresetID.qaTutor.rawValue,
            modelProvider: "openai",
            modelId: "gpt-4.1-mini",
            interruptedTurn: nil
        )
        controller.sessions = [oldSession]
        await vm.onPanelOpened()
        XCTAssertFalse(vm.spoilerGuardEnabled)

        // Start a refresh whose listSessions response captures only [oldSession], then create a new Guard-ON session
        controller.shouldSuspendListSessions = true
        let staleRefresh = Task { try? await vm.refreshSessions(selectFirstIfNeeded: true) }
        while controller.listSessionsGate == nil {
            await Task.yield()
        }

        await vm.createNewSession()
        let newSessionId = try XCTUnwrap(vm.selectedSessionId)
        XCTAssertNotEqual(newSessionId, 9)
        XCTAssertTrue(vm.spoilerGuardEnabled)

        // Release stale list response -> MUST NOT revert selectedSessionId to 9 or flip Spoiler Guard OFF
        controller.listSessionsGate?.resume()
        controller.listSessionsGate = nil
        await staleRefresh.value

        XCTAssertEqual(vm.selectedSessionId, newSessionId)
        XCTAssertTrue(vm.spoilerGuardEnabled)
    }

    func testStaleRefreshDoesNotDeselectImplicitFirstSendSession() async throws {
        try keyStore.saveKey("sk-test", forProvider: "openai")
        settingsStore.recordConsent(forDestination: "https://api.openai.com/v1")
        let (_, vm) = try makeBookAndViewModel()
        defer { vm.teardown() }

        // Start a refresh that returns an empty list, suspended while first Send creates session 100
        controller.shouldSuspendListSessions = true
        let staleRefresh = Task { try? await vm.refreshSessions(selectFirstIfNeeded: true) }
        while controller.listSessionsGate == nil {
            await Task.yield()
        }

        controller.shouldSuspendSendTurn = true
        vm.draftText = "Câu hỏi đầu tiên"
        let sendTask = Task { await vm.sendDraft() }
        while controller.sendTurnGate == nil {
            await Task.yield()
        }
        let createdId = try XCTUnwrap(vm.selectedSessionId)

        // Release stale empty list while Send is in flight -> MUST NOT clear selectedSessionId
        controller.listSessionsGate?.resume()
        controller.listSessionsGate = nil
        await staleRefresh.value
        XCTAssertEqual(vm.selectedSessionId, createdId)

        // Finish Send -> session remains selected after post-send refresh
        controller.sendTurnGate?.resume()
        controller.sendTurnGate = nil
        await sendTask.value
        XCTAssertEqual(vm.selectedSessionId, createdId)
    }

    func testPreAdmissionStopAfterBookOverwriteRestoresDraftWithoutReattachingStalePassage() async throws {
        try keyStore.saveKey("sk-test", forProvider: "openai")
        settingsStore.recordConsent(forDestination: "https://api.openai.com/v1")
        let center = NotificationCenter()
        let (book, vm) = try makeBookAndViewModel(center: center)
        defer { vm.teardown() }
        let bookKey = BookFormat.pdf.bookKey(slug: book.id)

        let passage = PassageSelection(
            bookKey: bookKey,
            importId: book.importId.uuidString,
            unitIndex: 0,
            text: "Nội dung trang một."
        )
        controller.shouldSuspendSendTurn = true
        controller.nextSendResult = PiTurnResult(
            status: "unanswered",
            text: "",
            error: "aborted",
            reason: "pre_admission_aborted"
        )
        vm.draftText = "Giữ lại chữ"
        vm.attachedPassage = passage
        let sendTask = Task { await vm.sendDraft() }
        while controller.sendTurnGate == nil {
            await Task.yield()
        }

        // Overwrite arrives while admission is suspended
        center.post(
            name: .abookLibraryDidChange,
            object: nil,
            userInfo: ["bookKey": bookKey, "action": "overwritten", "importId": UUID().uuidString]
        )
        controller.sendTurnGate?.resume()
        controller.sendTurnGate = nil
        await sendTask.value

        XCTAssertEqual(vm.draftText, "Giữ lại chữ")
        XCTAssertNil(vm.attachedPassage, "Must NOT reattach passage from overwritten revision")
    }
}
