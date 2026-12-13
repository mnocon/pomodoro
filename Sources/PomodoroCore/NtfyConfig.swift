import Foundation
import Security

/// Configuration for publishing break-end alerts to ntfy.
/// Stored in `~/Library/Application Support/PomodoroBar/ntfy.json` (outside git)
/// because public ntfy.sh topic names act as shared secrets.
public struct NtfyConfig: Codable, Equatable {
    public var serverURL: String
    public var topic: String
    public var enabled: Bool

    public static let defaultServerURL = "https://ntfy.sh"
    public static let defaultTopicPrefix = "marek-pomodoro"
    public static let fileName = "ntfy.json"

    public init(
        serverURL: String = NtfyConfig.defaultServerURL,
        topic: String,
        enabled: Bool = true
    ) {
        self.serverURL = serverURL
        self.topic = topic
        self.enabled = enabled
    }

    /// Generates a random topic name such as `marek-pomodoro-a3f9c21b8e04`.
    public static func generateTopic(prefix: String = defaultTopicPrefix) -> String {
        var bytes = [UInt8](repeating: 0, count: 6)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for index in bytes.indices {
                bytes[index] = UInt8.random(in: 0...UInt8.max, using: &rng)
            }
        }
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        return "\(prefix)-\(hex)"
    }

    /// Full publish URL (`<serverURL>/<topic>`), or `nil` if `serverURL` or `topic` is empty/invalid.
    public var publishURL: URL? {
        let trimmedServer = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedServer.isEmpty, !trimmedTopic.isEmpty else { return nil }
        guard let base = URL(string: trimmedServer) else { return nil }
        return base.appendingPathComponent(trimmedTopic, isDirectory: false)
    }

    /// Loads `ntfy.json` from `url`, or creates one with a freshly generated topic if missing.
    /// If the file exists but cannot be decoded, returns `nil` without overwriting the user's file.
    public static func loadOrCreate(
        at url: URL,
        topicGenerator: () -> String = { generateTopic() }
    ) -> NtfyConfig? {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            guard let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode(NtfyConfig.self, from: data) else {
                return nil
            }
            return decoded
        }

        let created = NtfyConfig(
            serverURL: defaultServerURL,
            topic: topicGenerator(),
            enabled: true
        )
        let parentDir = url.deletingLastPathComponent()
        try? fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(created) {
            try? data.write(to: url, options: .atomic)
        }
        return created
    }
}

/// Payload for an outgoing ntfy push notification.
public struct NtfyNotification: Equatable {
    public let title: String
    public let message: String
    public let priority: Int
    public let tags: [String]

    public init(
        title: String,
        message: String,
        priority: Int = 4,
        tags: [String] = ["tomato"]
    ) {
        self.title = title
        self.message = message
        self.priority = priority
        self.tags = tags
    }

    /// Standard break-ended notification including the next expected desk posture.
    public static func breakEnded(nextExpectedPosition: DeskPosition) -> NtfyNotification {
        NtfyNotification(
            title: "Break's over",
            message: "Time to get back — next pomodoro: \(nextExpectedPosition.label)",
            priority: 4,
            tags: ["tomato"]
        )
    }
}
