import AVFoundation
import AppIntents
import SwiftUI
import UIKit

@main
struct WhisperLocalApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var confirmKeyboardStart = false

    var body: some Scene {
        WindowGroup {
            DictationView()
                .onOpenURL { url in
                    if url == AppGroupCoordinator.setupURL {
                        confirmKeyboardStart = true
                    } else {
                        Task { await Dictation.shared.openRequest(url) }
                    }
                }
                .alert("Diktat starten?", isPresented: $confirmKeyboardStart) {
                    Button("Abbrechen", role: .cancel) {}
                    Button("Diktieren") { Task { await Dictation.shared.startFromKeyboard() } }
                } message: {
                    Text(
                        "WhisperLocal hat die Tastatur eingerichtet. Die Aufnahme beginnt erst nach deiner Bestätigung."
                    )
                }
                .task(id: phase) {
                    if phase == .active { await Dictation.shared.prepareOnOpen() }
                }
                .onChange(of: phase) { _, value in
                    if value == .active { Dictation.shared.resume() }
                }
                .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) {
                    guard
                        ($0.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                            == AVAudioSession.InterruptionType.began.rawValue
                    else { return }
                    Task { await Dictation.shared.finish(source: .interruption) }
                }
        }
    }
}

struct DictationView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var model = Dictation.shared
    @AppStorage("gesturePromptDismissed") private var gesturePromptDismissed = false
    @State private var showHelp = false
    @Environment(\.scenePhase) private var scene

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Picker("Text", selection: model.phase == .idle ? $model.mode : .constant(model.recordingMode)) {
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
                        Text(model.loadStart, style: .timer).monospacedDigit()
                        Text(
                            model.installed
                                ? "Das Modell ist auf dem iPhone gespeichert."
                                : "Die erste Vorbereitung kann einige Minuten dauern."
                        )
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
                        Text("Live-Vorschau · vorläufig").font(.caption).foregroundStyle(.secondary)
                    } else if model.phase == .decoding {
                        Text("Vorläufig · Whisper verarbeitet das Diktat").font(.caption).foregroundStyle(
                            .secondary)
                    } else if model.phase == .idle {
                        HStack {
                            if model.raw != model.text {
                                Button("Original") { Task { await model.useOriginal() } }
                            }
                            Button(model.copied ? "Erneut kopieren" : "Kopieren", systemImage: "doc.on.doc") {
                                Task { await model.copyResult() }
                            }
                            Button("Löschen", systemImage: "trash", role: .destructive) { model.clear() }
                                .labelStyle(.iconOnly)
                        }.buttonStyle(.bordered)
                        Text(
                            model.copied
                                ? "60 Sekunden verfügbar. Fehlt der Vorschlag der Apple-Tastatur, tippe auf den Cursor und dann auf „Einsetzen“."
                                : "Tippe auf „Kopieren“ und dann im Textfeld auf „Einsetzen“."
                        )
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                } else {
                    Spacer()
                    if model.phase == .idle && model.installed && !gesturePromptDismissed {
                        VStack(spacing: 14) {
                            Image(systemName: "hand.tap").font(.largeTitle).foregroundStyle(.teal)
                                .accessibilityHidden(true)
                            Text("Mit der Apple-Tastatur diktieren").font(.headline)
                            Text(
                                "Tippe zweimal auf die Rückseite für Korrektur oder dreimal für eine Kurzfassung. Richte die Gesten einmalig ein."
                            )
                            .foregroundStyle(.secondary)
                            Button("Kurzbefehle einrichten", systemImage: "square.stack.3d.up") {
                                gesturePromptDismissed = true
                                showHelp = true
                            }.buttonStyle(.bordered)
                            Button("Überspringen") { gesturePromptDismissed = true }.font(.subheadline)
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
            .sheet(isPresented: $showHelp) { SetupView() }
        }.tint(colorScheme == .dark ? .teal : Color(red: 0.02, green: 0.42, blue: 0.41))
    }
}

private struct KeyboardSettingsButton: View {
    @Environment(\.openURL) private var openURL
    @State private var showFallback = false

    var body: some View {
        Button("Einstellungen öffnen", systemImage: "gearshape") {
            guard let url = URL(string: UIApplication.openSettingsURLString) else {
                showFallback = true
                return
            }
            openURL(url) { accepted in
                if !accepted { showFallback = true }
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
    @Environment(\.scenePhase) private var scene
    @State private var permission = AVAudioApplication.shared.recordPermission

    var body: some View {
        NavigationStack {
            List {
                if !Dictation.shared.installed || permission != .granted {
                    Section("Vor dem ersten Diktat") {
                        if !Dictation.shared.installed {
                            Text(
                                "Lade zuerst das Modell auf der Startseite. Die Vorbereitung kann einige Minuten dauern."
                            )
                        }
                        if permission == .undetermined {
                            Button("Mikrofon freigeben", systemImage: "mic") {
                                Task {
                                    _ = await AVAudioApplication.requestRecordPermission()
                                    permission = AVAudioApplication.shared.recordPermission
                                }
                            }
                        } else if permission == .denied {
                            Text("Erlaube den Mikrofonzugriff in den Einstellungen für WhisperLocal.")
                            Link(
                                "App-Einstellungen öffnen",
                                destination: URL(string: UIApplication.openSettingsURLString)!)
                        }
                    }
                }
                Section("1 · Deine App-Kurzbefehle") {
                    Label("2×  Diktat mit Korrektur", systemImage: "waveform")
                    Label("3×  Diktat als Kurzfassung", systemImage: "text.alignleft")
                    Text("Beide Kurzbefehle sind vorbereitet. Die Aktionstaste bleibt zum Stummschalten frei.")
                    ShortcutsLink()
                }
                Section("2 · Gesten zuweisen") {
                    Text(
                        "Öffne Einstellungen › Bedienungshilfen › Tippen › Auf Rückseite tippen. Wähle bei Doppeltippen die Korrektur und bei Dreimal tippen die Kurzfassung."
                    )
                    DisclosureGroup("Ein Kurzbefehl fehlt in der Liste?") {
                        Text(
                            "Öffne oben die Kurzbefehle. Tippe auf „…“ beim gewünschten Eintrag, dann auf „In neuem Kurzbefehl verwenden“. Speichere ihn unter demselben Namen und wähle ihn in den Einstellungen aus."
                        )
                    }
                }
                Section("3 · Diktieren und einsetzen") {
                    Text(
                        "Entsperre das iPhone und lass Live-Aktivitäten zu. Öffne ein Textfeld und tippe hinten. Falls beide Mikrofonstarts im Hintergrund scheitern, fragt iOS vor dem Wechsel zu WhisperLocal nach. Mit „Abbrechen“ bleibst du in deiner App. Sprich, sobald der Timer läuft. Du kannst dann zurück zur Ziel-App wechseln."
                    )
                    Text(
                        "Tippe erneut oder pausiere sechs Sekunden. In der Dynamic Island siehst du die letzten Wörter. Halte sie für eine längere Vorschau, Stopp und Verwerfen gedrückt. Ohne Sprache endet die Aufnahme nach 20 Sekunden, spätestens nach fünf Minuten."
                    )
                    Text(
                        "Grün bedeutet „Kopiert“. Fehlt der Vorschlag der Apple-Tastatur, tippe in der Notiz auf den Cursor und dann auf „Einsetzen“. Die Kopie bleibt 60 Sekunden auf diesem iPhone."
                    )
                    Text(
                        "Bei „Kopieren“ die Dynamic Island gedrückt halten und „Text kopieren“ wählen. Falls iOS den Zugriff blockiert, tippe auf „In der App kopieren“ und kehre danach zum Textfeld zurück."
                    )
                    Text(
                        "Apple Intelligence bearbeitet den Text lokal. Ist das Modell nicht verfügbar, bleibt das Original erhalten."
                    )
                }
                Section {
                    DisclosureGroup("Automatisch zur App zurückkehren") {
                        Text(
                            "Wenn WhisperLocal beim Start kurz erscheint, kannst du deinen persönlichen Kurzbefehl ergänzen. Setze „Aktuelle App abrufen“ vor die Diktataktion und „App öffnen“ dahinter. Wähle als App die Variable aus dem ersten Schritt. Manche Apps verlieren beim Wechsel den Cursor."
                        )
                    }
                }
                Section("Optional · WhisperLocal-Tastatur") {
                    Text(
                        "Aktiviere WhisperLocal unter „Tastaturen“ ohne Vollzugriff. Falls der Eintrag fehlt, öffne Einstellungen › Allgemein › Tastatur › Tastaturen › Tastatur hinzufügen."
                    )
                    KeyboardSettingsButton()
                    Text(
                        "Wechsle mit der Globustaste zu WhisperLocal. „Diktieren“ öffnet die App und startet das Diktat. Beim ersten Mal kann eine Bestätigung erforderlich sein. Kehre zum Textfeld zurück und tippe nach dem Stopp auf „Einfügen“. Für „Nach Stopp einfügen“ bleibst du im selben Feld und stoppst über die Dynamic Island oder die Geste."
                    )
                }
            }
            .onChange(of: scene) { _, value in
                if value == .active { permission = AVAudioApplication.shared.recordPermission }
            }
            .navigationTitle("Einrichtung").toolbar { Button("Fertig") { dismiss() } }
        }
    }
}
