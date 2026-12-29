// Adapted from VivaDictaLiveActivity by Anton Novoselov.
import ActivityKit
import SwiftUI
import WidgetKit

@main
struct WhisperLocalActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingAttributes.self) { context in
            // No transcript on the Lock Screen, even when notification previews are enabled.
            let stage = context.state.displayStage(stale: context.isStale)
            HStack(spacing: 12) {
                Image(systemName: stage.symbol).font(.title2).foregroundStyle(stage.tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text("WhisperLocal · " + context.attributes.mode).font(.caption).foregroundStyle(.secondary)
                    if stage == .recording {
                        RecordingTimer(start: context.state.start)
                    } else {
                        Text(stage.title).font(.headline)
                    }
                }
                Spacer(minLength: 4)
                if stage == .recording {
                    RecordingButtons(token: context.attributes.token).labelStyle(.iconOnly)
                } else if stage.needsCopy {
                    CopyAction(token: context.attributes.token, stage: stage).labelStyle(.iconOnly)
                }
            }
            .padding()
            .widgetURL(stage.needsCopy ? RecordingAttributes.copyURL(token: context.attributes.token) : nil)
        } dynamicIsland: { context in
            let stage = context.state.displayStage(stale: context.isStale)
            let token = context.attributes.token
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(
                        stage == .recording ? context.attributes.mode : stage.headline,
                        systemImage: stage.symbol
                    )
                    .font(.subheadline.weight(.semibold)).foregroundStyle(stage.tint)
                    .lineLimit(1).minimumScaleFactor(0.82).padding(.leading, 3)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if stage == .recording {
                        RecordingTimer(start: state.start).foregroundStyle(stage.tint).padding(.trailing, 4)
                    } else if stage.needsCopy, let expires = state.expires {
                        Text(
                            timerInterval: expires.addingTimeInterval(-60)...expires, countsDown: true,
                            showsHours: false
                        )
                        .font(.subheadline.monospacedDigit()).frame(width: 46).foregroundStyle(
                            .white.opacity(0.82)
                        )
                        .padding(.trailing, 4).accessibilityLabel("Verbleibende Zeit")
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 10) {
                        if stage == .recording {
                            Text(state.preview.isEmpty ? stage.title : state.preview)
                                .lineLimit(2).truncationMode(.head).font(.body)
                                .frame(maxWidth: .infinity, alignment: .leading).privacySensitive()
                            RecordingButtons(token: token).labelStyle(.titleAndIcon)
                        } else if stage.needsCopy {
                            CopyAction(token: token, stage: stage)
                        } else {
                            Text(stage.detail).font(.subheadline).multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .padding(.horizontal, 10).padding(.bottom, 6)
                }
            } compactLeading: {
                if stage == .recording && !state.compactPreview.isEmpty {
                    RecordingTimer(start: state.start).foregroundStyle(stage.tint)
                } else {
                    StageIcon(stage: stage)
                }
            } compactTrailing: {
                if stage == .recording {
                    if state.compactPreview.isEmpty {
                        RecordingTimer(start: state.start)
                    } else {
                        Text(state.compactPreview).font(.system(size: 13, weight: .medium))
                            .lineLimit(1).minimumScaleFactor(0.85).truncationMode(.head)
                            .frame(maxWidth: 74).privacySensitive()
                    }
                } else if stage.needsCopy {
                    Text(stage.shortLabel)
                        .font(.system(size: 12, weight: .bold)).lineLimit(1).minimumScaleFactor(0.84)
                        .padding(.horizontal, 8).frame(height: 23)
                        .foregroundStyle(.black).background(stage.tint, in: Capsule())
                } else {
                    Text(stage.shortLabel).font(.system(size: 12, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.84).foregroundStyle(stage.tint)
                }
            } minimal: {
                StageIcon(stage: stage)
            }
            .widgetURL(stage.needsCopy ? RecordingAttributes.copyURL(token: token) : nil)
            .contentMargins(.leading, 12, for: .compactLeading)
            .contentMargins(.trailing, stage.needsCopy ? 7 : 12, for: .compactTrailing)
            .contentMargins([.horizontal, .bottom], 18, for: .expanded)
        }
    }
}

private struct RecordingTimer: View {
    let start: Date
    var body: some View {
        Text(
            timerInterval: start...start.addingTimeInterval(RecordingAttributes.maximumDuration),
            countsDown: false, showsHours: false
        )
        .font(.system(size: 14, weight: .semibold).monospacedDigit())
        .lineLimit(1).minimumScaleFactor(0.8)
        .multilineTextAlignment(.center).frame(width: 40)
    }
}

extension RecordingAttributes.Stage {
    fileprivate var shortLabel: String {
        switch self {
        case .starting: "Start"
        case .recording: "Aufnahme"
        case .transcribing: "Text …"
        case .correcting: "Korrektur"
        case .summarizing: "Kürzen"
        case .copied: "Kopiert"
        case .ready: "Kopieren"
        case .openToCopy: "Öffnen"
        case .expired: "Ende"
        case .failed: "Fehler"
        }
    }

    fileprivate var headline: String {
        switch self {
        case .ready, .openToCopy: "Diktat fertig"
        case .transcribing, .correcting, .summarizing: "WhisperLocal"
        default: shortLabel
        }
    }

    fileprivate var detail: String {
        switch self {
        case .copied: "Auf den Cursor tippen und „Einsetzen“ wählen."
        default: title
        }
    }

    fileprivate var symbol: String {
        switch self {
        case .starting: "mic.fill"
        case .recording: "waveform"
        case .transcribing: "waveform.and.mic"
        case .correcting: "pencil.line"
        case .summarizing: "text.alignleft"
        case .copied: "checkmark.circle.fill"
        case .ready: "doc.on.doc.fill"
        case .openToCopy: "arrow.up.forward.app.fill"
        case .expired: "clock"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    fileprivate var tint: Color {
        switch self {
        case .starting, .recording: .orange
        case .transcribing, .correcting, .summarizing: .cyan
        case .copied: .green
        case .ready, .openToCopy: Color(red: 0.39, green: 0.91, blue: 0.83)
        case .expired: .secondary
        case .failed: .yellow
        }
    }
}

private struct StageIcon: View {
    let stage: RecordingAttributes.Stage
    var body: some View {
        Image(systemName: stage.symbol)
            .font(.system(size: 15, weight: .semibold)).foregroundStyle(stage.tint)
            .accessibilityLabel(stage.title)
    }
}

private struct CopyAction: View {
    let token: String
    let stage: RecordingAttributes.Stage

    var body: some View {
        Group {
            if stage == .ready {
                Button(intent: CopyDictation(token)) {
                    actionLabel("Text kopieren", symbol: "doc.on.doc.fill")
                }
            } else if let url = RecordingAttributes.copyURL(token: token) {
                Link(destination: url) {
                    actionLabel("In der App kopieren", symbol: "arrow.up.forward.app.fill")
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func actionLabel(_ title: LocalizedStringKey, symbol: String) -> some View {
        Label(title, systemImage: symbol).font(.subheadline.weight(.semibold))
            .foregroundStyle(.black).padding(.horizontal, 18).frame(minHeight: 40)
            .background(stage.tint, in: Capsule()).contentShape(Capsule())
    }
}

private struct RecordingButtons: View {
    let token: String
    var body: some View {
        HStack(spacing: 12) {
            Button(intent: StopRecording(token, discard: true)) {
                Label("Verwerfen", systemImage: "trash")
            }.buttonStyle(.bordered).tint(.red)
            Button(intent: StopRecording(token)) {
                Label("Stopp", systemImage: "stop.fill")
            }.buttonStyle(.borderedProminent).tint(Color(red: 0.02, green: 0.43, blue: 0.42))
        }.font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.82)
    }
}
