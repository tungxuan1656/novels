import Foundation
import WebKit

/// Compact highlight payload sent to `EPUBWebView` for DOM `<mark>` painting.
/// Excludes `note` text so note-only edits never trigger DOM repaints.
nonisolated struct EPUBHighlightPaintItem: Equatable, Encodable, Sendable {
    let id: String
    let utf16Start: Int
    let utf16Length: Int
    let witness: String

    init(annotation: BookAnnotation) {
        id = annotation.id.uuidString
        utf16Start = annotation.utf16Start
        utf16Length = annotation.utf16Length
        witness = annotation.witness
    }
}

/// Rich selection payload emitted from the EPUB WebView bridge.
nonisolated struct EPUBTextSelection: Equatable, Sendable {
    let generation: Int
    let text: String
    let locator: AnnotationLocator?
}

let epubHighlightBridgeScript = """
  function buildProjectedMap() {
    let projectedPos = 0;
    let pendingSpace = false;
    const chunks = [];
    const runs = [];

    function flushPendingSpace() {
      if (!pendingSpace) { return; }
      pendingSpace = false;
      chunks.push(' ');
      projectedPos += 1;
    }

    function walk(node) {
      if (!node) { return; }
      if (node.nodeType === 1) {
        if (SEARCH_SKIP_TAGS.has(node.tagName)) { return; }
        const isBlock = SEARCH_BLOCK_TAGS.has(node.tagName);
        if (isBlock && projectedPos > 0) { pendingSpace = true; }
        for (let child = node.firstChild; child; child = child.nextSibling) {
          walk(child);
        }
        if (isBlock && projectedPos > 0) { pendingSpace = true; }
      } else if (node.nodeType === 3) {
        const s = node.nodeValue || '';
        let runStart = -1;
        for (let i = 0; i < s.length; i += 1) {
          const code = s.charCodeAt(i);
          if (isProjectionWhitespace(code)) {
            if (runStart >= 0) {
              const slice = s.slice(runStart, i);
              const projStart = projectedPos;
              chunks.push(slice);
              projectedPos += slice.length;
              runs.push({ node: node, rawStart: runStart, rawEnd: i, projStart: projStart, projEnd: projectedPos });
              runStart = -1;
            }
            if (projectedPos > 0) { pendingSpace = true; }
          } else {
            if (runStart < 0) {
              flushPendingSpace();
              runStart = i;
            }
          }
        }
        if (runStart >= 0) {
          const slice = s.slice(runStart);
          const projStart = projectedPos;
          chunks.push(slice);
          projectedPos += slice.length;
          runs.push({ node: node, rawStart: runStart, rawEnd: s.length, projStart: projStart, projEnd: projectedPos });
        }
      }
    }

    walk(document.body || document.documentElement);
    return { fullText: chunks.join(''), runs: runs };
  }

  function projectSelectionRange(range) {
    if (!range || range.collapsed) { return null; }
    const map = buildProjectedMap();
    let firstProj = Infinity;
    let lastProj = -1;

    for (let i = 0; i < map.runs.length; i += 1) {
      const r = map.runs[i];
      let endCmp = 0;
      let startCmp = 0;
      try {
        endCmp = range.comparePoint(r.node, r.rawEnd);
        if (endCmp < 0) { continue; }
        startCmp = range.comparePoint(r.node, r.rawStart);
        if (startCmp > 0) { break; }
      } catch (_) {
        continue;
      }
      const selRawStart = (r.node === range.startContainer) ? Math.max(r.rawStart, range.startOffset) : r.rawStart;
      const selRawEnd = (r.node === range.endContainer) ? Math.min(r.rawEnd, range.endOffset) : r.rawEnd;
      if (selRawStart < selRawEnd) {
        const pStart = r.projStart + (selRawStart - r.rawStart);
        const pEnd = r.projStart + (selRawEnd - r.rawStart);
        if (pStart < firstProj) { firstProj = pStart; }
        if (pEnd > lastProj) { lastProj = pEnd; }
      }
    }

    if (!Number.isFinite(firstProj) || lastProj <= firstProj) { return null; }
    const slice = map.fullText.slice(firstProj, lastProj);
    if (!slice || slice.trim().length === 0) { return null; }
    return {
      utf16Start: firstProj,
      utf16Length: lastProj - firstProj,
      witness: slice.slice(0, Math.min(slice.length, 64)),
      quote: slice.length > 2000 ? slice.slice(0, 2000) : slice
    };
  }

  function unwrapAppHighlights() {
    const marks = document.querySelectorAll('mark.abook-hl[data-hl-id]');
    if (!marks.length) { return; }
    const touchedParents = new Set();
    for (let i = 0; i < marks.length; i += 1) {
      const mark = marks[i];
      const parent = mark.parentNode;
      if (!parent) { continue; }
      while (mark.firstChild) {
        parent.insertBefore(mark.firstChild, mark);
      }
      parent.removeChild(mark);
      touchedParents.add(parent);
    }
    touchedParents.forEach(function(parent) {
      try { parent.normalize(); } catch (_) {}
    });
  }

  function applyHighlightsInternal(items) {
    unwrapAppHighlights();
    if (!Array.isArray(items) || items.length === 0) { return; }

    const map = buildProjectedMap();
    const sorted = items
      .filter(function(item) {
        return item && typeof item.id === 'string'
          && typeof item.utf16Start === 'number'
          && typeof item.utf16Length === 'number'
          && typeof item.witness === 'string'
          && item.utf16Start >= 0 && item.utf16Length > 0 && item.witness.length > 0
          && map.fullText.slice(item.utf16Start, item.utf16Start + item.witness.length) === item.witness;
      })
      .sort(function(a, b) { return a.utf16Start - b.utf16Start; });

    const nonOverlapping = [];
    let lastEnd = -1;
    for (let i = 0; i < sorted.length; i += 1) {
      const item = sorted[i];
      if (item.utf16Start < lastEnd) { continue; }
      nonOverlapping.push(item);
      lastEnd = item.utf16Start + item.utf16Length;
    }
    if (!nonOverlapping.length) { return; }

    const opsByNode = new Map();
    for (let i = 0; i < nonOverlapping.length; i += 1) {
      const hl = nonOverlapping[i];
      const hlStart = hl.utf16Start;
      const hlEnd = hl.utf16Start + hl.utf16Length;
      for (let j = 0; j < map.runs.length; j += 1) {
        const r = map.runs[j];
        if (r.projEnd <= hlStart) { continue; }
        if (r.projStart >= hlEnd) { break; }
        const overlapStart = Math.max(r.projStart, hlStart);
        const overlapEnd = Math.min(r.projEnd, hlEnd);
        if (overlapStart < overlapEnd) {
          const nodeVal = r.node.nodeValue || '';
          let rawStart = r.rawStart + (overlapStart - r.projStart);
          let rawEnd = r.rawStart + (overlapEnd - r.projStart);
          if (overlapStart === r.projStart && overlapStart > hlStart) {
            while (rawStart > 0 && isProjectionWhitespace(nodeVal.charCodeAt(rawStart - 1))) {
              rawStart -= 1;
            }
          }
          if (overlapEnd === r.projEnd && overlapEnd < hlEnd) {
            while (rawEnd < nodeVal.length && isProjectionWhitespace(nodeVal.charCodeAt(rawEnd))) {
              rawEnd += 1;
            }
          }
          let list = opsByNode.get(r.node);
          if (!list) {
            list = [];
            opsByNode.set(r.node, list);
          }
          list.push({ rawStart: rawStart, rawEnd: rawEnd, id: hl.id });
        }
      }
    }

    opsByNode.forEach(function(ops, textNode) {
      if (!textNode.parentNode) { return; }
      ops.sort(function(a, b) { return a.rawStart - b.rawStart; });
      const merged = [];
      for (let i = 0; i < ops.length; i += 1) {
        const op = ops[i];
        const prev = merged.length ? merged[merged.length - 1] : null;
        if (prev && prev.id === op.id && op.rawStart <= prev.rawEnd) {
          prev.rawEnd = Math.max(prev.rawEnd, op.rawEnd);
        } else {
          merged.push({ rawStart: op.rawStart, rawEnd: op.rawEnd, id: op.id });
        }
      }
      for (let i = merged.length - 1; i >= 0; i -= 1) {
        const op = merged[i];
        const len = textNode.nodeValue ? textNode.nodeValue.length : 0;
        if (op.rawStart < 0 || op.rawEnd > len || op.rawStart >= op.rawEnd) { continue; }
        let target = textNode;
        if (op.rawEnd < len) {
          target.splitText(op.rawEnd);
        }
        if (op.rawStart > 0) {
          target = target.splitText(op.rawStart);
        }
        const mark = document.createElement('mark');
        mark.className = 'abook-hl';
        mark.setAttribute('data-hl-id', op.id);
        target.parentNode.replaceChild(mark, target);
        mark.appendChild(target);
      }
    });
  }
"""

extension EPUBWebViewCoordinator {
    func syncHighlightState(state: EPUBWebRenderState, webView: WKWebView) {
        if state.clearSelectionTrigger != lastClearSelectionTrigger {
            lastClearSelectionTrigger = state.clearSelectionTrigger
            if readyGeneration == state.generation {
                webView.evaluateJavaScript(
                    "window.__abookBridge && window.__abookBridge.clearSelection();",
                    in: nil,
                    in: epubBridgeWorld
                ) { _ in }
            }
        }
        guard readyGeneration == state.generation else { return }
        if lastPaintedHighlightsGeneration != state.generation || lastPaintedHighlights != state.highlights {
            dispatchHighlights(state.highlights, generation: state.generation, in: webView)
        }
    }

    func dispatchHighlights(_ items: [EPUBHighlightPaintItem], generation: Int, in webView: WKWebView) {
        guard readyGeneration == generation, let encoded = jsonEncodedLiteral(items) else { return }
        lastPaintedHighlightsGeneration = generation
        lastPaintedHighlights = items
        webView.evaluateJavaScript(
            "window.__abookBridge && window.__abookBridge.applyHighlights(\(encoded));",
            in: nil,
            in: epubBridgeWorld
        ) { _ in }
    }

    func handleSelectionMessage(_ body: [String: Any], generation: Int) {
        guard generation == readyGeneration, let text = body["text"] as? String else { return }
        let locator: AnnotationLocator?
        if let start = body["utf16Start"] as? Int,
           let length = body["utf16Length"] as? Int,
           let witness = body["witness"] as? String,
           start >= 0, length > 0, !witness.isEmpty
        { // swiftlint:disable:this opening_brace
            locator = AnnotationLocator(
                unitIndex: currentSpineIndex,
                utf16Start: start,
                utf16Length: length,
                witness: witness,
                quote: text
            )
        } else {
            locator = nil
        }
        callbacks.onSelectionChange?(EPUBTextSelection(generation: generation, text: text, locator: locator))
    }
}
