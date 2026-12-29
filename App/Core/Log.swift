import os

enum Log {
    private static let logger = Logger(subsystem: "io.github.kaspizzo.WhisperLocal", category: "model")
    static func info(_ message: String) { logger.debug("\(message, privacy: .private)") }
    static func warn(_ message: String) { logger.warning("\(message, privacy: .private)") }
}
