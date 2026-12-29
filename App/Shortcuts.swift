import AppIntents

// Keep the original action available to existing personal shortcuts.
struct ToggleDictation: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Diktat starten oder stoppen"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let status = await Dictation.shared.toggle()
        return .result(dialog: "\(status)")
    }
}

struct CorrectDictation: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Diktat mit Korrektur"
    static let description = IntentDescription(
        "Startet ein Diktat mit Korrektur oder beendet die laufende Aufnahme.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let status = await Dictation.shared.toggle(.correct)
        return .result(dialog: "\(status)")
    }
}

struct SummarizeDictation: AudioRecordingIntent, LiveActivityIntent {
    static let title: LocalizedStringResource = "Diktat als Kurzfassung"
    static let description = IntentDescription(
        "Startet ein Diktat mit Zusammenfassung oder beendet die laufende Aufnahme.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let status = await Dictation.shared.toggle(.summary)
        return .result(dialog: "\(status)")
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
