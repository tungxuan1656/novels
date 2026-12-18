import Foundation
import WebKit

struct EPUBWebRenderState {
    let chapterURL: URL?
    let spineIndex: Int
    let generation: Int
    let css: String
    let restoreProgress: Double
    let restoreFragment: String?
    var restoreSearchLocator: EPUBSearchLocator?
    let scrollToBottomTrigger: Int
    let fragmentRequest: (id: UUID, fragment: String)?
    var liveLandingRequest: EPUBLandingRequest?
    var highlights: [EPUBHighlightPaintItem] = []
    var clearSelectionTrigger: Int = 0
}

typealias EPUBProgressSampler = @MainActor () async -> (generation: Int, progress: Double)?

struct EPUBWebCallbacks {
    let onReady: (Int, Double) -> Void
    let onScroll: (Int, Double) -> Void
    let onSwipeBlockedChange: (Int, Bool) -> Void
    let onNavigateInternal: (Int, String?) -> Void
    let onLoadFailed: (Int, String) -> Void
    var onSamplerChange: ((EPUBProgressSampler?) -> Void)?
    var onSearchLocatorFailed: ((Int) -> Void)?
    var onSelectionChange: ((EPUBTextSelection) -> Void)?
    var onHighlightTap: ((Int, UUID) -> Void)?
}

let epubBridgeWorld = WKContentWorld.world(name: "com.tungxuan.abook.epubBridge")

nonisolated enum EPUBOfflineContentRules {
    static let identifier = "com.tungxuan.abook.epubOfflineBlock.v1"

    /// Blocks outbound network subresources and child-frame documents while allowing
    /// user-tapped top-level `http`/`https` links to reach `WKNavigationDelegate` and open the system browser.
    /// Uses separate rules per scheme because WebKit Content Blocker regexes forbid `|` disjunctions.
    static let rulesJSON = """
    [
      {
        "trigger": {
          "url-filter": "^https?://",
          "resource-type": [
            "image",
            "style-sheet",
            "script",
            "font",
            "raw",
            "svg-document",
            "media",
            "popup",
            "ping",
            "fetch",
            "websocket",
            "other"
          ]
        },
        "action": { "type": "block" }
      },
      {
        "trigger": {
          "url-filter": "^wss?://",
          "resource-type": ["raw", "fetch", "websocket", "other"]
        },
        "action": { "type": "block" }
      },
      {
        "trigger": {
          "url-filter": "^ftp://",
          "resource-type": [
            "image",
            "style-sheet",
            "script",
            "font",
            "raw",
            "svg-document",
            "media",
            "popup",
            "ping",
            "fetch",
            "websocket",
            "other"
          ]
        },
        "action": { "type": "block" }
      },
      {
        "trigger": {
          "url-filter": "^https?://",
          "resource-type": ["document"],
          "load-context": ["child-frame"]
        },
        "action": { "type": "block" }
      },
      {
        "trigger": {
          "url-filter": "^ftp://",
          "resource-type": ["document"],
          "load-context": ["child-frame"]
        },
        "action": { "type": "block" }
      }
    ]
    """
}

@MainActor
enum EPUBContentRuleListCache {
    static var cached: WKContentRuleList?

    static func load() async throws -> WKContentRuleList {
        if let cached {
            return cached
        }
        guard let store = WKContentRuleListStore.default() else {
            throw EPUBError.invalidArchive
        }
        let compiled = try await store.compileContentRuleList(
            forIdentifier: EPUBOfflineContentRules.identifier,
            encodedContentRuleList: EPUBOfflineContentRules.rulesJSON
        )
        guard let compiled else {
            throw EPUBError.invalidArchive
        }
        cached = compiled
        return compiled
    }
}

/// Runs inside `epubBridgeWorld` (isolated from disabled book JS).
/// Wraps tables for horizontal scrolling and reports throttled, deduplicated scroll progress + ready events.
let epubBridgeUserScript = """
(function() {
  const SCROLL_THROTTLE_MS = 120;
  let activeGen = 0;
  let reportingEnabled = false;
  let scrollTimer = null;
  let lastScrollCheckAt = -Infinity;
  let lastReported = -1;
  let forceNextReport = false;
  let lastSwipeBlocked = false;

  function normalizeCSS(text) {
    return typeof text === 'string' ? text.trim() : '';
  }

  function cssNeedsProseMarking(cssText) {
    return typeof cssText === 'string' && cssText.indexOf('[data-abook-prose]') !== -1;
  }

  function clearScrollTimer() {
    if (scrollTimer !== null) {
      clearTimeout(scrollTimer);
      scrollTimer = null;
    }
  }

  function markProseBlocks() {
    if (document.documentElement.hasAttribute('data-abook-prose-marked')) {
      return;
    }
    const skipAlign = new Set(['center', '-webkit-center', 'right', 'end', '-webkit-right']);
    const skipAncestors = 'table, pre, code, figure, figcaption, nav, header, footer, h1, h2, h3, h4, h5, h6';
    const childBlocks =
      'p, div, table, ul, ol, dl, blockquote, h1, h2, h3, h4, h5, h6, ' +
      'figure, section, article, aside, nav, header, footer, pre, hr';
    const toTag = [];
    const blocks = document.querySelectorAll('p, li, blockquote, dd, div');
    for (const el of blocks) {
      if (el.closest(skipAncestors)) {
        continue;
      }
      if (el.tagName !== 'P' && el.querySelector(childBlocks)) {
        continue;
      }
      if (!el.textContent || !el.textContent.trim()) {
        continue;
      }
      const computed = window.getComputedStyle(el).textAlign;
      if (skipAlign.has(computed)) {
        continue;
      }
      toTag.push(el);
    }
    for (const el of toTag) {
      el.setAttribute('data-abook-prose', '');
    }
    document.documentElement.setAttribute('data-abook-prose-marked', '1');
  }

  function wrapTables() {
    const tables = document.querySelectorAll('table');
    for (const table of tables) {
      if (table.parentElement && table.parentElement.classList.contains('abook-table-wrap')) {
        continue;
      }
      if (table.parentElement && table.parentElement.closest('table')) {
        continue;
      }
      const wrapper = document.createElement('div');
      wrapper.className = 'abook-table-wrap';
      table.parentNode.insertBefore(wrapper, table);
      wrapper.appendChild(table);
    }
  }

  function currentProgress() {
    const doc = document.documentElement;
    const body = document.body;
    const scrollHeight = Math.max(doc ? doc.scrollHeight : 0, body ? body.scrollHeight : 0);
    const maxScroll = Math.max(0, scrollHeight - window.innerHeight);
    if (maxScroll <= 1) { return 0; }
    return Math.min(1, Math.max(0, window.scrollY / maxScroll));
  }

  function post(payload) {
    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.abookBridge) {
      window.webkit.messageHandlers.abookBridge.postMessage(payload);
    }
  }

  function sendScroll(force) {
    if (!reportingEnabled) { return; }
    if (force) {
      clearScrollTimer();
      lastScrollCheckAt = performance.now();
    }
    const p = currentProgress();
    if (!forceNextReport) {
      if (lastReported >= 0 && p === lastReported) {
        return;
      }
      if (!force && lastReported >= 0 && Math.abs(p - lastReported) < 0.0005 && p > 0 && p < 1) {
        return;
      }
    }
    forceNextReport = false;
    lastReported = p;
    post({ type: 'scroll', generation: activeGen, progress: p });
  }

  function onScrollEvent() {
    if (!reportingEnabled) { return; }
    const now = performance.now();
    const elapsed = now - lastScrollCheckAt;
    if (elapsed >= SCROLL_THROTTLE_MS) {
      clearScrollTimer();
      lastScrollCheckAt = now;
      sendScroll(false);
    } else if (scrollTimer === null) {
      scrollTimer = setTimeout(function() {
        scrollTimer = null;
        lastScrollCheckAt = performance.now();
        sendScroll(false);
      }, Math.max(0, SCROLL_THROTTLE_MS - elapsed));
    }
  }

  function isHorizontallyScrollable(target) {
    if (window.visualViewport && window.visualViewport.scale > 1.01) {
      return true;
    }
    let el = target && target.nodeType === 1 ? target : target && target.parentElement;
    while (el && el !== document.body && el !== document.documentElement) {
      if (el.clientWidth > 0 && el.scrollWidth > el.clientWidth + 1) {
        const overflowX = window.getComputedStyle(el).overflowX;
        if (overflowX === 'auto' || overflowX === 'scroll' || overflowX === 'overlay') {
          return true;
        }
      }
      el = el.parentElement;
    }
    return false;
  }

  window.addEventListener('scroll', onScrollEvent, { passive: true });
  window.addEventListener('scrollend', function() { sendScroll(true); }, { passive: true });
  window.addEventListener('touchend', function() { sendScroll(true); }, { passive: true });
  window.addEventListener('touchstart', function(event) {
    if (!activeGen) { return; }
    const blocked = (event.touches && event.touches.length > 1) ||
      isHorizontallyScrollable(event.target);
    if (blocked === lastSwipeBlocked) { return; }
    lastSwipeBlocked = blocked;
    post({ type: 'touch', generation: activeGen, blockSwipe: blocked });
  }, { passive: true });

\(epubSearchBridgeScript)

\(epubHighlightBridgeScript)

  function hasLiveSelection() {
    const sel = window.getSelection();
    return Boolean(sel && sel.rangeCount > 0 && !sel.isCollapsed && String(sel.toString() || '').trim().length > 0);
  }

  window.__abookBridge = {
    isHorizontallyScrollable: isHorizontallyScrollable,
    sampleProgress: function() {
      if (!reportingEnabled) { return null; }
      const p = currentProgress();
      if (lastReported < 0 || p !== lastReported) {
        forceNextReport = true;
      }
      return { generation: activeGen, progress: p };
    },
    init: function(generation, progress, fragment, searchLocator) {
      clearScrollTimer();
      activeGen = generation;
      reportingEnabled = false;
      lastScrollCheckAt = -Infinity;
      lastReported = -1;
      forceNextReport = false;
      lastSwipeBlocked = false;
      const themeStyle = document.getElementById('abook-epub-theme');
      if (themeStyle && cssNeedsProseMarking(themeStyle.textContent)) {
        markProseBlocks();
      }
      wrapTables();
      let searchMapped = null;
      if (searchLocator && typeof searchLocator.utf16Start === 'number') {
        searchMapped = scrollToSearchLocator(searchLocator, false);
      } else if (fragment) {
        const el = document.getElementById(fragment) || document.getElementsByName(fragment)[0];
        if (el) { el.scrollIntoView({ behavior: 'instant', block: 'start' }); }
      } else if (progress > 0) {
        scrollToProgressInternal(progress, 'instant');
      }
      const initGen = generation;
      if (!window.__abookSelectionBound) {
        window.__abookSelectionBound = true;
        let selTimer = null;
        document.addEventListener('selectionchange', function() {
          if (!reportingEnabled) { return; }
          if (selTimer) { clearTimeout(selTimer); }
          const scheduledGen = activeGen;
          selTimer = setTimeout(function() {
            if (!reportingEnabled || activeGen !== scheduledGen) { return; }
            const sel = window.getSelection();
            if (!sel || sel.rangeCount === 0 || sel.isCollapsed) {
              post({ type: 'selection', generation: activeGen, text: '' });
              if (window.__abookDeferredHighlights) {
                const deferred = window.__abookDeferredHighlights;
                window.__abookDeferredHighlights = null;
                applyHighlightsInternal(deferred);
              }
              return;
            }
            const raw = String(sel.toString() || '').trim();
            const capped = raw.length > 2000 ? raw.slice(0, 2000) : raw;
            const projected = projectSelectionRange(sel.getRangeAt(0));
            const payload = { type: 'selection', generation: activeGen, text: projected ? projected.quote : capped };
            if (projected) {
              payload.utf16Start = projected.utf16Start;
              payload.utf16Length = projected.utf16Length;
              payload.witness = projected.witness;
            }
            post(payload);
          }, 120);
        }, { passive: true });
        document.addEventListener('click', function(event) {
          if (!reportingEnabled || hasLiveSelection()) { return; }
          const rawTarget = event.target;
          const target = rawTarget && rawTarget.nodeType === 1 ? rawTarget : rawTarget && rawTarget.parentElement;
          const mark = target && target.closest ? target.closest('mark.abook-hl[data-hl-id]') : null;
          if (!mark) { return; }
          const id = mark.getAttribute('data-hl-id');
          if (!id) { return; }
          event.preventDefault();
          event.stopPropagation();
          post({ type: 'highlightTap', generation: activeGen, id: id });
        });
      }
      requestAnimationFrame(function() {
        if (activeGen !== initGen) { return; }
        reportingEnabled = true;
        const readyProgress = currentProgress();
        lastReported = readyProgress;
        const payload = { type: 'ready', generation: activeGen, progress: readyProgress };
        if (searchMapped !== null) {
          payload.searchMapped = searchMapped;
        }
        post(payload);
      });
    },
    applyStyle: function(cssText) {
      if (cssNeedsProseMarking(cssText)) {
        markProseBlocks();
      }
      let el = document.getElementById('abook-epub-theme');
      if (el && normalizeCSS(el.textContent) === normalizeCSS(cssText)) {
        return;
      }
      if (!el) {
        el = document.createElement('style');
        el.id = 'abook-epub-theme';
        (document.head || document.documentElement).appendChild(el);
      }
      el.textContent = cssText;
    },
    scrollToFragment: function(fragment) {
      const el = document.getElementById(fragment) || document.getElementsByName(fragment)[0];
      if (el) {
        el.scrollIntoView({ behavior: 'smooth', block: 'start' });
        setTimeout(function() { sendScroll(true); }, 350);
      }
    },
    scrollToLocator: function(searchLocator) {
      const mapped = scrollToSearchLocator(searchLocator, true);
      if (mapped) {
        setTimeout(function() { sendScroll(true); }, 350);
      }
      return mapped;
    },
    scrollToProgress: function(progress) {
      scrollToProgressInternal(progress, 'instant');
      setTimeout(function() { sendScroll(true); }, 100);
    },
    applyHighlights: function(items) {
      if (hasLiveSelection()) {
        window.__abookDeferredHighlights = items;
        return;
      }
      window.__abookDeferredHighlights = null;
      applyHighlightsInternal(items);
    },
    clearSelection: function() {
      const sel = window.getSelection();
      if (sel) { sel.removeAllRanges(); }
    },
    scrollToBottom: function() {
      const doc = document.documentElement;
      const body = document.body;
      const scrollHeight = Math.max(doc ? doc.scrollHeight : 0, body ? body.scrollHeight : 0);
      window.scrollTo({ top: scrollHeight, behavior: 'smooth' });
      setTimeout(function() { sendScroll(true); }, 400);
    }
  };
})();
"""
