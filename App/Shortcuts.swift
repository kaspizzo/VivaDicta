import AppIntents

struct ToggleDictation: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Diktat starten oder stoppen"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let controller = Dictation.shared
        switch controller.phase {
        case .idle: await controller.start(shortcut: true)
        case .recording: await controller.finish()
        default: break
        }
        return .result(dialog: "\(controller.status)")
    }
}

struct DictationShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ToggleDictation(),
            phrases: ["Diktieren mit \(.applicationName)"],
            shortTitle: "Diktat starten oder stoppen", systemImageName: "waveform")
    }
}
