import Foundation
import Observation

@MainActor
@Observable
final class ReadAloudSettings {
    struct Values: Codable, Equatable {
        var endpoint: String?
        var voiceID: String?
        var voiceName: String?
        var keyID: UUID?
        var obsoleteKeyAccount: String?
        var keyConfirmed = false
        var textConfirmed = false

        var usesKey: Bool {
            keyID != nil
        }
    }

    static let shared = ReadAloudSettings()
    private static let defaultsKey = "ABOOK_VIENEU_SETTINGS"
    private let defaults: UserDefaults
    private let keys: any APIKeyStore
    private(set) var values: Values
    private(set) var configurationRevision = 0

    init(defaults: UserDefaults = .standard, keys: any APIKeyStore = KeychainService()) {
        self.defaults = defaults
        self.keys = keys
        values = defaults.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode(Values.self, from: $0) } ?? Values()
    }

    var destination: VieNeuDestination? {
        values.endpoint.flatMap { try? VieNeuDestination($0) }
    }

    func credential() throws -> String? {
        guard let keyID = values.keyID, let destination else { return nil }
        guard values.keyConfirmed, let key = try keys.readKey(forProvider: account(destination, keyID)) else {
            throw VieNeuError.unauthorized
        }
        return key
    }

    func save(_ destination: VieNeuDestination, key replacement: String?) throws {
        try cleanUpObsoleteKey()
        let oldDestination = self.destination
        let oldKeyID = values.keyID
        var next = oldDestination == destination ? values : Values(endpoint: destination.origin.absoluteString)
        if let replacement {
            let key = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
            guard key.utf8.count <= 4096, key.utf8.allSatisfy({ (33 ... 126).contains($0) }) else {
                throw VieNeuError.invalidRequest
            }
            next.keyID = nil
            if !key.isEmpty {
                // Keep the old account intact until the new key and its consent state are referenced together.
                let keyID = UUID()
                try keys.saveKey(key, forProvider: account(destination, keyID))
                next.keyID = keyID
            }
            next.keyConfirmed = false
        }
        if next != values {
            if let oldDestination, let oldKeyID, oldKeyID != next.keyID {
                next.obsoleteKeyAccount = account(oldDestination, oldKeyID)
            }
            persist(next)
            configurationRevision += 1
            try cleanUpObsoleteKey()
        }
    }

    private func cleanUpObsoleteKey() throws {
        guard let account = values.obsoleteKeyAccount else { return }
        do {
            try keys.deleteKey(forProvider: account)
        } catch {
            throw VieNeuError.keyCleanupFailed
        }
        var next = values
        next.obsoleteKeyAccount = nil
        persist(next)
    }

    func selectVoice(_ voice: VieNeuVoice?) {
        var next = values
        next.voiceID = voice?.id
        next.voiceName = voice?.name
        guard next != values else { return }
        let changedID = next.voiceID != values.voiceID
        persist(next)
        if changedID {
            configurationRevision += 1
        }
    }

    func confirmHTTP(key: Bool, text: Bool) {
        var next = values
        if key {
            next.keyConfirmed = true
        }
        if text {
            next.textConfirmed = true
        }
        persist(next)
    }

    private func account(_ destination: VieNeuDestination, _ keyID: UUID) -> String {
        "tts.vieneu:\(destination.origin.absoluteString):\(keyID)"
    }

    private func persist(_ next: Values) {
        guard next != values, let data = try? JSONEncoder().encode(next) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
        values = next
    }
}
