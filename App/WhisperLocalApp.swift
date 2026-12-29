import AVFoundation
import SwiftUI
import UIKit

@main
struct WhisperLocalApp: App {
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            DictationView()
                .onChange(of: phase) { _, value in
                    if value == .active { Dictation.shared.resume() }
                }
                .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) {
                    guard
                        ($0.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                            == AVAudioSession.InterruptionType.began.rawValue
                    else { return }
                    Task { await Dictation.shared.finish() }
                }
        }
    }
}

struct DictationView: View {
    @State private var model = Dictation.shared
    @AppStorage("keyboardPromptDismissed") private var keyboardPromptDismissed = false
    @State private var showHelp = false
    @State private var copied = false
    @Environment(\.scenePhase) private var scene

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Picker("Text", selection: $model.mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .disabled(model.phase != .idle)
                HStack {
                    Label(
                        !model.installed && model.status == "Bereit" ? "Einrichtung" : model.status,
                        systemImage: model.phase == .recording ? "waveform" : "iphone"
                    )
                    .foregroundStyle(model.phase == .recording ? .orange : .secondary)
                    Spacer()
                    if model.phase == .recording {
                        Text(Duration.seconds(model.seconds).formatted(.time(pattern: .minuteSecond)))
                            .monospacedDigit()
                    }
                }.font(.subheadline)
                if model.phase == .recording {
                    ProgressView(value: min(1, model.level * 10)).tint(.orange)
                }
                if !model.sharedResult {
                    Text("Tastatur nicht verbunden. Du kannst den Text hier kopieren.").font(.footnote)
                }
                if model.phase == .loading {
                    Spacer()
                    VStack(spacing: 16) {
                        if let progress = model.progress {
                            ProgressView(value: progress)
                        } else {
                            ProgressView().controlSize(.large)
                        }
                        Text("Die erste Vorbereitung kann einige Minuten dauern.")
                            .font(.headline)
                        Text("Lass WhisperLocal geöffnet, bis „Bereit“ erscheint.")
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                } else if !model.text.isEmpty {
                    ScrollView {
                        Text(scene == .active ? model.text : "•••")
                            .font(.title3).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .privacySensitive()
                    }
                    if model.phase == .recording {
                        Text("Live-Vorschau · letzte 10 Sekunden").font(.caption).foregroundStyle(.secondary)
                    } else if model.phase == .idle {
                        HStack {
                            if model.raw != model.text { Button("Original") { model.useOriginal() } }
                            Button(copied ? "Kopiert" : "Kopieren", systemImage: "doc.on.doc") {
                                UIPasteboard.general.setItems(
                                    [["public.utf8-plain-text": model.text]],
                                    options: [
                                        .localOnly: true, .expirationDate: Date.now.addingTimeInterval(60),
                                    ])
                                copied = true
                            }
                            Button("Löschen", systemImage: "trash", role: .destructive) { model.clear() }
                                .labelStyle(.iconOnly)
                        }.buttonStyle(.bordered)
                        if model.sharedResult {
                            Text("Für 60 Sekunden in der WhisperLocal-Tastatur verfügbar.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Spacer()
                    if model.phase == .idle && model.installed && !keyboardPromptDismissed {
                        VStack(spacing: 14) {
                            Image(systemName: "keyboard").font(.largeTitle).foregroundStyle(.teal)
                                .accessibilityHidden(true)
                            Text("In anderen Apps diktieren").font(.headline)
                            Text(
                                "Aktiviere in den Einstellungen unter „Tastaturen“ die WhisperLocal-Tastatur. Vollzugriff ist nicht nötig."
                            )
                            .foregroundStyle(.secondary)
                            KeyboardSettingsButton { keyboardPromptDismissed = true }
                                .buttonStyle(.bordered)
                            Button("Überspringen") { keyboardPromptDismissed = true }.font(.subheadline)
                        }
                        .multilineTextAlignment(.center)
                    } else {
                        Image(systemName: "waveform")
                            .resizable().scaledToFit().frame(height: 76)
                            .foregroundStyle(.teal)
                            .symbolEffect(.variableColor, isActive: model.phase == .recording)
                            .accessibilityHidden(true)
                        Text(
                            model.installed
                                ? "Dein Diktat bleibt auf diesem iPhone."
                                : "Lade einmalig das Whisper-Modell (ca. 626 MB). Danach kannst du offline diktieren."
                        )
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                switch model.phase {
                case .loading:
                    EmptyView()
                case .starting, .decoding:
                    ProgressView()
                case .idle:
                    Button(
                        model.installed ? "Diktieren" : "Modell laden",
                        systemImage: model.installed ? "mic.fill" : "arrow.down.circle.fill"
                    ) {
                        Task {
                            if model.installed { await model.start() } else { await model.setup() }
                        }
                    }.buttonStyle(.borderedProminent).controlSize(.extraLarge)
                case .recording:
                    HStack {
                        Button("Verwerfen") { Task { await model.finish(cancel: true) } }
                        Button("Fertig", systemImage: "stop.fill") { Task { await model.finish() } }
                            .buttonStyle(.borderedProminent).tint(.orange)
                    }.controlSize(.large)
                }
            }
            .padding()
            .navigationTitle("WhisperLocal")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Picker("Sprache", selection: $model.language) {
                        Text("Deutsch").tag("de")
                        Text("Englisch").tag("en")
                        Text("Automatisch").tag("")
                    }.disabled(model.phase != .idle)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Einrichtung", systemImage: "questionmark.circle") { showHelp = true }
                }
            }
            .onChange(of: model.text) { copied = false }
            .sheet(isPresented: $showHelp) { SetupView() }
        }.tint(.teal)
    }
}

private struct KeyboardSettingsButton: View {
    @Environment(\.openURL) private var openURL
    @State private var showFallback = false
    var onOpen: () -> Void = {}

    var body: some View {
        Button("Einstellungen öffnen", systemImage: "gearshape") {
            guard let url = URL(string: UIApplication.openSettingsURLString) else {
                showFallback = true
                return
            }
            openURL(url) { accepted in
                if accepted { onOpen() } else { showFallback = true }
            }
        }
        .alert("Tastatur manuell hinzufügen", isPresented: $showFallback) {
            Button("OK") {}
        } message: {
            Text(
                "Öffne Einstellungen › Allgemein › Tastatur › Tastaturen › Tastatur hinzufügen und wähle WhisperLocal."
            )
        }
    }
}

struct SetupView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("1 · Einrichten") {
                    Text(
                        "Lade das Modell. Die erste Vorbereitung kann einige Minuten dauern. Starte danach ein Diktat, um das Mikrofon freizugeben."
                    )
                    Text(
                        "Aktiviere WhisperLocal unter „Tastaturen“. Falls der Eintrag fehlt, öffne Einstellungen › Allgemein › Tastatur › Tastaturen › Tastatur hinzufügen. Vollzugriff ist nicht erforderlich."
                    )
                    KeyboardSettingsButton()
                }
                Section("2 · Diktieren") {
                    Text(
                        "Lege den Kurzbefehl „Diktat starten oder stoppen“ auf die Aktionstaste oder ins Kontrollzentrum. Aktiviere dafür Live-Aktivitäten."
                    )
                    Text(
                        "Alternativ starte hier und wechsle zur Ziel-App. Die Aufnahme endet nach 20 Sekunden ohne Sprache, 6 Sekunden Pause oder spätestens nach 5 Minuten."
                    )
                }
                Section("3 · Einfügen") {
                    Text(
                        "Wechsle über die Globustaste zu WhisperLocal. Tippe auf „Einfügen“. Während der Aufnahme kannst du das Einfügen im aktuellen Feld vormerken."
                    )
                    Text(
                        "Korrektur und Kurzfassung verwenden Apple Intelligence auf dem Gerät. Wenn das Modell nicht verfügbar ist, erhältst du das Original."
                    )
                }
            }.navigationTitle("Einrichtung").toolbar { Button("Fertig") { dismiss() } }
        }
    }
}
