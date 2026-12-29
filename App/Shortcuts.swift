import AppIntents
import UIKit

private struct DictationError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

extension AudioRecordingIntent {
    @MainActor
    fileprivate func runDictation(_ mode: Mode? = nil) async throws {
        let controller = Dictation.shared
        switch controller.receiveShortcut() {
        case .start:
            await controller.start(requested: mode) {
                if UIApplication.shared.applicationState != .active {
                    guard systemContext.currentMode.canContinueInForeground else { return false }
                    try await continueInForeground(
                        "iOS hat das Mikrofon im Hintergrund blockiert. WhisperLocal zum Diktieren öffnen?",
                        alwaysConfirm: true)
                }
                // Scene activation may follow completion of the transition.
                for _ in 0..<40 {
                    if UIApplication.shared.applicationState == .active { return true }
                    try await Task.sleep(for: .milliseconds(50))
                }
                return UIApplication.shared.applicationState == .active
            }
            if controller.phase == .idle { throw DictationError(message: controller.status) }
        case .stop:
            // Finish independently of cancellation of the originating shortcut.
            let stop = Task { @MainActor in await controller.finish(source: .shortcut) }
            await stop.value
            if controller.text.isEmpty {
                throw DictationError(message: controller.status)
            }
        case .cancelStartup, .wait: break
        }
    }
}

// Keep the original action available to existing personal shortcuts.
struct ToggleDictation: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Diktat starten oder stoppen"
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult {
        try await runDictation()
        return .result()
    }
}

struct CorrectDictation: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Diktat mit Korrektur"
    static let description = IntentDescription(
        "Startet ein Diktat mit Korrektur oder beendet die laufende Aufnahme.")
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult {
        try await runDictation(.correct)
        return .result()
    }
}

struct SummarizeDictation: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Diktat als Kurzfassung"
    static let description = IntentDescription(
        "Startet ein Diktat mit Zusammenfassung oder beendet die laufende Aufnahme.")
    static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult {
        try await runDictation(.summary)
        return .result()
    }
}

struct DictationShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CorrectDictation(),
            phrases: ["Diktieren mit \(.applicationName)", "Diktat korrigieren mit \(.applicationName)"],
            shortTitle: "Diktat mit Korrektur", systemImageName: "waveform")
        AppShortcut(
            intent: SummarizeDictation(),
            phrases: ["Diktat zusammenfassen mit \(.applicationName)"],
            shortTitle: "Diktat als Kurzfassung", systemImageName: "text.alignleft")
    }
}
