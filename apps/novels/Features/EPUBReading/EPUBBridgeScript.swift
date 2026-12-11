import Foundation
import WebKit

struct EPUBWebRenderState {
    let chapterURL: URL?
    let spineIndex: Int
    let generation: Int
    let css: String
    let restoreProgress: Double
    let restoreFragment: String?
    let scrollToBottomTrigger: Int
    let fragmentRequest: (id: UUID, fragment: String)?
}

struct EPUBWebCallbacks {
    let onReady: (Int, Double) -> Void
    let onScroll: (Int, Double) -> Void
    let onSwipeBlockedChange: (Int, Bool) -> Void
    let onNavigateInternal: (Int, String?) -> Void
    let onLoadFailed: (Int, String) -> Void
}

let epubBridgeWorld = WKContentWorld.world(name: "com.tungxuan.novels.epubBridge")

nonisolated enum EPUBOfflineContentRules {
    static let identifier = "com.tungxuan.novels.epubOfflineBlock.v1"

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
/// Wraps tables for horizontal scrolling and reports rAF-throttled scroll progress + ready events.
let epubBridgeUserScript = """
(function() {
  let activeGen = 0;
  let reportingEnabled = false;
  let rafPending = false;
  let lastReported = -1;

  function markProseBlocks() {
    if (document.documentElement.hasAttribute('data-novels-prose-marked')) {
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
      el.setAttribute('data-novels-prose', '');
    }
    document.documentElement.setAttribute('data-novels-prose-marked', '1');
  }

  function wrapTables() {
    const tables = document.querySelectorAll('table');
    for (const table of tables) {
      if (table.parentElement && table.parentElement.classList.contains('novels-table-wrap')) {
        continue;
      }
      if (table.parentElement && table.parentElement.closest('table')) {
        continue;
      }
      const wrapper = document.createElement('div');
      wrapper.className = 'novels-table-wrap';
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
    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.novelsBridge) {
      window.webkit.messageHandlers.novelsBridge.postMessage(payload);
    }
  }

  function sendScroll(force) {
    if (!reportingEnabled) { return; }
    const p = currentProgress();
    if (!force && lastReported >= 0 && Math.abs(p - lastReported) < 0.0005 && p > 0 && p < 1) {
      return;
    }
    lastReported = p;
    post({ type: 'scroll', generation: activeGen, progress: p });
  }

  function onScrollEvent() {
    if (!reportingEnabled || rafPending) { return; }
    rafPending = true;
    requestAnimationFrame(function() {
      rafPending = false;
      sendScroll(false);
    });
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
    post({ type: 'touch', generation: activeGen, blockSwipe: blocked });
  }, { passive: true });

  window.__novelsBridge = {
    isHorizontallyScrollable: isHorizontallyScrollable,
    init: function(generation, progress, fragment) {
      activeGen = generation;
      reportingEnabled = false;
      lastReported = -1;
      markProseBlocks();
      wrapTables();
      if (fragment) {
        const el = document.getElementById(fragment) || document.getElementsByName(fragment)[0];
        if (el) { el.scrollIntoView({ behavior: 'instant', block: 'start' }); }
      } else if (progress > 0) {
        const doc = document.documentElement;
        const body = document.body;
        const scrollHeight = Math.max(doc ? doc.scrollHeight : 0, body ? body.scrollHeight : 0);
        const maxScroll = Math.max(0, scrollHeight - window.innerHeight);
        window.scrollTo({ top: progress * maxScroll, behavior: 'instant' });
      }
      requestAnimationFrame(function() {
        reportingEnabled = true;
        post({ type: 'ready', generation: activeGen, progress: currentProgress() });
      });
    },
    applyStyle: function(cssText) {
      let el = document.getElementById('novels-epub-theme');
      if (!el) {
        el = document.createElement('style');
        el.id = 'novels-epub-theme';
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
