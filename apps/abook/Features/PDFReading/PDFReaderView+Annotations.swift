import SwiftUI

extension PDFReaderView {
    var pdfAnnotationsSheet: some View {
        AnnotationsSheet(
            model: annotationsModel,
            bookTitle: viewModel.book?.title ?? "",
            format: .pdf,
            unitTitleProvider: { pdfUnitTitle(for: $0) },
            onJump: { jumpToPDFAnnotation($0) },
            onAskAI: { askAIFromPDFAnnotation($0) },
            onSaveNote: { savePDFNoteEditor() },
            onDelete: { deletePDFAnnotation($0) },
            onCopiedMarkdown: {
                toast?.show(
                    String(localized: "annotations.export.copied", defaultValue: "Đã sao chép Markdown"),
                    type: .success
                )
            },
            onClose: { showAnnotations = false }
        )
    }

    var pdfNoteEditorSheet: some View {
        AnnotationNoteEditorSheet(
            model: annotationsModel,
            onSave: { savePDFNoteEditor() },
            onDelete: { deletePDFAnnotation($0) },
            onAskAI: { askAIFromPDFAnnotation($0) },
            onCancel: { annotationsModel.dismissNoteEditor() }
        )
    }

    func ensureStudyViewModel() -> AIStudyViewModel? {
        if let existing = studyViewModel {
            return existing
        }
        guard let book = viewModel.book else { return nil }
        let vm = AIStudyViewModel(
            format: .pdf,
            slug: book.id,
            importId: book.importId.uuidString,
            bookTitle: book.title,
            committedSpoilerUnitProvider: { [weak viewModel] in
                viewModel?.committedSpoilerUnit ?? 0
            },
            settingsStore: settingsStore
        )
        studyViewModel = vm
        return vm
    }

    func handleAskAI(passage: PassageSelection) {
        clearPDFSelection()
        guard let vm = ensureStudyViewModel() else { return }
        vm.requestAskAI(passage: passage)
        showAIPanel = true
    }

    func loadAnnotationsIfReady() {
        guard let book = viewModel.book else { return }
        annotationsModel.load(format: .pdf, slug: book.id, importId: book.importId)
    }

    func handlePDFSelectionOutcome(_ outcome: PDFSelectionOutcome) {
        guard let book = viewModel.book else {
            selectedPassage = nil
            selectedLocator = nil
            selectionHint = nil
            return
        }
        // swiftlint:disable switch_case_alignment
        switch outcome {
            case .empty:
                selectedPassage = nil
                selectedLocator = nil
                selectionHint = nil
            case .crossPage:
                selectedPassage = nil
                selectedLocator = nil
                selectionHint = String(
                    localized: "annotations.pdf.crossPageHint",
                    defaultValue: "Chỉ hỗ trợ đánh dấu trong cùng 1 trang"
                )
            case let .nonContiguous(pageIndex, text):
                selectedPassage = PassageSelection(
                    bookKey: BookFormat.pdf.bookKey(slug: book.id),
                    importId: book.importId.uuidString,
                    unitIndex: pageIndex,
                    text: text
                )
                selectedLocator = nil
                selectionHint = String(
                    localized: "annotations.pdf.nonContiguousHint",
                    defaultValue: "Chỉ hỗ trợ đánh dấu đoạn văn liền mạch"
                )
            case let .valid(pageIndex, text, locator):
                selectedPassage = PassageSelection(
                    bookKey: BookFormat.pdf.bookKey(slug: book.id),
                    importId: book.importId.uuidString,
                    unitIndex: pageIndex,
                    text: text
                )
                selectedLocator = locator
                selectionHint = nil
        }
        // swiftlint:enable switch_case_alignment
    }

    func highlightSelectedPDFPassage() {
        guard let book = viewModel.book, let locator = selectedLocator else { return }
        let result = annotationsModel.highlightNow(
            format: .pdf,
            slug: book.id,
            importId: book.importId,
            locator: locator
        )
        // swiftlint:disable switch_case_alignment
        switch result {
            case .success(.created):
                clearPDFSelection()
                toast?.show(String(localized: "annotations.toast.saved", defaultValue: "Đã đánh dấu"), type: .success)
            case let .success(.existing(existing, _)):
                clearPDFSelection()
                annotationsModel.beginEdit(existing)
            case let .failure(error):
                toast?.show(error.localizedDescription, type: .error)
        }
        // swiftlint:enable switch_case_alignment
    }

    func beginNoteForSelectedPDFPassage() {
        guard let locator = selectedLocator else { return }
        annotationsModel.beginAddNote(for: locator)
    }

    func savePDFNoteEditor() {
        guard let book = viewModel.book else { return }
        if annotationsModel.saveNoteEditor(format: .pdf, slug: book.id, importId: book.importId) {
            clearPDFSelection()
        }
    }

    func deletePDFAnnotation(_ annotation: BookAnnotation) {
        guard let book = viewModel.book else { return }
        if let err = annotationsModel.delete(annotation, format: .pdf, slug: book.id, importId: book.importId) {
            toast?.show(err, type: .error)
        }
    }

    func jumpToPDFAnnotation(_ annotation: BookAnnotation) {
        showAnnotations = false
        let match = BookSearchMatch(
            id: "hl-\(annotation.id.uuidString)",
            sectionTitle: pdfUnitTitle(for: annotation.unitIndex),
            snippet: annotation.quote,
            matchUTF16Location: annotation.utf16Start,
            matchUTF16Length: annotation.utf16Length,
            target: .pdf(
                pageIndex: annotation.unitIndex,
                utf16Start: annotation.utf16Start,
                utf16Length: annotation.utf16Length,
                witness: annotation.witness
            )
        )
        viewModel.jumpToSearchMatch(match)
    }

    func askAIFromPDFAnnotation(_ annotation: BookAnnotation) {
        guard let book = viewModel.book else { return }
        annotationsModel.dismissNoteEditor()
        showAnnotations = false
        let passage = PassageSelection(
            bookKey: BookFormat.pdf.bookKey(slug: book.id),
            importId: book.importId.uuidString,
            unitIndex: annotation.unitIndex,
            text: annotation.quote,
            noteText: annotation.trimmedNote
        )
        handleAskAI(passage: passage)
    }

    func pdfUnitTitle(for pageIndex: Int) -> String {
        String(localized: "ai.sources.page", defaultValue: "Trang \(pageIndex + 1)")
    }

    func clearPDFSelection() {
        selectedPassage = nil
        selectedLocator = nil
        selectionHint = nil
        clearSelectionTrigger += 1
    }

    @ViewBuilder var pdfStudyLoopSheet: some View {
        if let book = viewModel.book {
            StudyLoopSheet(
                model: studyLoopModel,
                format: .pdf,
                slug: book.id,
                importId: book.importId,
                unitTitleProvider: { pdfUnitTitle(for: $0) },
                onOpenSourceUnit: { openPDFStudySource(unitIndex: $0) },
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
        studyLoopModel.load(format: .pdf, slug: book.id, importId: book.importId)
    }

    func openPDFStudySource(unitIndex: Int) {
        guard let book = viewModel.book else { return }
        let ref = StudySourceReference(
            bookKey: BookFormat.pdf.bookKey(slug: book.id),
            importId: book.importId.uuidString,
            unitIndex: unitIndex,
            title: pdfUnitTitle(for: unitIndex),
            bookTitle: book.title,
            format: .pdf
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

    func openPDFGuidedAI(passage: PassageSelection? = nil) {
        guard let book = viewModel.book else { return }
        let unitIndex = passage?.unitIndex ?? viewModel.currentPageIndex
        let unit = pdfUnitTitle(for: unitIndex)
        let goal = passage == nil
            ? String(localized: "learn.reader.unitGoal", defaultValue: "Giúp tôi học nội dung của \(unit).")
            : String(localized: "learn.reader.selectionGoal", defaultValue: "Giúp tôi học đoạn trích này.")
        Task {
            let created = await startLearningFromReader?(
                .pdf(book),
                LearnReaderGoal(
                    bookKey: BookFormat.pdf.bookKey(slug: book.id), importId: book.importId.uuidString,
                    text: goal, passage: passage, unitIndex: unitIndex
                )
            )
            if created == true, selectedPassage == passage {
                clearPDFSelection()
            }
        }
    }
}
