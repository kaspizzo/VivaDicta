// Copyright © 2026 Anton Novoselov. All rights reserved.

#if !os(macOS)
    import AVFoundation
    import Foundation

    enum RecordingAudioSession {
        static func activate(mix: Bool) throws {
            let session = AVAudioSession.sharedInstance()
            var options: AVAudioSession.CategoryOptions = [.allowBluetoothHFP]
            if mix { options.insert(.mixWithOthers) }
            do {
                try session.setCategory(
                    .playAndRecord, mode: .default,
                    options: options.union(.bluetoothHighQualityRecording))
            } catch {
                // A route without high-quality Bluetooth support can still use HFP.
                try session.setCategory(.playAndRecord, mode: .default, options: options)
            }
            try session.setActive(true)
            try? session.setPreferredInput(nil)
        }

        static func deactivate() {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
#endif
