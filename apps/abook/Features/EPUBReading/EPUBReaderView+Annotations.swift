import SwiftUI

extension EPUBReaderView {
    var epubAnnotationsSheet: some View {
        AnnotationsSheet(
            model: annotationsModel,
            bookTitle: viewModel.book?.title ?? "",
            format: .epub,
            unitTitleProvider: { epubUnitTitle(for: $0) },
            onJump: { jumpToEPUBAnnotation($0) },
            onAskAI: { askAIFromEPUBAnnotation($0) },
            onSaveNote: { saveEPUBNoteEditor() },
            onDelete: { deleteEPUBAnnotation($0) },
            onCopiedMarkdown: {
                toast?.show(
                    String(localized: "annotations.export.copied", defaultValue: "Đã sao chép Markdown"),
                    type: .success
                )
            },
            onClose: { showAnnotations = false }
        )
    }

    var epubNoteEditorSheet: some View {
        AnnotationNoteEditorSheet(
            model: annotationsModel,
            onSave: { saveEPUBNoteEditor() },
            onDelete: { deleteEPUBAnnotation($0) },
            onAskAI: { askAIFromEPUBAnnotation($0) },
            onCancel: { annotationsModel.dismissNoteEditor() }
        )
    }

    func handleAskAI(passage: PassageSelection) {
        clearEPUBSelection()
        guard let vm = ensureStudyViewModel() else { return }
        vm.requestAskAI(passage: passage)
        showAIPanel = true
    }

    func ensureStudyViewModel() -> AIStudyViewModel? {
        if let existing = studyViewModel {
            return existing
        }
        guard let book = viewModel.book else { return nil }
        let vm = AIStudyViewModel(
            format: .epub, slug: book.id, importId: book.importId.uuidString, bookTitle: book.title,
            committedSpoilerUnitProvider: { [weak viewModel] in viewModel?.committedSpoilerUnit ?? 0 },
            settingsStore: settingsStore
        )
        studyViewModel = vm
        return vm
    }

    func loadAnnotationsIfReady() {
        guard let book = viewModel.book else { return }
        annotationsModel.load(format: .epub, slug: book.id, importId: book.importId)
    }

    func handleEPUBSelection(_ selection: EPUBTextSelection) {
        guard selection.generation == viewModel.loadGeneration, let book = viewModel.book else { return }
        let trimmed = selection.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            selectedPassage = nil
            selectedLocator = nil
        } else {
            selectedPassage = PassageSelection(
                bookKey: BookFormat.epub.bookKey(slug: book.id),
                importId: book.importId.uuidString,
                unitIndex: viewModel.spineIndex,
                text: trimmed
            )
            selectedLocator = selection.locator
        }
    }

    func handleEPUBHighlightTap(generation: Int, id: UUID) {
        guard generation == viewModel.loadGeneration else { return }
        if let existing = annotationsModel.annotations.first(where: { $0.id == id }) {
            annotationsModel.beginEdit(existing)
        }
    }

    func highlightSelectedEPUBPassage() {
        guard let book = viewModel.book, let locator = selectedLocator else { return }
        let result = annotationsModel.highlightNow(
            format: .epub,
            slug: book.id,
            importId: book.importId,
            locator: locator
        )
        // swiftlint:disable switch_case_alignment
        switch result {
            case .success(.created):
                clearEPUBSelection()
                toast?.show(String(localized: "annotations.toast.saved", defaultValue: "Đã đánh dấu"), type: .success)
            case let .success(.existing(existing, _)):
                clearEPUBSelection()
                annotationsModel.beginEdit(existing)
            case let .failure(error):
                toast?.show(error.localizedDescription, type: .error)
        }
        // swiftlint:enable switch_case_alignment
    }

    func beginNoteForSelectedEPUBPassage() {
        guard let locator = selectedLocator else { return }
        annotationsModel.beginAddNote(for: locator)
    }

    func saveEPUBNoteEditor() {
        guard let book = viewModel.book else { return }
        if annotationsModel.saveNoteEditor(format: .epub, slug: book.id, importId: book.importId) {
            clearEPUBSelection()
        }
    }

    func deleteEPUBAnnotation(_ annotation: BookAnnotation) {
        guard let book = viewModel.book else { return }
        if let err = annotationsModel.delete(annotation, format: .epub, slug: book.id, importId: book.importId) {
            toast?.show(err, type: .error)
        }
    }

    func jumpToEPUBAnnotation(_ annotation: BookAnnotation) {
        showAnnotations = false
        let match = BookSearchMatch(
            id: "hl-\(annotation.id.uuidString)",
            sectionTitle: epubUnitTitle(for: annotation.unitIndex),
            snippet: annotation.quote,
            matchUTF16Location: annotation.utf16Start,
            matchUTF16Length: annotation.utf16Length,
            target: .epub(
                spineIndex: annotation.unitIndex,
                utf16Start: annotation.utf16Start,
                utf16Length: annotation.utf16Length,
                witness: annotation.witness
            )
        )
        Task { await viewModel.jumpToSearchMatch(match) }
    }

    func askAIFromEPUBAnnotation(_ annotation: BookAnnotation) {
        guard let book = viewModel.book else { return }
        annotationsModel.dismissNoteEditor()
        showAnnotations = false
        let passage = PassageSelection(
            bookKey: BookFormat.epub.bookKey(slug: book.id),
            importId: book.importId.uuidString,
            unitIndex: annotation.unitIndex,
            text: annotation.quote,
            noteText: annotation.trimmedNote
        )
        handleAskAI(passage: passage)
    }

    func epubUnitTitle(for spineIndex: Int) -> String {
        guard let book = viewModel.book, book.spine.indices.contains(spineIndex) else {
            return String(localized: "ai.sources.chapter", defaultValue: "Chương \(spineIndex + 1)")
        }
        let title = book.spine[spineIndex].title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? "Chương \(spineIndex + 1)" : title
    }

    func clearEPUBSelection() {
        selectedPassage = nil
        selectedLocator = nil
        clearSelectionTrigger += 1
    }

    @ViewBuilder var epubStudyLoopSheet: some View {
        if let book = viewModel.book {
            StudyLoopSheet(
                model: studyLoopModel,
                format: .epub,
                slug: book.id,
                importId: book.importId,
                unitTitleProvider: { epubUnitTitle(for: $0) },
                onOpenSourceUnit: { openEPUBStudySource(unitIndex: $0) },
                onStartGuidedAI: {
                    startsGuidedLearnOnDismiss = true
                    showStudyLoop = false
                },
                onClose: { showStudyLoop = false }
            )
        }
    }

    func openSavedStudyLoop() {
        loadStudyLoopIfReady()
        showStudyLoop = studyLoopModel.hasSavedStudyLoop
    }

    func loadStudyLoopIfReady() {
        guard let book = viewModel.book else { return }
        studyLoopModel.load(format: .epub, slug: book.id, importId: book.importId)
    }

    func openEPUBStudySource(unitIndex: Int) {
        guard let book = viewModel.book else { return }
        let ref = StudySourceReference(
            bookKey: BookFormat.epub.bookKey(slug: book.id),
            importId: book.importId.uuidString,
            unitIndex: unitIndex,
            title: epubUnitTitle(for: unitIndex),
            bookTitle: book.title,
            format: .epub
        )
        guard let jump = StudyAttachmentResolver.resolveSourceJump(
            for: ref,
            epubRepository: FileEPUBRepository(),
            pdfRepository: FilePDFRepository()
        ) else {
            toast?.show(StudyLoopStoreError.revisionMismatch.localizedDescription, type: .error)
            return
        }
        showStudyLoop = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            openStudySource?(jump)
        }
    }

    func openEPUBGuidedAI(passage: PassageSelection? = nil) {
        guard let book = viewModel.book else { return }
        let unitIndex = passage?.unitIndex ?? viewModel.spineIndex
        let unit = unitIndex > viewModel.committedSpoilerUnit
            ? String(localized: "ai.sources.chapter", defaultValue: "Chương \(unitIndex + 1)")
            : epubUnitTitle(for: unitIndex)
        let goal = passage == nil
            ? String(localized: "learn.reader.unitGoal", defaultValue: "Giúp tôi học nội dung của \(unit).")
            : String(localized: "learn.reader.selectionGoal", defaultValue: "Giúp tôi học đoạn trích này.")
        Task {
            let created = await startLearningFromReader?(
                .epub(book),
                LearnReaderGoal(
                    bookKey: BookFormat.epub.bookKey(slug: book.id), importId: book.importId.uuidString,
                    text: goal, passage: passage, unitIndex: unitIndex
                )
            )
            if created == true, selectedPassage == passage {
                clearEPUBSelection()
            }
        }
    }
}
