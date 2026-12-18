import Foundation
import WebKit

struct EPUBContentsSelection: Equatable, Sendable {
    let id = UUID()
    let importId: UUID
    let spineIndex: Int
    let fragment: String?
}

nonisolated struct EPUBSearchOrigin: Equatable, Sendable {
    let spineIndex: Int
    let scrollProgress: Double
    let label: String
}

nonisolated struct EPUBSearchLocator: Equatable, Sendable, Encodable {
    let utf16Start: Int
    let utf16Length: Int
    let witness: String
}

nonisolated enum EPUBLandingAction: Equatable, Sendable {
    case progress(Double)
    case searchLocator(EPUBSearchLocator)
}

nonisolated struct EPUBLandingRequest: Equatable, Sendable {
    let id: UUID
    let action: EPUBLandingAction
}

private func jsTagListLiteral(_ tags: [String]) -> String {
    tags.map { "'\($0)'" }.joined(separator: ", ")
}

let epubSearchBridgeScript = """
  const SEARCH_SKIP_TAGS = new Set([\(jsTagListLiteral(EPUBTextProjection.skipTags))]);
  const SEARCH_BLOCK_TAGS = new Set([\(jsTagListLiteral(EPUBTextProjection.blockTags))]);

  function isProjectionWhitespace(code) {
    return (code >= 0x0009 && code <= 0x000D)
      || code === 0x0020 || code === 0x00A0 || code === 0x1680
      || (code >= 0x2000 && code <= 0x200A)
      || code === 0x2028 || code === 0x2029 || code === 0x202F
      || code === 0x205F || code === 0x3000 || code === 0xFEFF;
  }

  function scrollToProgressInternal(progress, behavior) {
    const doc = document.documentElement;
    const body = document.body;
    const scrollHeight = Math.max(doc ? doc.scrollHeight : 0, body ? body.scrollHeight : 0);
    const maxScroll = Math.max(0, scrollHeight - window.innerHeight);
    const clamped = Math.min(1, Math.max(0, progress || 0));
    window.scrollTo({ top: clamped * maxScroll, behavior: behavior });
  }

  function scrollToSearchLocator(locator, smooth) {
    if (!locator || typeof locator.utf16Start !== 'number'
        || typeof locator.utf16Length !== 'number'
        || typeof locator.witness !== 'string'
        || locator.utf16Start < 0 || locator.utf16Length <= 0 || locator.witness.length === 0) {
      return false;
    }
    const targetStart = locator.utf16Start;
    const targetEnd = targetStart + locator.utf16Length;
    const witness = locator.witness;
    const witnessEnd = targetStart + witness.length;
    const stopAt = Math.max(targetEnd, witnessEnd);

    let projectedPos = 0;
    let pendingSpace = false;
    let startNode = null;
    let startOffset = 0;
    let endNode = null;
    let endOffset = 0;
    let witnessPos = 0;
    let witnessMatched = true;
    let done = false;

    function checkWitnessUnit(code) {
      if (projectedPos >= targetStart && projectedPos < witnessEnd) {
        if (witness.charCodeAt(witnessPos) !== code) {
          witnessMatched = false;
          done = true;
          return;
        }
        witnessPos += 1;
      }
    }

    function flushPendingSpace() {
      if (!pendingSpace) { return; }
      pendingSpace = false;
      checkWitnessUnit(0x0020);
      projectedPos += 1;
      if (projectedPos >= stopAt) { done = true; }
    }

    function walk(node) {
      if (!node || done) { return; }
      if (node.nodeType === 1) {
        if (SEARCH_SKIP_TAGS.has(node.tagName)) { return; }
        const isBlock = SEARCH_BLOCK_TAGS.has(node.tagName);
        if (isBlock && projectedPos > 0) { pendingSpace = true; }
        for (let child = node.firstChild; child && !done; child = child.nextSibling) {
          walk(child);
        }
        if (isBlock && projectedPos > 0 && !done) { pendingSpace = true; }
      } else if (node.nodeType === 3) {
        const s = node.nodeValue || '';
        for (let i = 0; i < s.length && !done; i += 1) {
          const code = s.charCodeAt(i);
          if (isProjectionWhitespace(code)) {
            if (projectedPos > 0) { pendingSpace = true; }
            continue;
          }
          flushPendingSpace();
          if (done) { break; }
          checkWitnessUnit(code);
          if (done) { break; }
          if (projectedPos >= targetStart && projectedPos < targetEnd) {
            if (!startNode) {
              startNode = node;
              startOffset = i;
            }
            endNode = node;
            endOffset = i + 1;
          }
          projectedPos += 1;
          if (projectedPos >= stopAt) { done = true; }
        }
      }
    }

    walk(document.body || document.documentElement);

    if (!witnessMatched || witnessPos !== witness.length || !startNode || !endNode) {
      return false;
    }

    const startEnd = (startNode.nodeValue && startOffset + 1 < startNode.nodeValue.length
      && startNode.nodeValue.charCodeAt(startOffset) >= 0xD800
      && startNode.nodeValue.charCodeAt(startOffset) <= 0xDBFF)
      ? startOffset + 2 : startOffset + 1;
    const startRange = document.createRange();
    startRange.setStart(startNode, startOffset);
    startRange.setEnd(startNode, startEnd);
    const startRect = startRange.getBoundingClientRect();
    const parentEl = startNode.parentElement;
    const parentVis = parentEl ? window.getComputedStyle(parentEl).visibility : 'visible';
    if ((startRect.width === 0 && startRect.height === 0) || parentVis === 'hidden' || parentVis === 'collapse') {
      return false;
    }

    const range = document.createRange();
    range.setStart(startNode, startOffset);
    range.setEnd(endNode, endOffset);
    const rect = range.getBoundingClientRect();
    if (rect.width === 0 && rect.height === 0) {
      return false;
    }
    const targetTop = Math.max(0, window.scrollY + rect.top - window.innerHeight * 0.35);
    window.scrollTo({ top: targetTop, behavior: smooth ? 'smooth' : 'instant' });
    return true;
  }
"""

extension EPUBWebViewCoordinator {
    func jsonEncodedLiteral(_ value: some Encodable) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func syncDeferredRequests(
        previousSpineIndex: Int,
        previousGeneration: Int,
        state: EPUBWebRenderState,
        webView: WKWebView
    ) {
        if state.spineIndex != previousSpineIndex || state.generation != previousGeneration {
            pendingFragmentRequest = nil
            pendingLandingRequest = nil
        }

        if state.scrollToBottomTrigger != lastScrollToBottomTrigger {
            lastScrollToBottomTrigger = state.scrollToBottomTrigger
            if readyGeneration == state.generation {
                dispatchScrollToBottom(in: webView)
            } else {
                pendingScrollToBottomGeneration = state.generation
            }
        }

        if let fragmentRequest = state.fragmentRequest, fragmentRequest.id != lastFragmentRequestID {
            lastFragmentRequestID = fragmentRequest.id
            if readyGeneration == state.generation {
                dispatchScrollToFragment(fragmentRequest.fragment, in: webView)
            } else {
                pendingLandingRequest = nil
                pendingFragmentRequest = (state.generation, fragmentRequest.fragment)
            }
        }

        if let landingRequest = state.liveLandingRequest, landingRequest.id != lastLandingRequestID {
            lastLandingRequestID = landingRequest.id
            if readyGeneration == state.generation {
                dispatchLandingRequest(landingRequest, generation: state.generation, in: webView)
            } else {
                pendingFragmentRequest = nil
                pendingLandingRequest = (state.generation, landingRequest)
            }
        }
    }

    func flushDeferredRequestsOnReady(generation: Int, webView: WKWebView) {
        if pendingScrollToBottomGeneration == generation {
            pendingScrollToBottomGeneration = nil
            dispatchScrollToBottom(in: webView)
        }
        if let pending = pendingFragmentRequest, pending.generation == generation {
            pendingFragmentRequest = nil
            dispatchScrollToFragment(pending.fragment, in: webView)
        }
        if let pending = pendingLandingRequest, pending.generation == generation {
            pendingLandingRequest = nil
            dispatchLandingRequest(pending.request, generation: generation, in: webView)
        }
    }

    func dispatchLandingRequest(_ request: EPUBLandingRequest, generation: Int, in webView: WKWebView) {
        // swiftlint:disable switch_case_alignment
        switch request.action {
            case let .progress(progress):
                let clamped = min(max(0, progress), 1)
                let requestId = request.id
                webView.evaluateJavaScript(
                    "window.__abookBridge && window.__abookBridge.scrollToProgress(\(clamped));",
                    in: nil,
                    in: epubBridgeWorld
                ) { [weak self] _ in
                    guard let self, self.currentGeneration == generation else { return }
                    self.callbacks.onLandingCompleted?(requestId)
                }
            case let .searchLocator(locator):
                guard let encoded = jsonEncodedLiteral(locator) else {
                    callbacks.onSearchLocatorFailed?(generation)
                    return
                }
                webView.evaluateJavaScript(
                    "window.__abookBridge ? window.__abookBridge.scrollToLocator(\(encoded)) : false;",
                    in: nil,
                    in: epubBridgeWorld
                ) { [weak self] result in
                    guard let self, self.currentGeneration == generation else { return }
                    let mapped = (try? result.get() as? Bool) ?? false
                    if !mapped {
                        self.callbacks.onSearchLocatorFailed?(generation)
                    }
                }
        }
        // swiftlint:enable switch_case_alignment
    }
}

extension EPUBReaderViewModel {
    func jumpToSearchMatch(_ match: BookSearchMatch) async {
        guard case let .epub(targetSpineIndex, utf16Start, utf16Length, witness) = match.target,
              let book,
              book.spine.indices.contains(targetSpineIndex)
        else { return }

        if searchOrigin == nil {
            await flushLiveProgress()
            searchOrigin = EPUBSearchOrigin(
                spineIndex: spineIndex,
                scrollProgress: latestScrollProgress,
                label: originReturnLabel(for: book, spineIndex: spineIndex)
            )
        }
        pendingSourceReturnLandingId = nil

        let locator = EPUBSearchLocator(utf16Start: utf16Start, utf16Length: utf16Length, witness: witness)
        if targetSpineIndex == spineIndex {
            liveLandingRequest = EPUBLandingRequest(id: UUID(), action: .searchLocator(locator))
        } else {
            beginDocumentLoad(
                spineIndex: targetSpineIndex,
                restoreProgress: 0,
                restoreFragment: nil,
                restoreSearchLocator: locator
            )
        }
    }

    /// Non-persisting source peek for exact-revision AI source chips. Never writes progress or offers Stay.
    func peekSourceUnit(spineIndex target: Int, expectedImportId: UUID) {
        guard !isPreviewOnly,
              let book,
              book.importId == expectedImportId,
              book.spine.indices.contains(target)
        else { return }
        cancelPendingScrollSave()
        pendingSourceReturnLandingId = nil
        if searchOrigin == nil {
            searchOrigin = EPUBSearchOrigin(
                spineIndex: spineIndex,
                scrollProgress: latestScrollProgress,
                label: originReturnLabel(for: book, spineIndex: spineIndex)
            )
        }
        isSourcePeek = true
        if target == spineIndex {
            liveLandingRequest = EPUBLandingRequest(id: UUID(), action: .progress(0))
        } else {
            beginDocumentLoad(spineIndex: target, restoreProgress: 0, restoreFragment: nil)
        }
    }

    func returnToSearchOrigin() {
        guard let origin = searchOrigin, let book, book.spine.indices.contains(origin.spineIndex) else { return }
        let wasSourcePeek = isSourcePeek
        isSourcePeek = false
        searchOrigin = nil
        if origin.spineIndex == spineIndex {
            let clamped = min(max(0, origin.scrollProgress), 1)
            latestScrollProgress = clamped
            let request = EPUBLandingRequest(id: UUID(), action: .progress(clamped))
            if wasSourcePeek {
                // Keep write suppression armed until WebKit acknowledges the scroll-back landing.
                pendingSourceReturnLandingId = request.id
                liveLandingRequest = request
            } else {
                liveLandingRequest = request
                persistPosition(for: book, spineIndex: spineIndex, scrollProgress: clamped)
            }
            lastSavedProgress = clamped
            hasUnsavedScrollProgress = false
        } else {
            suppressNextReadyPersist = wasSourcePeek
            beginDocumentLoad(
                spineIndex: origin.spineIndex,
                restoreProgress: origin.scrollProgress,
                restoreFragment: nil
            )
        }
    }

    func confirmStayAtCurrentLocation() async {
        guard searchOrigin != nil, !isSourcePeek, !isPreviewOnly else { return }
        searchOrigin = nil
        pendingSourceReturnLandingId = nil
        lastSavedProgress = nil
        hasUnsavedScrollProgress = true
        await flushLiveProgress()
    }

    /// Commits an explicit TOC jump without flushing an unconfirmed search preview first.
    /// During an active AI source peek or cold preview, TOC navigation preserves the peek without persisting.
    func navigateFromTOC(spineIndex target: Int, fragment: String?) {
        guard let book, book.spine.indices.contains(target) else { return }
        let normalizedFragment = fragment.flatMap { $0.isEmpty ? nil : $0 }
        if isPreviewOnly || isSourcePeek {
            cancelPendingScrollSave()
            pendingRestoreSearchLocator = nil
            if target == spineIndex {
                if let normalizedFragment {
                    pendingRestoreFragment = normalizedFragment
                    scrollToFragmentRequest = (UUID(), normalizedFragment)
                } else {
                    liveLandingRequest = EPUBLandingRequest(id: UUID(), action: .progress(0))
                }
            } else {
                beginDocumentLoad(spineIndex: target, restoreProgress: 0, restoreFragment: normalizedFragment)
            }
            return
        }
        if target == spineIndex {
            let wasPeeking = isSearchPeeking
            searchOrigin = nil
            isSourcePeek = false
            pendingSourceReturnLandingId = nil
            pendingRestoreSearchLocator = nil
            liveLandingRequest = nil
            if wasPeeking {
                cancelPendingScrollSave()
            }
            if isRestoring, wasPeeking || normalizedFragment != nil {
                // Give the replacement TOC landing its own generation so any superseded
                // search locator ready message is ignored and the new landing commits on ready.
                beginDocumentLoad(spineIndex: target, restoreProgress: 0, restoreFragment: normalizedFragment)
                return
            }
            if let normalizedFragment {
                pendingRestoreFragment = normalizedFragment
                scrollToFragmentRequest = (UUID(), normalizedFragment)
            } else if wasPeeking {
                latestScrollProgress = 0
                liveLandingRequest = EPUBLandingRequest(id: UUID(), action: .progress(0))
                persistPosition(for: book, spineIndex: spineIndex, scrollProgress: 0)
                lastSavedProgress = 0
                hasUnsavedScrollProgress = false
            }
            return
        }
        // Flush while `isSearchPeeking` still protects the pre-search origin.
        flushProgress()
        searchOrigin = nil
        isSourcePeek = false
        beginDocumentLoad(spineIndex: target, restoreProgress: 0, restoreFragment: normalizedFragment)
    }

    private func originReturnLabel(for book: EPUBBook, spineIndex index: Int) -> String {
        let linear = book.linearSpineIndices
        if let linearPos = linear.firstIndex(of: index) {
            return "Ch.\(linearPos + 1)"
        }
        return "Mục \(index + 1)"
    }
}
