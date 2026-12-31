import Foundation
import os

// MARK: - FuguangLogCategory & FuguangLogLevel

/// Subsystem log categories for structured unified logging and in-memory diagnostics export.
public enum FuguangLogCategory: String, CaseIterable, Sendable {
    case camera
    case dockkit
    case voice
    case agent
    case network
    case storage
    case grading
    case ui
}

/// Severity levels mirrored across `os.Logger` and the 200-entry diagnostics ring buffer.
public enum FuguangLogLevel: String, Sendable {
    case debug = "DEBUG"
    case info = "INFO"
    case warning = "WARN"
    case error = "ERROR"
}

// MARK: - FuguangLog

/// Lightweight, thread-safe unified logger backed by `os.Logger` plus a 200-entry in-memory ring buffer
/// with mandatory secret redaction (`sk-...` and `Bearer ...`) prior to emission or retention.
public enum FuguangLog: Sendable {
    public static let subsystem = "com.fuguang.cameraman"
    public static let maxBufferedEntries = 200

    private static let ringBuffer = OSAllocatedUnfairLock<[String]>(initialState: [])

    private static let skTokenRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"sk-[A-Za-z0-9_-]{8,}"#,
        options: []
    )
    private static let bearerTokenRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?i)\bBearer\s+[A-Za-z0-9._-]{8,}"#,
        options: []
    )

    // MARK: - Secret Redaction

    /// Redacts API keys (`sk-...`) and HTTP `Bearer ...` credentials before logging or exporting.
    public static func redactSecrets(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var output = text
        if let bearerRegex = bearerTokenRegex {
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = bearerRegex.stringByReplacingMatches(
                in: output,
                options: [],
                range: range,
                withTemplate: "Bearer ***REDACTED***"
            )
        }
        if let skRegex = skTokenRegex {
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = skRegex.stringByReplacingMatches(
                in: output,
                options: [],
                range: range,
                withTemplate: "sk-***REDACTED***"
            )
        }
        return output
    }

    // MARK: - Public Logging API

    public static func debug(_ message: String, category: FuguangLogCategory) {
        record(level: .debug, message: message, category: category)
    }

    public static func info(_ message: String, category: FuguangLogCategory) {
        record(level: .info, message: message, category: category)
    }

    public static func warning(_ message: String, category: FuguangLogCategory) {
        record(level: .warning, message: message, category: category)
    }

    public static func warning(_ message: String, error: Error, category: FuguangLogCategory) {
        record(level: .warning, message: "\(message) | \(error.localizedDescription)", category: category)
    }

    public static func error(_ message: String, category: FuguangLogCategory) {
        record(level: .error, message: message, category: category)
    }

    public static func error(_ message: String, error: Error, category: FuguangLogCategory) {
        record(level: .error, message: "\(message) | \(error.localizedDescription)", category: category)
    }

    // MARK: - Ring Buffer Inspection & Diagnostics Export

    /// Returns up to `limit` most recent formatted log entries (oldest to newest).
    public static func recentEntries(limit: Int = maxBufferedEntries) -> [String] {
        guard limit > 0 else { return [] }
        return ringBuffer.withLock { entries in
            if entries.count <= limit {
                return entries
            }
            return Array(entries.suffix(limit))
        }
    }

    /// Formats the in-memory ring buffer into a plain-text diagnostics report safe for user sharing.
    public static func exportDiagnosticsText(appVersion: String = "") -> String {
        let timestamp = formattedTimestamp(Date())
        let trimmedVersion = appVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedVersion: String
        if trimmedVersion.hasPrefix("v") || trimmedVersion.hasPrefix("V") {
            normalizedVersion = String(trimmedVersion.dropFirst())
        } else {
            normalizedVersion = trimmedVersion
        }
        let versionLine = normalizedVersion.isEmpty
            ? "Fuguang Diagnostics"
            : "Fuguang Diagnostics (v\(normalizedVersion))"
        let entries = recentEntries(limit: maxBufferedEntries)
        var lines: [String] = [
            "=== \(versionLine) ===",
            "Exported: \(timestamp)",
            "Entries: \(entries.count)/\(maxBufferedEntries)",
            "---"
        ]
        if entries.isEmpty {
            lines.append("(no log entries)")
        } else {
            lines.append(contentsOf: entries)
        }
        return lines.joined(separator: "\n")
    }

    /// Clears all buffered diagnostic entries (primarily for unit tests and user privacy resets).
    public static func clearBuffer() {
        ringBuffer.withLock { $0.removeAll(keepingCapacity: false) }
    }

    // MARK: - Internal Implementation

    private static func record(level: FuguangLogLevel, message: String, category: FuguangLogCategory) {
        let safeMessage = redactSecrets(message)
        let formatted = "[\(formattedTimestamp(Date()))] [\(level.rawValue)] [\(category.rawValue)] \(safeMessage)"

        ringBuffer.withLock { entries in
            entries.append(formatted)
            if entries.count > maxBufferedEntries {
                entries.removeFirst(entries.count - maxBufferedEntries)
            }
        }

        let logger = Logger(subsystem: subsystem, category: category.rawValue)
        switch level {
        case .debug:
            logger.debug("\(safeMessage, privacy: .public)")
        case .info:
            logger.info("\(safeMessage, privacy: .public)")
        case .warning:
            logger.warning("\(safeMessage, privacy: .public)")
        case .error:
            logger.error("\(safeMessage, privacy: .public)")
        }
    }

    private static func formattedTimestamp(_ date: Date) -> String {
        date.formatted(
            Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        )
    }
}
