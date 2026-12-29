import CryptoKit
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
    static let setupURL = URL(string: "whisperlocal-kaspizzo://prepare")
    let file: URL?

    static var container: URL? {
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

    // A public URL scheme alone must never authorize the microphone. Only
    // the containing app writes the key and rotates it on every accepted tap.
    private var keyFile: URL? { file?.deletingLastPathComponent().appending(path: "Keyboard.key") }
    private var keyboardKey: SymmetricKey? {
        guard let keyFile, let bytes = try? Data(contentsOf: keyFile), bytes.count == 32 else { return nil }
        return SymmetricKey(data: bytes)
    }

    enum Command: Equatable {
        case start
        case stop(UUID)
    }

    func keyboardURL(for action: Command, now: Date = .now) -> URL? {
        guard let keyboardKey else { return nil }
        let name =
            switch action {
            case .start: "start"
            case .stop(let id): id.uuidString
            }
        let message = "\(name)/\(Int(now.timeIntervalSince1970))"
        let tag = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: keyboardKey)
        let signature = Data(tag).base64EncodedString().replacingOccurrences(of: "/", with: "_")
        return URL(string: "whisperlocal-kaspizzo://dictate/\(message)/\(signature)")
    }

    #if MAIN_APP
        func prepareKeyboard() throws {
            if keyboardKey == nil { try rotateKey() }
        }

        private func rotateKey() throws {
            guard let keyFile else { throw CocoaError(.fileNoSuchFile) }
            try FileManager.default.createDirectory(
                at: keyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            try data.write(to: keyFile, options: [.atomic, .completeFileProtection])
        }

        @MainActor
        func consume(_ url: URL, now: Date = .now) -> Command? {
            guard url.scheme == "whisperlocal-kaspizzo", url.host == "dictate",
                url.pathComponents.count == 4, let keyboardKey
            else { return nil }
            let parts = url.pathComponents
            guard let issued = TimeInterval(parts[2]),
                (0...10).contains(now.timeIntervalSince1970 - issued),
                let tag = Data(base64Encoded: parts[3].replacingOccurrences(of: "_", with: "/")),
                HMAC<SHA256>.isValidAuthenticationCode(
                    tag, authenticating: Data("\(parts[1])/\(parts[2])".utf8), using: keyboardKey)
            else { return nil }
            let action: Command
            if parts[1] == "start" {
                action = .start
            } else if let id = UUID(uuidString: parts[1]) {
                action = .stop(id)
            } else {
                return nil
            }
            do { try rotateKey() } catch { return nil }
            return action
        }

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
