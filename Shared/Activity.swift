import ActivityKit
import AppIntents
import Foundation
import UIKit

struct RecordingAttributes: ActivityAttributes, Sendable {
    static let maximumDuration: TimeInterval = 300
    static func copyURL(token: String) -> URL? {
        guard UUID(uuidString: token) != nil else { return nil }
        return URL(string: "whisperlocal-kaspizzo://copy/\(token)")
    }

    let token: String
    let mode: String

    enum Stage: String, Codable, Hashable, Sendable {
        case starting, recording, transcribing, correcting, summarizing, copied, ready, openToCopy, expired,
            failed

        var needsCopy: Bool { self == .ready || self == .openToCopy }

        var title: String {
            switch self {
            case .starting: "Mikrofon wird gestartet …"
            case .recording: "Ich höre zu …"
            case .transcribing: "Transkribiere …"
            case .correcting: "Korrigiere …"
            case .summarizing: "Fasse zusammen …"
            case .copied: "Kopiert"
            case .ready: "Diktat fertig"
            case .openToCopy: "In der App kopieren"
            case .expired: "Diktat abgelaufen"
            case .failed: "Kein Diktat · App öffnen"
            }
        }
    }

    struct ContentState: Codable, Hashable, Sendable {
        let stage: Stage
        let preview: String
        let start: Date
        let expires: Date?

        /// The camera separates two independent labels. Fill them from the end
        /// so a revision to the beginning never pushes out the latest word.
        struct CompactPreview: Equatable {
            static let width: CGFloat = 66
            static let size: CGFloat = 14
            let leading: String
            let trailing: String
        }

        @MainActor var compactPreview: CompactPreview? {
            guard stage == .recording else { return nil }
            var words = preview.split(whereSeparator: { $0.isWhitespace })[...]
            if words.first == "…" { words = words.dropFirst() }
            guard !words.isEmpty else { return nil }
            let font = UIFont.systemFont(ofSize: CompactPreview.size, weight: .semibold)
            func takeGroup(reserving count: Int) -> String {
                guard let last = words.popLast() else { return "" }
                var group = String(last)
                while words.count > count, let previous = words.last {
                    let candidate = String(previous) + " " + group
                    let width = (candidate as NSString).size(withAttributes: [.font: font]).width
                    guard width <= CompactPreview.width else { break }
                    words.removeLast()
                    group = candidate
                }
                return group
            }
            let latest = takeGroup(reserving: 1)
            return CompactPreview(leading: takeGroup(reserving: 0), trailing: latest)
        }

        func displayStage(stale: Bool) -> Stage {
            if stale && stage.needsCopy { return .expired }
            if stale && (stage == .starting || stage == .recording) { return .failed }
            return stage
        }

        init(_ stage: Stage, preview: String = "", start: Date = .now, expires: Date? = nil) {
            self.expires = stage.needsCopy ? expires : nil
            self.start = start
            self.stage = stage
            // Live Activities share a 4 KB budget. Bound bytes as well as visible characters.
            self.preview = stage == .recording ? Self.tail(preview, limit: 84) : ""
        }

        static func tail(_ text: String, limit: Int) -> String {
            let tail = text.suffix(limit)
            guard tail.utf8.count <= 512 else { return "" }
            if tail.startIndex == text.startIndex { return String(tail) }
            let words = tail.dropFirst(2)
            let boundary = words.firstIndex(where: { $0.isWhitespace })
            let suffix = boundary.map { words[$0...].drop(while: { $0.isWhitespace }) } ?? words
            return "… " + (suffix.isEmpty ? String(words) : String(suffix))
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
            if controller.id.uuidString == token { await controller.finish(cancel: discard, source: .island) }
        #endif
        return .result()
    }
}

/// The widget sends only the take identifier. Only the authenticated app writes to the pasteboard.
struct CopyDictation: LiveActivityIntent {
    static let title: LocalizedStringResource = "Diktat kopieren"
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @Parameter(title: "Aufnahme") var token: String
    init() {}
    init(_ token: String) { self.token = token }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if MAIN_APP
            await Dictation.shared.copyFromIsland(token: token)
        #endif
        return .result()
    }
}
