import Foundation

nonisolated enum AppPaths {
    static func epubsRoot(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("abook/epubs", isDirectory: true)
    }

    static func epubsRoot(baseURL: URL) -> URL {
        baseURL.appendingPathComponent("abook/epubs", isDirectory: true)
    }
}
