// Copyright © 2026 Anton Novoselov. All rights reserved.

#if !os(macOS)
    import AVFoundation
    import Foundation
    import os

    enum RecordingAudioSession {
        static func activate() throws {
            let session = AVAudioSession.sharedInstance()
            // VivaDicta automatic routing, including supported AirPods.
            var options: AVAudioSession.CategoryOptions = [.allowBluetoothHFP]
            options.insert(.bluetoothHighQualityRecording)
            do {
                try session.setCategory(.playAndRecord, mode: .default, options: options)
                try session.setActive(true)
            } catch {
                try session.setCategory(.playAndRecord, mode: .default, options: [.allowBluetoothHFP])
                try session.setActive(true)
            }
            try? session.setPreferredInput(nil)
        }

        static func deactivate() {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
#endif
