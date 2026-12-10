import Foundation

nonisolated enum EPUBNavigationDecision: Equatable, Sendable {
    case allowAppLoad
    case cancel
    case scrollToFragment(String)
    case navigateInternal(spineIndex: Int, fragment: String?)
    case openExternal(URL)
}

/// Pure navigation and load-generation state machine for `EPUBWebView`.
/// Permits non-link main-frame loads only for single-use app-initiated loads and binds `didFinish` to `WKNavigation`.
nonisolated struct EPUBNavigationPolicy {
    private(set) var pendingExpectedURL: URL?
    private(set) var activeNavigationID: ObjectIdentifier?
    private(set) var activeNavigationGeneration = 0

    mutating func prepareAppLoad(url: URL) {
        pendingExpectedURL = url
    }

    mutating func bindNavigation(_ id: ObjectIdentifier, generation: Int) {
        activeNavigationID = id
        activeNavigationGeneration = generation
    }

    func isActiveNavigation(_ navigationID: ObjectIdentifier?, currentGeneration: Int) -> Bool {
        guard let navigationID, navigationID == activeNavigationID else { return false }
        return activeNavigationGeneration == currentGeneration
    }

    func shouldInitializeBridge(for navigationID: ObjectIdentifier?, currentGeneration: Int) -> Bool {
        isActiveNavigation(navigationID, currentGeneration: currentGeneration)
    }

    mutating func decide(
        url: URL?,
        isMainFrame: Bool,
        isLinkActivated: Bool,
        currentSpineIndex: Int,
        book: EPUBBook
    ) -> EPUBNavigationDecision {
        guard isMainFrame, let url else { return .cancel }

        if isLinkActivated {
            let scheme = url.scheme?.lowercased() ?? ""
            if scheme == "http" || scheme == "https" {
                return .openExternal(url)
            }
            guard scheme == "novels-epub", url.host?.lowercased() == "book" else {
                return .cancel
            }
            guard let rawRef = EPUBPathResolver.referencePath(fromSchemeURL: url),
                  let resolved = EPUBPathResolver.resolveReference(rawRef, relativeToBaseDir: "")
            else { return .cancel }

            let fragment = url.fragment.map { $0.removingPercentEncoding ?? $0 }
            guard let targetIndex = book.spineIndex(forCanonicalPath: resolved.path) else {
                return .cancel
            }
            if targetIndex == currentSpineIndex {
                if let fragment, !fragment.isEmpty {
                    return .scrollToFragment(fragment)
                }
                return .cancel
            }
            return .navigateInternal(spineIndex: targetIndex, fragment: fragment)
        }

        // Non-link main-frame load: permit ONLY the single app-initiated URL.
        guard let expected = pendingExpectedURL, expected == url else {
            return .cancel
        }
        pendingExpectedURL = nil
        return .allowAppLoad
    }
}
