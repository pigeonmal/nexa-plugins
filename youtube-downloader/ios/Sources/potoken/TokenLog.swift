import Foundation
import os

public enum TokenLog {
    public static func tag(_ tag: String) -> Logger {
        Logger(tag: tag)
    }

    public struct Logger {
        private let logger: os.Logger

        fileprivate init(tag: String) {
            logger = os.Logger(subsystem: Bundle.main.bundleIdentifier ?? "dev.nexa.youtube-downloader", category: tag)
        }

        public func d(_ message: String) {
            logger.debug("\(message, privacy: .public)")
        }

        public func w(_ message: String) {
            logger.warning("\(message, privacy: .public)")
        }

        public func e(_ message: String) {
            logger.error("\(message, privacy: .public)")
        }

        public func e(_ message: String, error: Error) {
            logger.error("\(message, privacy: .public): \(String(describing: error), privacy: .private)")
        }
    }
}
