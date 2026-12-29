import ActivityKit
import AppIntents
import Foundation

struct RecordingAttributes: ActivityAttributes {
    let token: String
    struct ContentState: Codable, Hashable { let start: Date }
}

/// A stale lock-screen button must never start another take.
struct StopRecording: LiveActivityIntent, AudioRecordingIntent {
    static let title: LocalizedStringResource = "Diktat beenden"
    static let isDiscoverable = false
    @Parameter(title: "Aufnahme") var token: String
    init() {}
    init(_ token: String) { self.token = token }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if MAIN_APP
            let controller = Dictation.shared
            if controller.id.uuidString == token { await controller.finish() }
        #endif
        return .result()
    }
}
