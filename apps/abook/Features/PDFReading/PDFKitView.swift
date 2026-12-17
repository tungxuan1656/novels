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
}

@MainActor
final class PDFKitViewCoordinator: NSObject {
    weak var pdfView: PDFView?
    var onRestoreCompleted: () -> Void
    var onViewportChanged: (Int, Double) -> Void
    var didPerformInitialRestore = false
    var pendingRestoreAnchor: (pageIndex: Int, verticalOffset: Double)?
    var lastHandledCommandID: UUID?
    private(set) var lastObservedViewSize: CGSize = .zero
    private(set) var preservedAnchor: (pageIndex: Int, verticalOffset: Double)?
    private var isPreservingResize = false
    private var suppressNotifications = false
    private var observers: [NSObjectProtocol] = []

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
        var registered = [pageObs, visibleObs]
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
        #endif
        observers = registered
    }

    func applyInitialRestoreIfReady() {
        guard !didPerformInitialRestore,
              let pdfView,
              let anchor = pendingRestoreAnchor,
              pdfView.bounds.width > 0,
              pdfView.bounds.height > 0
        else { return }
        didPerformInitialRestore = true
        pendingRestoreAnchor = nil
        lastObservedViewSize = pdfView.bounds.size
        preservedAnchor = anchor
        jumpToAnchor(pageIndex: anchor.pageIndex, verticalOffset: anchor.verticalOffset, in: pdfView)
        onRestoreCompleted()
    }

    func handleViewSizeChangeIfNeeded() {
        guard didPerformInitialRestore, let pdfView else { return }
        let currentSize = pdfView.bounds.size
        guard currentSize.width > 0, currentSize.height > 0 else { return }
        let widthChanged = abs(currentSize.width - lastObservedViewSize.width) > 0.5
        let heightChanged = abs(currentSize.height - lastObservedViewSize.height) > 0.5
        guard widthChanged || heightChanged else { return }

        lastObservedViewSize = currentSize
        guard let anchor = preservedAnchor else { return }
        isPreservingResize = true
        jumpToAnchor(pageIndex: anchor.pageIndex, verticalOffset: anchor.verticalOffset, in: pdfView)
        DispatchQueue.main.async { [weak self] in
            guard let self, let pdfView = self.pdfView else { return }
            self.jumpToAnchor(pageIndex: anchor.pageIndex, verticalOffset: anchor.verticalOffset, in: pdfView)
            self.isPreservingResize = false
        }
    }

    func applyCommandIfNeeded(_ command: PDFNavigationCommand?, in pdfView: PDFView) {
        guard let command, command.id != lastHandledCommandID else { return }
        lastHandledCommandID = command.id
        // swiftlint:disable switch_case_alignment
        switch command.action {
            case let .anchor(pageIndex, verticalOffset):
                pdfView.currentSelection = nil
                preservedAnchor = (pageIndex, verticalOffset)
                jumpToAnchor(pageIndex: pageIndex, verticalOffset: verticalOffset, in: pdfView)
            case let .searchMatch(pageIndex, utf16Start, utf16Length):
                jumpToSearchMatch(pageIndex: pageIndex, utf16Start: utf16Start, utf16Length: utf16Length, in: pdfView)
                if let landed = sampleRawAnchor(in: pdfView) {
                    preservedAnchor = landed
                }
        }
        // swiftlint:enable switch_case_alignment
    }

    func sampleCurrentAnchor() -> (pageIndex: Int, verticalOffset: Double)? {
        if isPreservingResize, let preservedAnchor {
            return preservedAnchor
        }
        guard let pdfView else { return nil }
        return sampleRawAnchor(in: pdfView)
    }

    private func sampleRawAnchor(in pdfView: PDFView) -> (pageIndex: Int, verticalOffset: Double)? {
        guard let document = pdfView.document,
              let destination = pdfView.currentDestination,
              let page = destination.page
        else {
            guard let document = pdfView.document, let page = pdfView.currentPage else { return nil }
            let idx = document.index(for: page)
            return idx == NSNotFound ? nil : (idx, 0)
        }
        let pageIndex = document.index(for: page)
        guard pageIndex != NSNotFound else { return nil }
        let cropBox = page.bounds(for: .cropBox)
        let fraction = PDFPageAnchorMath.verticalFraction(
            for: destination.point,
            in: cropBox,
            rotation: page.rotation
        )
        return (pageIndex, fraction)
    }

    private func emitViewportIfReady() {
        guard !suppressNotifications, !isPreservingResize, didPerformInitialRestore, let pdfView else { return }
        let size = pdfView.bounds.size
        if abs(size.width - lastObservedViewSize.width) > 0.5 || abs(size.height - lastObservedViewSize.height) > 0.5 {
            handleViewSizeChangeIfNeeded()
            return
        }
        guard let anchor = sampleRawAnchor(in: pdfView) else { return }
        preservedAnchor = anchor
        onViewportChanged(anchor.pageIndex, anchor.verticalOffset)
    }

    private func jumpToAnchor(pageIndex: Int, verticalOffset: Double, in pdfView: PDFView) {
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

    private func jumpToSearchMatch(pageIndex: Int, utf16Start: Int, utf16Length: Int, in pdfView: PDFView) {
        guard let document = pdfView.document, let page = document.page(at: pageIndex) else { return }
        let range = NSRange(location: utf16Start, length: utf16Length)
        suppressNotifications = true
        if let selection = page.selection(for: range) {
            pdfView.currentSelection = selection
            pdfView.go(to: selection)
        } else {
            pdfView.currentSelection = nil
            pdfView.go(to: page)
        }
        suppressNotifications = false
    }
}

#if os(iOS)
extension PDFKitView: UIViewRepresentable {
    func makeCoordinator() -> PDFKitViewCoordinator {
        PDFKitViewCoordinator(
            onRestoreCompleted: onRestoreCompleted,
            onViewportChanged: onViewportChanged
        )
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
        onSamplerChange { [weak coordinator = context.coordinator] in
            coordinator?.sampleCurrentAnchor()
        }
        DispatchQueue.main.async {
            context.coordinator.applyInitialRestoreIfReady()
        }
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        context.coordinator.onRestoreCompleted = onRestoreCompleted
        context.coordinator.onViewportChanged = onViewportChanged
        uiView.backgroundColor = UIColor(chromeBackgroundColor)
        if uiView.document !== document {
            uiView.document = document
        }
        if !context.coordinator.didPerformInitialRestore {
            DispatchQueue.main.async {
                context.coordinator.applyInitialRestoreIfReady()
            }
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
        PDFKitViewCoordinator(
            onRestoreCompleted: onRestoreCompleted,
            onViewportChanged: onViewportChanged
        )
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
        onSamplerChange { [weak coordinator = context.coordinator] in
            coordinator?.sampleCurrentAnchor()
        }
        DispatchQueue.main.async {
            context.coordinator.applyInitialRestoreIfReady()
        }
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        context.coordinator.onRestoreCompleted = onRestoreCompleted
        context.coordinator.onViewportChanged = onViewportChanged
        nsView.backgroundColor = NSColor(chromeBackgroundColor)
        if nsView.document !== document {
            nsView.document = document
        }
        if !context.coordinator.didPerformInitialRestore {
            DispatchQueue.main.async {
                context.coordinator.applyInitialRestoreIfReady()
            }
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
