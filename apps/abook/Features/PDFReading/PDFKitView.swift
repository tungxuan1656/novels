import PDFKit
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Cross-platform native `PDFView` wrapper preserving original page rendering
/// while matching app chrome background and handling page-space anchor restore & search landing.
struct PDFKitView {
    let document: PDFDocument
    let chromeBackgroundColor: Color
    let initialRestoreAnchor: (pageIndex: Int, verticalOffset: Double)?
    let navigationCommand: PDFNavigationCommand?
    let onRestoreCompleted: () -> Void
    let onViewportChanged: (Int, Double) -> Void
    let onSamplerChange: ((() -> (pageIndex: Int, verticalOffset: Double)?)?) -> Void
    var onSelectionChange: ((Int, String) -> Void)?
    var onNavigationCommandApplied: ((UUID) -> Void)?
}

@MainActor
final class PDFKitViewCoordinator: NSObject {
    weak var pdfView: PDFView?
    var onRestoreCompleted: () -> Void
    var onViewportChanged: (Int, Double) -> Void
    var onSelectionChange: ((Int, String) -> Void)?
    var onNavigationCommandApplied: ((UUID) -> Void)?
    var didPerformInitialRestore = false
    var pendingRestoreAnchor: (pageIndex: Int, verticalOffset: Double)?
    var lastHandledCommandID: UUID?
    private(set) var lastObservedViewSize: CGSize = .zero
    private(set) var preservedAnchor: (pageIndex: Int, verticalOffset: Double)?
    private var isPreservingResize = false
    private var anchorLockedUntilUserScroll = false
    private var settledScrollY: CGFloat?
    private var resizeGeneration = 0
    private var suppressNotifications = false
    private weak var programmaticSearchSelection: PDFSelection?
    private var observers: [NSObjectProtocol] = []
    private var hasAttachedScrollObserver = false
    #if os(iOS)
    private var scrollOffsetObservation: NSKeyValueObservation?
    private var boundsObservation: NSKeyValueObservation?
    #endif

    init(
        onRestoreCompleted: @escaping () -> Void,
        onViewportChanged: @escaping (Int, Double) -> Void
    ) {
        self.onRestoreCompleted = onRestoreCompleted
        self.onViewportChanged = onViewportChanged
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        #if os(iOS)
        scrollOffsetObservation?.invalidate()
        boundsObservation?.invalidate()
        #endif
    }

    func attach(to pdfView: PDFView) {
        self.pdfView = pdfView
        lastObservedViewSize = pdfView.bounds.size
        let center = NotificationCenter.default
        let pageObs = center.addObserver(
            forName: .PDFViewPageChanged,
            object: pdfView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.emitViewportIfReady() }
        }
        let visibleObs = center.addObserver(
            forName: .PDFViewVisiblePagesChanged,
            object: pdfView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.emitViewportIfReady() }
        }
        let selectionObs = center.addObserver(
            forName: .PDFViewSelectionChanged,
            object: pdfView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.emitUserSelectionIfValid() }
        }
        var registered = [pageObs, visibleObs, selectionObs]
        #if os(macOS)
        pdfView.postsFrameChangedNotifications = true
        let frameObs = center.addObserver(
            forName: NSView.frameDidChangeNotification,
            object: pdfView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleViewSizeChangeIfNeeded() }
        }
        registered.append(frameObs)
        #else
        boundsObservation = pdfView.observe(\.bounds, options: [.new]) { [weak self] _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.handleViewSizeChangeIfNeeded() }
            } else {
                Task { @MainActor [weak self] in self?.handleViewSizeChangeIfNeeded() }
            }
        }
        #endif
        observers = registered
        attachScrollObserverIfNeeded(in: pdfView)
    }

    func applyInitialRestoreIfReady() {
        guard !didPerformInitialRestore,
              let pdfView,
              let anchor = pendingRestoreAnchor,
              pdfView.bounds.width > 0,
              pdfView.bounds.height > 0
        else { return }
        attachScrollObserverIfNeeded(in: pdfView)
        didPerformInitialRestore = true
        pendingRestoreAnchor = nil
        lastObservedViewSize = pdfView.bounds.size
        preservedAnchor = anchor
        anchorLockedUntilUserScroll = true
        forceLayout(in: pdfView)
        jumpToAnchor(pageIndex: anchor.pageIndex, verticalOffset: anchor.verticalOffset, in: pdfView)
        settledScrollY = currentScrollOrigin(in: pdfView)?.y
        onRestoreCompleted()
    }

    func handleViewSizeChangeIfNeeded() {
        guard didPerformInitialRestore, let pdfView else { return }
        attachScrollObserverIfNeeded(in: pdfView)
        let currentSize = pdfView.bounds.size
        guard currentSize.width > 0, currentSize.height > 0 else { return }
        let widthChanged = abs(currentSize.width - lastObservedViewSize.width) > 0.5
        let heightChanged = abs(currentSize.height - lastObservedViewSize.height) > 0.5
        guard widthChanged || heightChanged else { return }

        lastObservedViewSize = currentSize
        guard let anchor = preservedAnchor else { return }
        resizeGeneration += 1
        let expectedGeneration = resizeGeneration
        isPreservingResize = true
        anchorLockedUntilUserScroll = true
        forceLayout(in: pdfView)
        jumpToAnchor(pageIndex: anchor.pageIndex, verticalOffset: anchor.verticalOffset, in: pdfView)
        settledScrollY = currentScrollOrigin(in: pdfView)?.y
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.resizeGeneration == expectedGeneration,
                  let pdfView = self.pdfView
            else { return }
            self.forceLayout(in: pdfView)
            self.jumpToAnchor(pageIndex: anchor.pageIndex, verticalOffset: anchor.verticalOffset, in: pdfView)
            self.settledScrollY = self.currentScrollOrigin(in: pdfView)?.y
            self.isPreservingResize = false
        }
    }

    func applyCommandIfNeeded(_ command: PDFNavigationCommand?, in pdfView: PDFView) {
        guard let command, command.id != lastHandledCommandID else { return }
        lastHandledCommandID = command.id
        // Cancel any pending deferred resize restore so newer explicit navigation wins.
        resizeGeneration += 1
        isPreservingResize = false
        anchorLockedUntilUserScroll = true
        forceLayout(in: pdfView)
        // swiftlint:disable switch_case_alignment
        switch command.action {
            case let .anchor(pageIndex, verticalOffset):
                programmaticSearchSelection = nil
                pdfView.currentSelection = nil
                onSelectionChange?(-1, "")
                preservedAnchor = (pageIndex, verticalOffset)
                jumpToAnchor(pageIndex: pageIndex, verticalOffset: verticalOffset, in: pdfView)
            case let .searchMatch(pageIndex, utf16Start, utf16Length):
                onSelectionChange?(-1, "")
                jumpToSearchMatch(pageIndex: pageIndex, utf16Start: utf16Start, utf16Length: utf16Length, in: pdfView)
                if let landed = sampleRawAnchor(in: pdfView) {
                    preservedAnchor = landed
                }
        }
        // swiftlint:enable switch_case_alignment
        settledScrollY = currentScrollOrigin(in: pdfView)?.y
        let appliedId = command.id
        DispatchQueue.main.async { [weak self] in self?.onNavigationCommandApplied?(appliedId) }
    }

    func sampleCurrentAnchor() -> (pageIndex: Int, verticalOffset: Double)? {
        if isPreservingResize || anchorLockedUntilUserScroll, let preservedAnchor {
            return preservedAnchor
        }
        guard let pdfView else { return nil }
        return sampleRawAnchor(in: pdfView)
    }

    func sampleLiveViewportAnchor() -> (pageIndex: Int, verticalOffset: Double)? {
        guard let pdfView else { return nil }
        return sampleRawAnchor(in: pdfView)
    }
}

private extension PDFKitViewCoordinator {
    func attachScrollObserverIfNeeded(in pdfView: PDFView) {
        guard !hasAttachedScrollObserver else { return }
        #if os(macOS)
        guard let scrollView = Self.findScrollView(in: pdfView) else { return }
        let clipView = scrollView.contentView
        clipView.postsBoundsChangedNotifications = true
        let scrollObs = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification,
            object: clipView,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.emitViewportIfReady() }
        }
        observers.append(scrollObs)
        hasAttachedScrollObserver = true
        #else
        guard let scrollView = Self.findScrollView(in: pdfView) else { return }
        scrollOffsetObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.emitViewportIfReady() }
            } else {
                Task { @MainActor [weak self] in self?.emitViewportIfReady() }
            }
        }
        hasAttachedScrollObserver = true
        #endif
    }

    func forceLayout(in pdfView: PDFView) {
        #if os(macOS)
        pdfView.layoutSubtreeIfNeeded()
        #else
        pdfView.layoutIfNeeded()
        #endif
    }

    func currentScrollOrigin(in pdfView: PDFView) -> CGPoint? {
        #if os(macOS)
        return Self.findScrollView(in: pdfView)?.contentView.bounds.origin
        #else
        return Self.findScrollView(in: pdfView)?.contentOffset
        #endif
    }

    #if os(macOS)
    static func findScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView {
            return scrollView
        }
        for subview in view.subviews {
            if let found = findScrollView(in: subview) {
                return found
            }
        }
        return nil
    }
    #else
    static func findScrollView(in view: UIView) -> UIScrollView? {
        if let scrollView = view as? UIScrollView {
            return scrollView
        }
        for subview in view.subviews {
            if let found = findScrollView(in: subview) {
                return found
            }
        }
        return nil
    }
    #endif

    func sampleRawAnchor(in pdfView: PDFView) -> (pageIndex: Int, verticalOffset: Double)? {
        guard let document = pdfView.document else { return nil }
        #if os(iOS)
        let topPointInView = CGPoint(x: pdfView.bounds.midX, y: pdfView.bounds.minY + 1)
        #else
        let topY = pdfView.isFlipped ? (pdfView.bounds.minY + 1) : (pdfView.bounds.maxY - 1)
        let topPointInView = CGPoint(x: pdfView.bounds.midX, y: topY)
        #endif
        if pdfView.bounds.width > 0, pdfView.bounds.height > 0 {
            if let page = pdfView.page(for: topPointInView, nearest: true) {
                let pageIndex = document.index(for: page)
                if pageIndex != NSNotFound {
                    let pointInPage = pdfView.convert(topPointInView, to: page)
                    let cropBox = page.bounds(for: .cropBox)
                    let fraction = PDFPageAnchorMath.verticalFraction(
                        for: pointInPage,
                        in: cropBox,
                        rotation: page.rotation
                    )
                    return (pageIndex, fraction)
                }
            }
        }
        guard let page = pdfView.currentPage else { return nil }
        let idx = document.index(for: page)
        return idx == NSNotFound ? nil : (idx, 0)
    }

    func emitViewportIfReady() {
        guard !suppressNotifications, !isPreservingResize, didPerformInitialRestore, let pdfView else { return }
        let size = pdfView.bounds.size
        if abs(size.width - lastObservedViewSize.width) > 0.5 || abs(size.height - lastObservedViewSize.height) > 0.5 {
            handleViewSizeChangeIfNeeded()
            return
        }
        if anchorLockedUntilUserScroll {
            if let settledScrollY, let current = currentScrollOrigin(in: pdfView) {
                guard abs(current.y - settledScrollY) > 1.0 else { return }
            }
            anchorLockedUntilUserScroll = false
            settledScrollY = nil
        }
        guard let anchor = sampleRawAnchor(in: pdfView) else { return }
        preservedAnchor = anchor
        onViewportChanged(anchor.pageIndex, anchor.verticalOffset)
    }

    func jumpToAnchor(pageIndex: Int, verticalOffset: Double, in pdfView: PDFView) {
        guard let document = pdfView.document, let page = document.page(at: pageIndex) else { return }
        let cropBox = page.bounds(for: .cropBox)
        let point = PDFPageAnchorMath.destinationPoint(
            in: cropBox,
            rotation: page.rotation,
            verticalFraction: verticalOffset
        )
        let destination = PDFDestination(page: page, at: point)
        suppressNotifications = true
        pdfView.go(to: destination)
        suppressNotifications = false
    }

    func jumpToSearchMatch(pageIndex: Int, utf16Start: Int, utf16Length: Int, in pdfView: PDFView) {
        guard let document = pdfView.document, let page = document.page(at: pageIndex) else { return }
        let range = NSRange(location: utf16Start, length: utf16Length)
        suppressNotifications = true
        if let selection = page.selection(for: range) {
            programmaticSearchSelection = selection
            pdfView.currentSelection = selection
            pdfView.go(to: selection)
        } else {
            programmaticSearchSelection = nil
            pdfView.currentSelection = nil
            pdfView.go(to: page)
        }
        suppressNotifications = false
    }

    func emitUserSelectionIfValid() {
        guard !suppressNotifications, let pdfView, let document = pdfView.document else { return }
        guard let selection = pdfView.currentSelection else {
            onSelectionChange?(-1, "")
            return
        }
        // Ignore programmatic search-match highlights (including PDFView copies) and reject multi-page selections.
        if let programmatic = programmaticSearchSelection, Self.matchesProgrammaticSelection(selection, programmatic) {
            return
        }
        programmaticSearchSelection = nil
        guard selection.pages.count == 1, let page = selection.pages.first else {
            onSelectionChange?(-1, "")
            return
        }
        let pageIndex = document.index(for: page)
        guard pageIndex != NSNotFound else {
            onSelectionChange?(-1, "")
            return
        }
        let trimmed = (selection.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let capped = trimmed.count > 2000 ? String(trimmed.prefix(2000)) : trimmed
        onSelectionChange?(pageIndex, capped)
    }

    static func matchesProgrammaticSelection(_ candidate: PDFSelection, _ programmatic: PDFSelection) -> Bool {
        if candidate === programmatic {
            return true
        }
        guard candidate.pages.count == programmatic.pages.count,
              candidate.pages.count == 1,
              candidate.pages.first === programmatic.pages.first
        else {
            return false
        }
        return candidate.string == programmatic.string
    }
}

#if os(iOS)
extension PDFKitView: UIViewRepresentable {
    func makeCoordinator() -> PDFKitViewCoordinator {
        let coordinator = PDFKitViewCoordinator(
            onRestoreCompleted: onRestoreCompleted,
            onViewportChanged: onViewportChanged
        )
        coordinator.onSelectionChange = onSelectionChange
        coordinator.onNavigationCommandApplied = onNavigationCommandApplied
        return coordinator
    }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.autoScales = true
        view.displaysPageBreaks = true
        view.backgroundColor = UIColor(chromeBackgroundColor)
        view.document = document
        context.coordinator.pendingRestoreAnchor = initialRestoreAnchor
        context.coordinator.attach(to: view)
        onSamplerChange { [weak coordinator = context.coordinator] in coordinator?.sampleCurrentAnchor() }
        DispatchQueue.main.async { context.coordinator.applyInitialRestoreIfReady() }
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        context.coordinator.onRestoreCompleted = onRestoreCompleted
        context.coordinator.onViewportChanged = onViewportChanged
        context.coordinator.onSelectionChange = onSelectionChange
        context.coordinator.onNavigationCommandApplied = onNavigationCommandApplied
        uiView.backgroundColor = UIColor(chromeBackgroundColor)
        if uiView.document !== document {
            uiView.document = document
        }
        if !context.coordinator.didPerformInitialRestore {
            DispatchQueue.main.async { context.coordinator.applyInitialRestoreIfReady() }
        } else {
            context.coordinator.handleViewSizeChangeIfNeeded()
        }
        context.coordinator.applyCommandIfNeeded(navigationCommand, in: uiView)
    }

    static func dismantleUIView(_ uiView: PDFView, coordinator: PDFKitViewCoordinator) {
        uiView.document = nil
    }
}
#else
extension PDFKitView: NSViewRepresentable {
    func makeCoordinator() -> PDFKitViewCoordinator {
        let coordinator = PDFKitViewCoordinator(
            onRestoreCompleted: onRestoreCompleted,
            onViewportChanged: onViewportChanged
        )
        coordinator.onSelectionChange = onSelectionChange
        coordinator.onNavigationCommandApplied = onNavigationCommandApplied
        return coordinator
    }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.autoScales = true
        view.displaysPageBreaks = true
        view.backgroundColor = NSColor(chromeBackgroundColor)
        view.document = document
        context.coordinator.pendingRestoreAnchor = initialRestoreAnchor
        context.coordinator.attach(to: view)
        onSamplerChange { [weak coordinator = context.coordinator] in coordinator?.sampleCurrentAnchor() }
        DispatchQueue.main.async { context.coordinator.applyInitialRestoreIfReady() }
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        context.coordinator.onRestoreCompleted = onRestoreCompleted
        context.coordinator.onViewportChanged = onViewportChanged
        context.coordinator.onSelectionChange = onSelectionChange
        context.coordinator.onNavigationCommandApplied = onNavigationCommandApplied
        nsView.backgroundColor = NSColor(chromeBackgroundColor)
        if nsView.document !== document {
            nsView.document = document
        }
        if !context.coordinator.didPerformInitialRestore {
            DispatchQueue.main.async { context.coordinator.applyInitialRestoreIfReady() }
        } else {
            context.coordinator.handleViewSizeChangeIfNeeded()
        }
        context.coordinator.applyCommandIfNeeded(navigationCommand, in: nsView)
    }

    static func dismantleNSView(_ nsView: PDFView, coordinator: PDFKitViewCoordinator) {
        nsView.document = nil
    }
}
#endif
