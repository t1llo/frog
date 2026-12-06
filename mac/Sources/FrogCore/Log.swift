public import os

/// Frog's logging: one subsystem, a category per feature or service. `log stream --predicate
/// 'subsystem == "xyz.beffa.frog"'` shows it all.
public struct Log: Sendable {
    public static let subsystem = "xyz.beffa.frog"
    public let logger: Logger

    public init(category: String) {
        logger = Logger(subsystem: Self.subsystem, category: category)
    }

    public func debug(_ message: String) { logger.debug("\(message, privacy: .public)") }
    public func info(_ message: String) { logger.info("\(message, privacy: .public)") }
    public func error(_ message: String) { logger.error("\(message, privacy: .public)") }
    public func fault(_ message: String) { logger.fault("\(message, privacy: .public)") }
}
