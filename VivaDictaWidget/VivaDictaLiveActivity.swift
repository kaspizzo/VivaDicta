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
            HStack(spacing: 10) {
                StageIcon(stage: stage)
                VStack(alignment: .leading) {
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
                }
            }.padding()
                .widgetURL(stage == .ready ? RecordingAttributes.copyURL(token: context.attributes.token) : nil)
        } dynamicIsland: { context in
            let stage = context.state.displayStage(stale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 5) {
                        StageIcon(stage: stage)
                        Text(context.attributes.mode).font(.subheadline.weight(.semibold))
                            .lineLimit(1).minimumScaleFactor(0.78)
                    }.padding(.leading, 3)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if stage == .recording {
                        RecordingTimer(start: context.state.start).padding(.trailing, 4)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 8) {
                        if stage == .recording {
                            Text(context.state.preview.isEmpty ? stage.title : context.state.preview)
                                .lineLimit(2).truncationMode(.head).font(.subheadline)
                                .frame(maxWidth: .infinity, alignment: .leading).privacySensitive()
                            RecordingButtons(token: context.attributes.token)
                                .labelStyle(.titleAndIcon).padding(.horizontal, 10)
                        } else if stage == .ready,
                            let url = RecordingAttributes.copyURL(token: context.attributes.token)
                        {
                            Link(destination: url) {
                                Label("Text kopieren", systemImage: "doc.on.doc")
                                    .font(.subheadline.bold()).padding(.horizontal, 16).padding(.vertical, 8)
                                    .background(.teal.opacity(0.25), in: Capsule())
                            }
                        } else {
                            Text(stage.title).font(.subheadline).multilineTextAlignment(.center)
                        }
                    }.padding(.horizontal, 6).padding(.bottom, 4)
                }
            } compactLeading: {
                if stage == .recording && !context.state.compactPreview.isEmpty {
                    RecordingTimer(start: context.state.start).foregroundStyle(.orange)
                } else {
                    StageIcon(stage: stage).font(.system(size: 14, weight: .semibold))
                }
            } compactTrailing: {
                if stage == .recording {
                    if context.state.compactPreview.isEmpty {
                        RecordingTimer(start: context.state.start)
                    } else {
                        Text(context.state.compactPreview)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1).minimumScaleFactor(0.85).truncationMode(.head)
                            .frame(maxWidth: 76)
                            .privacySensitive()
                    }
                } else {
                    Text(stage.shortLabel).font(.system(size: 12, weight: .medium))
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            } minimal: {
                StageIcon(stage: stage).font(.system(size: 13, weight: .semibold))
            }
            .widgetURL(stage == .ready ? RecordingAttributes.copyURL(token: context.attributes.token) : nil)
            .contentMargins(.leading, 11, for: .compactLeading)
            .contentMargins(.trailing, 12, for: .compactTrailing)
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
        .font(.system(size: 14, weight: .medium).monospacedDigit())
        .lineLimit(1).minimumScaleFactor(0.8)
        .multilineTextAlignment(.center).frame(width: 40)
    }
}

extension RecordingAttributes.Stage {
    fileprivate var shortLabel: String {
        switch self {
        case .recording: "REC"
        case .starting: "Start"
        case .transcribing, .correcting, .summarizing: "Text"
        case .copied: "Kopiert"
        case .ready: "Kopieren"
        case .expired: "Ende"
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
        case .expired: Image(systemName: "clock")
        case .failed: Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
        }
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
