import Foundation

nonisolated struct ResolvedEPUBReference: Equatable, Sendable {
    let path: String
    let fragment: String?
}

/// Two-layer EPUB path security:
/// - Layer A (`validateArchiveEntryPath`) validates raw ZIP entry paths without percent-decoding.
/// - Layer B (`resolveReference`) resolves percent-encoded XML/OPF/TOC/HTML references once against a base dir.
nonisolated enum EPUBPathResolver {
    private static let segmentAllowed: CharacterSet = {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return allowed
    }()

    /// Layer A: validates a raw ZIP entry path without percent-decoding.
    static func validateArchiveEntryPath(_ raw: String) -> String? {
        guard !raw.isEmpty, !containsControlCharacters(raw) else { return nil }
        if raw.hasPrefix("/") || raw.hasPrefix("\\") || hasWindowsDrivePrefix(raw) {
            return nil
        }
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        var parts: [String] = []
        for segment in normalized.split(separator: "/", omittingEmptySubsequences: true) {
            if segment == "." {
                continue
            }
            if segment == ".." {
                return nil
            }
            parts.append(String(segment))
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: "/")
    }

    /// Layer B: resolves a URI/href from container/OPF/TOC/HTML or `URL.percentEncodedPath` once.
    static func resolveReference(
        _ rawHref: String,
        relativeToBaseDir baseDir: String
    ) -> ResolvedEPUBReference? {
        let trimmed = rawHref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !containsControlCharacters(trimmed) else { return nil }

        let (rawWithoutFragment, rawFragment) = splitFragment(trimmed)
        let rawPath = stripQuery(rawWithoutFragment)
        let decodedFragment = rawFragment.map { $0.removingPercentEncoding ?? $0 }

        if rawPath.isEmpty {
            return ResolvedEPUBReference(path: "", fragment: decodedFragment)
        }
        if hasURIScheme(rawPath) || rawPath.hasPrefix("/") || rawPath.hasPrefix("\\") {
            return nil
        }
        guard let decodedPath = rawPath.removingPercentEncoding else {
            return nil
        }
        guard !decodedPath.isEmpty, !containsControlCharacters(decodedPath) else {
            return nil
        }
        let slashPath = decodedPath.replacingOccurrences(of: "\\", with: "/")
        if slashPath.hasPrefix("/") || hasWindowsDrivePrefix(slashPath) {
            return nil
        }

        var stack: [String] = []
        if !baseDir.isEmpty {
            guard let validBase = validateArchiveEntryPath(baseDir) else { return nil }
            stack = validBase.split(separator: "/").map(String.init)
        }
        for segment in slashPath.split(separator: "/", omittingEmptySubsequences: true) {
            if segment == "." {
                continue
            }
            if segment == ".." {
                guard !stack.isEmpty else { return nil }
                stack.removeLast()
            } else {
                stack.append(String(segment))
            }
        }
        guard !stack.isEmpty else { return nil }
        return ResolvedEPUBReference(path: stack.joined(separator: "/"), fragment: decodedFragment)
    }

    static func parentDirectory(of canonicalPath: String) -> String {
        guard let lastSlash = canonicalPath.lastIndex(of: "/") else { return "" }
        return String(canonicalPath[..<lastSlash])
    }

    /// Encodes each path segment (including literal `%` as `%25`) for `novels-epub://book/<path>`.
    static func encodeArchivePathForScheme(_ canonicalPath: String) -> String {
        canonicalPath
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { segment in
                String(segment).addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? String(segment)
            }
            .joined(separator: "/")
    }

    /// Extracts the percent-encoded relative path from `novels-epub://book/<path>` without double-decoding.
    static func referencePath(fromSchemeURL url: URL) -> String? {
        guard let encoded = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath,
              encoded.hasPrefix("/")
        else { return nil }
        let relative = String(encoded.dropFirst())
        return relative.isEmpty ? nil : relative
    }

    private static func splitFragment(_ value: String) -> (String, String?) {
        guard let hash = value.firstIndex(of: "#") else {
            return (value, nil)
        }
        let pathPart = String(value[..<hash])
        let fragmentPart = String(value[value.index(after: hash)...])
        return (pathPart, fragmentPart.isEmpty ? nil : fragmentPart)
    }

    private static func stripQuery(_ value: String) -> String {
        guard let query = value.firstIndex(of: "?") else { return value }
        return String(value[..<query])
    }

    private static func hasURIScheme(_ path: String) -> Bool {
        guard let colon = path.firstIndex(of: ":") else { return false }
        let firstSlash = path.firstIndex(of: "/") ?? path.endIndex
        let firstBackslash = path.firstIndex(of: "\\") ?? path.endIndex
        return colon < min(firstSlash, firstBackslash)
    }

    private static func hasWindowsDrivePrefix(_ path: String) -> Bool {
        guard path.count >= 2 else { return false }
        let first = path[path.startIndex]
        let second = path[path.index(after: path.startIndex)]
        return first.isASCII && first.isLetter && second == ":"
    }

    private static func containsControlCharacters(_ value: String) -> Bool {
        value.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }
}
