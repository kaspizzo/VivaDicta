// Adapted from VivaDictaLiveActivity by Anton Novoselov.
import ActivityKit
import SwiftUI
import WidgetKit

@main
struct WhisperLocalActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingAttributes.self) { context in
            HStack {
                Label("WhisperLocal", systemImage: "waveform").bold()
                Text(context.state.start, style: .timer).monospacedDigit()
                StopButton(token: context.attributes.token)
            }.padding()
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("Diktat", systemImage: "waveform").foregroundStyle(.orange)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    StopButton(token: context.attributes.token)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.start, style: .timer).monospacedDigit()
                }
            } compactLeading: {
                Image(systemName: "waveform").foregroundStyle(.orange)
            } compactTrailing: {
                Text(context.state.start, style: .timer).monospacedDigit().frame(maxWidth: 50)
            } minimal: {
                Image(systemName: "mic.fill").foregroundStyle(.orange)
            }
        }
    }
}

private struct StopButton: View {
    let token: String
    var body: some View {
        Button(intent: StopRecording(token)) {
            Label("Stopp", systemImage: "stop.fill")
        }.buttonStyle(.borderedProminent).tint(.orange)
    }
}
