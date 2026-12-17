import Foundation

nonisolated enum AppPaths {
    static func epubsRoot(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("abook/epubs", isDirectory: true)
    }

    static func epubsRoot(baseURL: URL) -> URL {
        baseURL.appendingPathComponent("abook/epubs", isDirectory: true)
    }

    static func pdfsRoot(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("abook/pdfs", isDirectory: true)
    }

    static func pdfsRoot(baseURL: URL) -> URL {
        baseURL.appendingPathComponent("abook/pdfs", isDirectory: true)
    }

    static func sessionsRoot(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("abook/sessions", isDirectory: true)
    }

    static func sessionsRoot(baseURL: URL) -> URL {
        baseURL.appendingPathComponent("abook/sessions", isDirectory: true)
    }

    static func piSessionsSQLiteURL(fileManager: FileManager = .default) -> URL {
        sessionsRoot(fileManager: fileManager).appendingPathComponent("pi_sessions.sqlite")
    }

    static func piSessionsSQLiteURL(baseURL: URL) -> URL {
        sessionsRoot(baseURL: baseURL).appendingPathComponent("pi_sessions.sqlite")
    }
}
