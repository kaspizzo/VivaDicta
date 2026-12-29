import ActivityKit
import AppIntents
import Foundation

struct RecordingAttributes: ActivityAttributes, Sendable {
    let token: String
    let mode: String

    enum Stage: String, Codable, Hashable, Sendable {
        case starting, recording, transcribing, correcting, summarizing, copied, ready, failed

        var title: String {
            switch self {
            case .starting: "Mikrofon wird gestartet …"
            case .recording: "Ich höre zu …"
            case .transcribing: "Transkribiere …"
            case .correcting: "Korrigiere …"
            case .summarizing: "Fasse zusammen …"
            case .copied: "Kopiert · 60 Sek."
            case .ready: "Zum Kopieren öffnen"
            case .failed: "Kein Diktat · App öffnen"
            }
        }
    }

    struct ContentState: Codable, Hashable, Sendable {
        let stage: Stage
        let preview: String
        let start: Date

        init(_ stage: Stage, preview: String = "", start: Date = .now) {
            self.start = start
            self.stage = stage
            // Live Activities share a 4 KB budget. Bound bytes as well as visible characters.
            let tail = preview.suffix(58)
            self.preview = stage == .recording && tail.utf8.count <= 512 ? String(tail) : ""
        }
    }
}

/// A stale lock-screen button must never start or stop another take.
struct StopRecording: LiveActivityIntent, AudioRecordingIntent {
    static let title: LocalizedStringResource = "Diktat beenden"
    static let isDiscoverable = false
    @Parameter(title: "Aufnahme") var token: String
    @Parameter(title: "Verwerfen", default: false) var discard: Bool
    init() {}
    init(_ token: String, discard: Bool = false) {
        self.token = token
        self.discard = discard
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if MAIN_APP
            let controller = Dictation.shared
            if controller.id.uuidString == token { await controller.finish(cancel: discard) }
        #endif
        return .result()
    }
}
