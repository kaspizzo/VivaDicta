import Foundation
import UIKit

/// Local technical outcomes only. The take ID ties delayed copy actions to the
/// right entry even after relaunch. No transcript, audio, app name or timestamp.
@MainActor
final class DictationDiagnostics {
    enum Origin: String, Codable { case app, shortcut, keyboard }
    enum Status: String, Codable {
        case starting, missingModel, permissionDenied, activityUnavailable, startBlocked, cancelled
        case recording, discarded, processing, noSpeech, transcriptionFailed, result
    }
    enum Preview: String, Codable { case none, local, whisper }
    enum CopyRoute: String, Codable { case automatic, island, link, manual, original }
    enum Context: String, Codable {
        case foreground, inactive, background
        @MainActor static var current: Self {
            switch UIApplication.shared.applicationState {
            case .active: .foreground
            case .background: .background
            default: .inactive
            }
        }
    }

    struct Attempt: Codable, Equatable {
        enum Route: String, Codable { case foreground, background, queue, queueReuse }
        let route: Route
        var step: MicrophoneFailure.Step?
        var code: Int?
    }

    struct Copy: Codable, Equatable {
        let context: Context
        let confirmed: Bool
    }

    struct Entry: Codable {
        let id: UUID
        let origin: Origin
        var status: Status = .starting
        var attempts: [Attempt] = []
        var stop: Dictation.StopSource?
        var preview: Preview?
        var milliseconds: [String: Int] = [:]
        var keyboardHandoff: Bool?
        var copies: [String: Copy] = [:]
    }

    private static let key = "recentDictationDiagnostics"
    private let defaults: UserDefaults
    private(set) var recent: [Entry]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
            let stored = try? PropertyListDecoder().decode([Entry].self, from: data)
        {
            recent = Array(stored.prefix(2))
        } else {
            recent = []
        }
    }

    func begin(_ id: UUID, origin: Origin) {
        // Unscoped fields from earlier builds cannot be attributed to a take.
        if recent.isEmpty {
            for key in [
                "lastShortcutStart", "lastStopSource", "lastPreviewSource",
                "lastProcessingMS", "lastKeyboardHandoff", "lastCopyConfirmed",
            ] {
                defaults.removeObject(forKey: key)
            }
        }
        recent = [Entry(id: id, origin: origin)] + recent.prefix(1)
        save()
    }

    func update(_ id: UUID, _ change: (inout Entry) -> Void) {
        guard let index = recent.firstIndex(where: { $0.id == id }) else { return }
        change(&recent[index])
        save()
    }

    func recordCopy(_ id: UUID, route: CopyRoute, context: Context, confirmed: Bool) {
        update(id) { $0.copies[route.rawValue] = Copy(context: context, confirmed: confirmed) }
    }

    private func save() {
        if let data = try? PropertyListEncoder().encode(recent) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
