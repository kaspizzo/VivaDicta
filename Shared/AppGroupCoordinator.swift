// Adapted from VivaDicta. Only the app writes. No shared preferences or commands.
import Foundation

struct Handoff: Codable, Equatable {
    enum Phase: String, Codable { case recording, decoding, result, failed }
    let id: UUID
    let phase: Phase
    let text: String
    let expires: Date

    func valid(at date: Date) -> Bool { date < expires && expires.timeIntervalSince(date) <= 60 }
}

struct AppGroupCoordinator {
    let file: URL?

    private static var container: URL? {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "DictationGroup") as? String else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)
    }

    init(directory: URL? = Self.container) {
        file = directory?.appending(path: "Library/Caches/CurrentDictation.json")
    }

    func read(now: Date = .now) -> Handoff? {
        guard let file, let data = try? Data(contentsOf: file),
            let value = try? JSONDecoder().decode(Handoff.self, from: data),
            value.valid(at: now)
        else { return nil }
        return value
    }

    #if MAIN_APP
        func publish(_ value: Handoff) throws {
            guard let file else { throw CocoaError(.fileNoSuchFile) }
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: file, options: [.atomic, .completeFileProtection])
        }

        func clear() {
            if let file { try? FileManager.default.removeItem(at: file) }
        }
    #endif
}

/// Only an explicit request in the same document can auto-insert a result.
struct InsertionRequest: Equatable {
    let take: UUID
    let document: UUID

    func matches(_ item: Handoff, document: UUID, now: Date = .now) -> Bool {
        take == item.id && self.document == document && item.phase == .result
            && item.valid(at: now) && !item.text.isEmpty
    }
}
