@preconcurrency import AVFoundation
import ActivityKit
import FoundationModels
import Observation
import Speech
import UIKit
import UniformTypeIdentifiers
import os

enum Mode: String, CaseIterable {
    case raw = "Wörtlich"
    case correct = "Korrektur"
    case summary = "Kurzfassung"
}

@MainActor @Observable
final class Dictation {
    static let shared = Dictation()
    enum Phase { case idle, loading, starting, recording, decoding }
    private(set) var phase: Phase = .idle
    private(set) var id = UUID()
    private(set) var text = ""
    private(set) var raw = ""
    private(set) var status = "Bereit"
    private(set) var level: Float = 0
    private(set) var seconds = 0
    private(set) var progress: Double?
    private(set) var sharedResult = true
    var mode: Mode = Mode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .correct {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "mode") }
    }
    var language = UserDefaults.standard.string(forKey: "language") ?? "de" {
        didSet { UserDefaults.standard.set(language, forKey: "language") }
    }
    var installed = UserDefaults.standard.bool(forKey: "prepared")
    private var ready = false
    private let diagnostics = DictationDiagnostics()
    private let recorder = AudioRecorder()
    private let engine = WhisperEngine(modelStore: ModelStore())
    private let group = AppGroupCoordinator()
    private var activityID: String?
    private var copyActivityID: String?
    private var confirmation: Task<Void, Never>?
    private var cancelStart = false
    private var automaticStop: ContinuousClock.Instant?
    enum StopSource: String, Codable { case app, shortcut, keyboard, island, automatic, interruption }
    enum ShortcutAction: String { case start, stop, cancelStartup, wait }

    static func shortcutAction(phase: Phase, sinceAutomaticStop: Duration?) -> ShortcutAction {
        switch phase {
        case .recording: .stop
        case .starting: .cancelStartup
        case .loading, .decoding: .wait
        case .idle: (sinceAutomaticStop ?? .seconds(2)) < .seconds(1) ? .wait : .start
        }
    }

    func receiveShortcut() -> ShortcutAction {
        let action = Self.shortcutAction(
            phase: phase, sinceAutomaticStop: automaticStop?.duration(to: .now))
        UserDefaults.standard.set(action.rawValue, forKey: "lastShortcutAction")
        if action == .cancelStartup { cancelStart = true }
        return action
    }
    private var recordingStart = Date.now
    private(set) var recordingMode: Mode = .correct
    private(set) var copied = false
    private var clock: Task<Void, Never>?
    private var draft: Task<Void, Never>?
    private var speechPreview: Task<Void, Never>?
    private var displayPreview: Task<Void, Never>?
    private var lastLocalUpdate: ContinuousClock.Instant?
    private var previewSource: DictationDiagnostics.Preview = .none
    private var firstPreviewMS = -1
    private var expiry: Task<Void, Never>?
    private var began = ContinuousClock.now
    private var deadline: Date?
    private var decodingTime: UIBackgroundTaskIdentifier = .invalid
    private var languageHint: String? { language.isEmpty ? nil : language }

    init() {
        try? group.prepareKeyboard()
        // A pending copy can outlive the app. Keep only the matching, unexpired take.
        let existing = Activity<RecordingAttributes>.activities
        let saved = group.read()
        if let saved, saved.phase == .result,
            let activity = existing.first(where: {
                $0.attributes.token == saved.id.uuidString && $0.content.state.stage.needsCopy
            })
        {
            id = saved.id
            text = saved.text
            raw = saved.text
            status = "Diktat fertig"
            copyActivityID = activity.id
            expireSoon(until: saved.expires)
        }
        let abandoned = existing.map(\.id).filter { $0 != copyActivityID }
        if !abandoned.isEmpty {
            Task {
                for id in abandoned { await Self.send(id, state: nil, final: true) }
            }
        }
        // Remove an abandoned result after an earlier suspension or crash.
        if saved == nil { group.clear() }
    }

    func clear() {
        confirmation?.cancel()
        confirmation = nil
        dismissCopyActivity()
        expiry?.cancel()
        deadline = nil
        group.clear()
        text = ""
        raw = ""
        status = "Bereit"
        copied = false
        sharedResult = true
    }

    func resume() {
        try? group.prepareKeyboard()
        if let deadline, deadline <= Date.now { clear() }
        if phase == .idle, group.read() == nil { group.clear() }
    }

    func openRequest(_ url: URL) async {
        if url.host == "copy" {
            let take = id
            for _ in 0..<40 {
                if UIApplication.shared.applicationState == .active { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard take == id, UIApplication.shared.applicationState == .active else { return }
            if copyActivityID != nil, url == RecordingAttributes.copyURL(token: id.uuidString) {
                await copyResult(route: .link)
            } else if phase == .idle || phase == .loading, text.isEmpty,
                let saved = Self.recoverResult(for: url, from: group)
            {
                // iOS may have evicted the app between transcription and a tap.
                // Recover only the matching result, without extending its lifetime.
                id = saved.id
                text = saved.text
                raw = saved.text
                expireSoon(until: saved.expires)
                let confirmed = await copyText(saved.text, take: saved.id, route: .link)
                guard id == saved.id, deadline == saved.expires else { return }
                copied = confirmed
                status = confirmed ? "Kopiert · 60 Sekunden" : "Kopie nicht bestätigt"
            }
            return
        }
        guard let action = group.consume(url) else { return }
        switch action {
        case .stop(let take):
            guard take == id, phase == .recording else { return }
            await finish(source: .keyboard)
        case .start:
            await startFromKeyboard()
        }
    }

    static func recoverResult(for url: URL, from source: AppGroupCoordinator, now: Date = .now) -> Handoff? {
        guard let item = source.read(now: now), item.phase == .result,
            url == RecordingAttributes.copyURL(token: item.id.uuidString)
        else { return nil }
        return item
    }

    func startFromKeyboard() async {
        // A cold URL launch can precede scene activation or overlap warmup.
        for _ in 0..<180 {
            if UIApplication.shared.applicationState == .active && phase != .loading { break }
            try? await Task.sleep(for: .milliseconds(50))
            if Task.isCancelled { return }
        }
        guard UIApplication.shared.applicationState == .active, phase == .idle else { return }
        await start(fromKeyboard: true)
    }

    private(set) var loadStart = Date()

    func prepareOnOpen() async {
        guard installed, !ready, phase == .idle, copyActivityID == nil,
            UIApplication.shared.applicationState == .active
        else {
            return
        }
        await setup(allowDownload: false)
    }

    func setup(allowDownload: Bool = true) async {
        guard phase == .idle else { return }
        phase = .loading
        loadStart = .now
        let previous = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = previous }
        progress = nil
        defer {
            phase = .idle
            progress = nil
        }
        status = installed ? "Whisper wird lokal geladen …" : "Whisper wird vorbereitet …"
        await engine.setProgressHandlers(
            onDownloadProgress: { [weak self] fraction in
                Task { @MainActor in
                    guard let self, self.phase == .loading else { return }
                    self.status = "Whisper wird heruntergeladen …"
                    self.progress = fraction
                }
            },
            onLoadStarted: { [weak self] in
                Task { @MainActor in
                    guard let self, self.phase == .loading else { return }
                    self.status = self.installed ? "Whisper wird lokal geladen …" : "Whisper wird vorbereitet …"
                    self.progress = nil
                }
            })
        do {
            if allowDownload { try await engine.ensureLoaded() } else { try await engine.warmLocalModel() }
            ready = true
            installed = true
            UserDefaults.standard.set(true, forKey: "prepared")
            status = "Bereit"
        } catch {
            status = "Modell nicht geladen. Prüfe Speicher und Verbindung und versuche es erneut."
            installed = false
            UserDefaults.standard.set(false, forKey: "prepared")
        }
    }

    func start(
        requested: Mode? = nil,
        fromKeyboard: Bool = false,
        bringForward: (@MainActor () async throws -> Bool)? = nil
    ) async {
        let shortcut = bringForward != nil
        guard phase == .idle else { return }
        let take = UUID()
        diagnostics.begin(take, origin: shortcut ? .shortcut : (fromKeyboard ? .keyboard : .app))
        guard installed else {
            diagnostics.update(take) { $0.status = .missingModel }
            status = "Bitte zuerst das Modell in WhisperLocal laden."
            return
        }
        if shortcut && AVAudioApplication.shared.recordPermission != .granted {
            diagnostics.update(take) { $0.status = .permissionDenied }
            status = "Bitte gib das Mikrofon zuerst in WhisperLocal frei."
            return
        }
        if !ready && !shortcut && !fromKeyboard {
            await setup()
            guard ready, phase == .idle, UIApplication.shared.applicationState == .active else {
                diagnostics.update(take) { $0.status = ready ? .cancelled : .missingModel }
                return
            }
        }
        phase = .starting
        cancelStart = false
        automaticStop = nil
        let permitted =
            AVAudioApplication.shared.recordPermission == .granted
            ? true : await AVAudioApplication.requestRecordPermission()
        guard permitted else {
            diagnostics.update(take) { $0.status = .permissionDenied }
            phase = .idle
            status = "Erlaube WhisperLocal den Mikrofonzugriff in den Einstellungen."
            return
        }

        guard !cancelStart else {
            diagnostics.update(take) { $0.status = .cancelled }
            phase = .idle
            status = "Start abgebrochen"
            return
        }
        recordingMode = requested ?? mode
        id = take
        clear()
        seconds = 0
        status = "Mikrofon wird gestartet …"
        do {
            if ActivityAuthorizationInfo().areActivitiesEnabled {
                let state = RecordingAttributes.ContentState(.starting)
                activityID = try? Activity.request(
                    attributes: RecordingAttributes(
                        token: id.uuidString, mode: recordingMode.rawValue),
                    content: ActivityContent(
                        state: state, staleDate: .now.addingTimeInterval(RecordingAttributes.maximumDuration)),
                    pushType: nil
                ).id
            }
            if shortcut && activityID == nil {
                diagnostics.update(take) { $0.status = .activityUnavailable }
                phase = .idle
                status = "Aktiviere Live-Aktivitäten oder starte in der App."
                return
            }
            try await startMicrophone(bringForward: bringForward)
            if cancelStart {
                _ = recorder.stop()
                throw CancellationError()
            }
            diagnostics.update(take) { $0.status = .recording }
            recordingStart = .now
            began = .now
            phase = .recording
            status = "Ich höre zu …"
            publish(.recording)
            monitor()
            // On a cold shortcut launch start capturing before Core ML loads the cached model.
            // WhisperEngine coalesces this request with any concurrent preview or final decode.
            if !ready {
                Task {
                    do {
                        try await engine.ensureLoaded()
                        ready = true
                    } catch {
                        // The final decode can retry. No audio leaves the device.
                    }
                }
            }
            await updateActivity(.recording)
        } catch let failure as MicrophoneFailure {
            diagnostics.update(take) { $0.status = .startBlocked }
            await endActivity()
            fail(failure.message)
        } catch {
            diagnostics.update(take) { $0.status = .cancelled }
            await endActivity()
            fail("Aufnahmestart abgebrochen. Du kannst direkt in WhisperLocal diktieren.")
        }
    }

    private func startMicrophone(bringForward: (@MainActor () async throws -> Bool)?) async throws {
        let take = id
        try await MicrophoneStart.run(
            background: bringForward != nil && UIApplication.shared.applicationState != .active,
            session: .system,
            start: { profile in
                guard !cancelStart else { throw CancellationError() }
                try recorder.start(profile)
            },
            report: { attempt in diagnostics.update(take) { $0.attempts.append(attempt) } },
            bringForward: {
                guard !cancelStart else { throw CancellationError() }
                return try await bringForward?() ?? false
            })
    }

    private func monitor() {
        let currentID = id
        clock = Task {
            var lastSample = 0
            var lastAdvance = ContinuousClock.now
            while !Task.isCancelled, phase == .recording, currentID == id {
                let now = ContinuousClock.now
                let snapshot = recorder.snapshot
                let elapsed = Double(snapshot.count) / 16_000
                level = snapshot.level
                seconds = Int(elapsed)
                if snapshot.count != lastSample {
                    lastSample = snapshot.count
                    lastAdvance = now
                }
                let limit = Double(RecordingActivity.limitSeconds)
                let remaining = snapshot.activity.remaining(at: elapsed, lead: 20, pause: 6, limit: limit)
                if remaining <= 0 || began.duration(to: now) >= .seconds(limit)
                    || snapshot.failed || !recorder.running || lastAdvance.duration(to: now) > .seconds(3)
                {
                    await finish(source: .automatic)
                    return
                }
                try? await Task.sleep(for: .milliseconds(90))
            }
        }
        lastLocalUpdate = nil
        firstPreviewMS = -1
        previewSource = .none
        if let languageHint {
            speechPreview = Task {
                defer { if id == currentID { speechPreview = nil } }
                await LocalSpeechPreview.run(language: languageHint, recorder: recorder) { value in
                    guard self.phase == .recording, self.id == currentID,
                        self.recorder.snapshot.activity.hasSpeech
                    else { return }
                    self.acceptPreview(value, from: .local)
                }
            }
        }
        // Keep the keyboard and Island responsive even while a model is loading.
        displayPreview = Task {
            var shown = ""
            var refreshed = ContinuousClock.now
            while !Task.isCancelled, phase == .recording, currentID == id {
                let preview = UIApplication.shared.isProtectedDataAvailable ? text : ""
                let changed = shown != preview
                if changed || refreshed.duration(to: .now) >= .seconds(15) {
                    publish(.recording)
                    refreshed = .now
                }
                if changed {
                    shown = preview
                    await updateActivity(.recording, preview: preview)
                }
                try? await Task.sleep(for: .milliseconds(450))
            }
        }
        draft = Task {
            var lastSampledSound: TimeInterval?
            while !Task.isCancelled, phase == .recording, currentID == id {
                try? await Task.sleep(for: .milliseconds(650))
                guard !Task.isCancelled, currentID == id else { return }
                let activity = recorder.snapshot.activity
                guard activity.hasSpeech, activity.lastSound != lastSampledSound,
                    !hasRecentLocalPreview
                else { continue }
                if speechPreview != nil, began.duration(to: .now) < .seconds(2) { continue }
                lastSampledSound = activity.lastSound
                if let sample = try? await engine.preview(samples: recorder.preview(), language: languageHint),
                    !Task.isCancelled, phase == .recording, currentID == id, !hasRecentLocalPreview
                {
                    acceptPreview(sample, from: .whisper)
                }
            }
        }
    }

    private var hasRecentLocalPreview: Bool {
        guard let lastLocalUpdate else { return false }
        return lastLocalUpdate.duration(to: .now) < .seconds(3)
    }

    private func acceptPreview(_ value: String, from source: DictationDiagnostics.Preview) {
        let cleaned = HallucinationFilter.strip(value.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !cleaned.isEmpty else { return }
        if source == .local { lastLocalUpdate = .now }
        if firstPreviewMS < 0 { firstPreviewMS = Self.elapsedMS(since: began) }
        previewSource = source
        text = cleaned
    }

    private static func elapsedMS(since start: ContinuousClock.Instant) -> Int {
        let elapsed = start.duration(to: .now).components
        return Int(elapsed.seconds) * 1000 + Int(elapsed.attoseconds / 1_000_000_000_000_000)
    }

    func finish(cancel: Bool = false, source: StopSource = .app) async {
        guard phase == .recording else { return }
        phase = .decoding
        // The timer may itself be the caller. Never cancel the final decode with it.
        clock = nil
        displayPreview?.cancel()
        displayPreview = nil
        speechPreview?.cancel()
        speechPreview = nil
        let pending = draft
        pending?.cancel()
        draft = nil
        if !cancel {
            decodingTime = UIApplication.shared.beginBackgroundTask(withName: "Diktat abschließen") {
                Task { @MainActor in self.releaseBackgroundTime() }
            }
        }
        let samples = recorder.stop()
        let take = id
        diagnostics.update(take) {
            $0.stop = source
            $0.status = cancel ? .discarded : .processing
            $0.preview = previewSource
        }
        level = 0
        if cancel {
            clear()
        } else {
            status = "Transkribiere …"
            publish(.decoding)
        }
        defer {
            if source == .automatic || source == .interruption { automaticStop = .now }
            releaseBackgroundTime()
        }
        if cancel {
            await endActivity()
            await pending?.value
            phase = .idle
            return
        }
        let stopped = ContinuousClock.now
        var durations: [String: Int] = ["preview": firstPreviewMS]
        diagnostics.update(take) { $0.milliseconds = durations }
        defer {
            diagnostics.update(take) { $0.milliseconds = durations }
        }
        do {
            // Stop the system timer before waiting for a slow or non-cooperative
            // Whisper preview. Still serialize final inference with the preview.
            await Self.announceStop(before: pending) { await updateActivity(.transcribing) }
            durations["wait"] = Self.elapsedMS(since: stopped)
            diagnostics.update(take) { $0.milliseconds = durations }
            let decodeStart = ContinuousClock.now
            let result = try await engine.transcribe(samples: samples, language: languageHint)
            durations["whisper"] = Self.elapsedMS(since: decodeStart)
            diagnostics.update(take) { $0.milliseconds = durations }
            raw = HallucinationFilter.strip(result)
            guard !raw.isEmpty else {
                diagnostics.update(take) { $0.status = .noSpeech }
                await endActivity(.failed)
                fail("Keine Sprache erkannt.")
                return
            }
            text = raw
            status = "Diktat bereit"
            let mode = recordingMode
            if mode != .raw {
                if SystemLanguageModel.default.availability == .available {
                    status = mode == .summary ? "Fasse zusammen …" : "Korrigiere …"
                    await updateActivity(mode == .summary ? .summarizing : .correcting)
                    let cleanStart = ContinuousClock.now
                    let processor = LLMPostProcessor(
                        timeoutSeconds: mode == .summary ? 10 : 6, summarize: mode == .summary)
                    text = (try? await processor.clean(text: raw)) ?? raw
                    durations["cleanup"] = Self.elapsedMS(since: cleanStart)
                    status = text == raw ? "Original beibehalten" : mode.rawValue + " bereit"
                } else {
                    status = "Apple Intelligence nicht verfügbar · Original"
                }
            }
            let expiration = Date.now.addingTimeInterval(60)
            publish(.result, expires: expiration)
            diagnostics.update(take) {
                $0.status = .result
                $0.keyboardHandoff = sharedResult
            }
            copied = await copyText(text, take: take, route: .automatic)
            durations["result"] = Self.elapsedMS(since: stopped)
            if copied {
                status += " · kopiert"
                await endActivity(.copied)
                phase = .idle
                expireSoon(until: expiration)
            } else {
                // A failed clipboard write must not hide a successful keyboard handoff.
                // Keep one explicit, take-bound copy action available while the result is valid.
                status = sharedResult ? "In der WhisperLocal-Tastatur bereit" : "Diktat bereit"
                copyActivityID = activityID
                activityID = nil
                phase = .idle
                expireSoon(until: expiration)
                if let copyActivityID {
                    await Self.send(
                        copyActivityID, state: .init(.ready, expires: expiration), final: false,
                        staleDate: expiration)
                }
            }
        } catch {
            diagnostics.update(take) { $0.status = .transcriptionFailed }
            await endActivity(.failed)
            fail("Transkription fehlgeschlagen. Bitte in der App erneut versuchen.")
        }
    }

    static func announceStop(before preview: Task<Void, Never>?, notify: () async -> Void) async {
        await notify()
        await preview?.value
    }

    func useOriginal() async {
        guard phase == .idle, !raw.isEmpty, let deadline, deadline > .now else { return }
        text = raw
        publish(.result)
        expireSoon()
        await copyResult(route: .original)
    }

    private func copyText(_ value: String, take: UUID, route: DictationDiagnostics.CopyRoute) async -> Bool {
        let context = DictationDiagnostics.Context.current
        let confirmed = await DictationClipboard.copy(value)
        diagnostics.recordCopy(take, route: route, context: context, confirmed: confirmed)
        return confirmed
    }

    func copyFromIsland(token: String) async {
        guard copyActivityID != nil, id.uuidString == token else { return }
        await copyResult(route: .island)
    }

    private var copying = false
    func copyResult(route: DictationDiagnostics.CopyRoute = .manual) async {
        guard !copying, phase == .idle, let deadline, deadline > .now else { return }
        copying = true
        defer { copying = false }
        let take = id
        let content = text
        let confirmed = await copyText(content, take: take, route: route)
        guard id == take, phase == .idle, text == content, self.deadline == deadline else { return }
        copied = confirmed
        status = copied ? "Kopiert · 60 Sekunden" : "Kopie nicht bestätigt"
        guard let copyActivityID else { return }
        if confirmed {
            self.copyActivityID = nil
            await showCopied(copyActivityID)
        } else if route == .island {
            await Self.send(
                copyActivityID, state: .init(.openToCopy, expires: deadline), final: false, staleDate: deadline)
        }
    }

    private func dismissCopyActivity() {
        guard let copyActivityID else { return }
        self.copyActivityID = nil
        Task { await Self.send(copyActivityID, state: nil, final: true) }
    }

    private func fail(_ message: String) {
        phase = .idle
        text = ""
        raw = ""
        status = message
        publish(.failed)
        expireSoon()
    }

    private func publish(_ state: Handoff.Phase, expires: Date = .now.addingTimeInterval(60)) {
        let value = Handoff(
            id: id, phase: state, text: state == .failed ? status : (state == .decoding ? "" : text),
            expires: expires)
        do {
            try group.publish(value)
            sharedResult = true
        } catch { sharedResult = false }
    }

    private func expireSoon(until date: Date = .now.addingTimeInterval(60)) {
        deadline = date
        expiry?.cancel()
        expiry = Task {
            try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
            if !Task.isCancelled, deadline == date { clear() }
        }
    }

    private func releaseBackgroundTime() {
        guard decodingTime != .invalid else { return }
        UIApplication.shared.endBackgroundTask(decodingTime)
        decodingTime = .invalid
    }

    private func updateActivity(_ stage: RecordingAttributes.Stage, preview: String = "") async {
        guard let activityID else { return }
        await Self.send(
            activityID, state: .init(stage, preview: preview, start: recordingStart), final: false,
            timestamp: .now)
    }

    private func endActivity(_ stage: RecordingAttributes.Stage? = nil) async {
        guard let activityID else { return }
        self.activityID = nil
        if stage == .copied {
            await showCopied(activityID)
        } else {
            await Self.send(activityID, state: stage.map { .init($0) }, final: true)
        }
    }

    /// The shortcut and the copy button must return as soon as the copy is complete.
    /// Keep the checkmark visible independently, ending it early on the next take.
    private func showCopied(_ identifier: String) async {
        confirmation?.cancel()
        let application = UIApplication.shared
        let time = application.beginBackgroundTask(withName: "Kopierbestätigung")
        await Self.send(identifier, state: .init(.copied), final: false, staleDate: .now.addingTimeInterval(5))
        confirmation = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            await Self.send(identifier, state: nil, final: true)
            if time != .invalid { application.endBackgroundTask(time) }
        }
    }

    private nonisolated static func send(
        _ id: String, state: RecordingAttributes.ContentState?, final: Bool, timestamp: Date = .now,
        staleDate: Date? = nil
    ) async {
        guard let current = Activity<RecordingAttributes>.activities.first(where: { $0.id == id })
        else { return }
        let expiry =
            state?.stage == .recording
            ? (state?.start ?? timestamp).addingTimeInterval(RecordingAttributes.maximumDuration)
            : Date.now.addingTimeInterval(final ? 5 : 320)
        let content = state.map { ActivityContent(state: $0, staleDate: staleDate ?? expiry) }
        if final {
            // Ending immediately removes the Dynamic Island before the confirmation is visible.
            if let content {
                await current.update(content)
                try? await Task.sleep(for: .milliseconds(1500))
            }
            await current.end(content, dismissalPolicy: state == nil ? .immediate : .after(expiry))
        } else if let content {
            await current.update(content, timestamp: timestamp)
        }
    }
}

@MainActor
enum DictationClipboard {
    static func copy(_ text: String, to board: UIPasteboard = .general) async -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let previous = board.changeCount
        board.setItems(
            [[UTType.utf8PlainText.identifier: text, UTType.plainText.identifier: text]],
            options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(60)])
        return await confirmWrite(previous: previous) { board.changeCount }
    }

    /// UIKit can defer changeCount until the end of the run loop. Do not retry
    /// the write (which could overwrite another copy), or inspect clipboard text.
    static func confirmWrite(previous: Int, count: () -> Int) async -> Bool {
        if count() != previous { return true }
        for delay in [30, 70, 150] {
            try? await Task.sleep(for: .milliseconds(delay))
            if count() != previous { return true }
        }
        return false
    }
}

/// Only installed on-device language assets are eligible. No download or network recognizer.
@MainActor
enum LocalSpeechPreview {
    static func run(language: String, recorder: AudioRecorder, receive: @escaping @MainActor (String) -> Void)
        async
    {
        guard !Task.isCancelled else { return }
        let matches: (Locale) -> Bool = { $0.language.languageCode?.identifier == language }
        if SpeechTranscriber.isAvailable,
            let locale = await SpeechTranscriber.installedLocales.first(where: matches)
        {
            let module = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
            await stream(module, recorder: recorder, receive: receive) { String($0.text.characters) }
        } else if let locale = await DictationTranscriber.installedLocales.first(where: matches) {
            let module = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
            await stream(module, recorder: recorder, receive: receive) { String($0.text.characters) }
        }
    }

    private static func stream<M: SpeechModule>(
        _ module: M, recorder: AudioRecorder,
        receive: @escaping @MainActor (String) -> Void,
        textFor: @escaping @MainActor (M.Result) -> String
    ) async {
        guard !Task.isCancelled,
            let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]),
            let source = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
            let converter = AVAudioConverter(from: source, to: format)
        else { return }
        guard !Task.isCancelled else { return }
        let analyzer = SpeechAnalyzer(modules: [module])
        let (input, writer) = AsyncStream.makeStream(
            of: AnalyzerInput.self, bufferingPolicy: .bufferingNewest(24))
        let consumer = Task { @MainActor in
            var committed = ""
            do {
                for try await result in module.results {
                    guard !Task.isCancelled else { return }
                    let segment = textFor(result)
                    let text = String((committed + segment).suffix(240))
                    if result.isFinal { committed = text }
                    receive(text)
                }
            } catch { return }
        }
        defer {
            writer.finish()
            consumer.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
        do {
            try await analyzer.start(inputSequence: input)
            var cursor = 0
            while !Task.isCancelled {
                let samples = recorder.chunk(from: cursor)
                guard !samples.isEmpty else {
                    try await Task.sleep(for: .milliseconds(100))
                    continue
                }
                cursor += samples.count
                guard let block = makeInput(samples, converter: converter) else { return }
                if case .terminated = writer.yield(block) { return }
            }
        } catch { return }
    }

    nonisolated static func makeInput(_ samples: [Float], converter: AVAudioConverter) -> AnalyzerInput? {
        guard !samples.isEmpty else { return nil }
        let frames = AVAudioFrameCount(samples.count)
        let count = ceil(Double(frames) * converter.outputFormat.sampleRate / converter.inputFormat.sampleRate)
        guard let input = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: frames),
            let channel = input.floatChannelData?[0],
            let output = AVAudioPCMBuffer(
                pcmFormat: converter.outputFormat, frameCapacity: AVAudioFrameCount(count) + 32)
        else { return nil }
        input.frameLength = frames
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        let supplied = OSAllocatedUnfairLock(initialState: false)
        let status = converter.convert(to: output, error: nil) { _, flag in
            let used = supplied.withLock { value in
                defer { value = true }
                return value
            }
            flag.pointee = used ? .noDataNow : .haveData
            return used ? nil : input
        }
        guard status != .error, output.frameLength > 0 else { return nil }
        return AnalyzerInput(buffer: output)
    }
}
