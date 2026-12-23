import Foundation
#if canImport(os)
import os
#endif

/// CoreLog writes agtermCore's diagnostics: the unified log on macOS, else the host's sink or standard error.
public struct CoreLog: Sendable {
    #if canImport(os)
    private let logger: Logger
    #else
    private let category: String
    private static let sink = Locked<(@Sendable (String) -> Void)?>(nil)

    /// setSink sends every line to `sink` instead of standard error, for a host without one (a GUI process).
    public static func setSink(_ sink: (@Sendable (String) -> Void)?) {
        Self.sink.withLock { $0 = sink }
    }
    #endif

    public init(category: String) {
        #if canImport(os)
        logger = Logger(subsystem: "com.umputun.agterm", category: category)
        #else
        self.category = category
        #endif
    }

    public func notice(_ message: String) {
        #if canImport(os)
        logger.notice("\(message, privacy: .public)")
        #else
        emit("[\(category)] \(message)", .debug)
        #endif
    }

    public func error(_ message: String) {
        #if canImport(os)
        logger.error("\(message, privacy: .public)")
        #else
        emit("[\(category)] error: \(message)", .error)
        #endif
    }

    #if !canImport(os)
    private func emit(_ line: String, _ level: LogLevel) {
        guard level <= LogState.level else { return }
        if let sink = Self.sink.withLock({ $0 }) { sink(line) } else { StandardError.line(line) }
    }
    #endif
}
