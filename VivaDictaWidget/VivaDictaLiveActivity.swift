// Adapted from VivaDictaLiveActivity by Anton Novoselov.
import ActivityKit
import SwiftUI
import WidgetKit

@main
struct WhisperLocalActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingAttributes.self) { context in
            // No transcript on the Lock Screen, even when notification previews are enabled.
            HStack {
                StageIcon(stage: context.state.stage)
                VStack(alignment: .leading) {
                    Text("WhisperLocal · " + context.attributes.mode).font(.caption).foregroundStyle(.secondary)
                    if context.state.stage == .recording {
                        Text(context.state.start, style: .timer).monospacedDigit()
                    } else {
                        Text(context.state.stage.title).font(.headline)
                    }
                }
                Spacer()
                if context.state.stage == .recording {
                    RecordingButtons(token: context.attributes.token)
                }
            }.padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack {
                        StageIcon(stage: context.state.stage)
                        Text(context.attributes.mode).font(.headline)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.stage == .recording {
                        Text(context.state.start, style: .timer).monospacedDigit()
                            .frame(width: 56).multilineTextAlignment(.trailing)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        if context.state.stage == .recording {
                            Text(
                                context.state.preview.isEmpty
                                    ? context.state.stage.title : context.state.preview
                            )
                            .lineLimit(2).truncationMode(.head).font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading).privacySensitive()
                            RecordingButtons(token: context.attributes.token).labelStyle(.titleAndIcon)
                        } else {
                            Text(context.state.stage.title).foregroundStyle(.secondary)
                        }
                    }
                }
            } compactLeading: {
                StageIcon(stage: context.state.stage)
            } compactTrailing: {
                if context.state.stage == .recording {
                    Text(context.state.start, style: .timer).monospacedDigit().frame(width: 46)
                } else {
                    Text(context.state.stage.shortLabel).font(.caption2)
                }
            } minimal: {
                StageIcon(stage: context.state.stage)
            }
        }
    }
}

extension RecordingAttributes.Stage {
    fileprivate var shortLabel: String {
        switch self {
        case .recording: "REC"
        case .starting, .transcribing, .correcting, .summarizing: "…"
        case .copied: "Kopiert"
        case .ready: "Öffnen"
        case .failed: "Fehler"
        }
    }
}

private struct StageIcon: View {
    let stage: RecordingAttributes.Stage
    var body: some View {
        switch stage {
        case .recording: Image(systemName: "waveform").foregroundStyle(.orange)
        case .starting, .transcribing, .correcting, .summarizing:
            Image(systemName: "ellipsis").foregroundStyle(.teal)
        case .copied: Image(systemName: "checkmark").foregroundStyle(.green)
        case .ready: Image(systemName: "doc.on.doc").foregroundStyle(.teal)
        case .failed: Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
        }
    }
}

private struct RecordingButtons: View {
    let token: String
    var body: some View {
        HStack(spacing: 14) {
            Button(intent: StopRecording(token, discard: true)) {
                Label("Verwerfen", systemImage: "trash")
            }.buttonStyle(.bordered).tint(.red)
            Button(intent: StopRecording(token)) {
                Label("Stopp", systemImage: "stop.fill")
            }.buttonStyle(.borderedProminent).tint(.teal)
        }
    }
}
