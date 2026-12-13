import Foundation

/// Parsed representation of an inbound `pomodorobar://` URL command.
public enum URLCommand: Equatable, Hashable {
    public static let scheme = "pomodorobar"
    public static let defaultPauseMinutes = 30
    /// Upper bound on pause duration parsed from external URLs (7 days) to avoid
    /// arithmetic/date overflow on malformed huge inputs.
    public static let maxPauseMinutes = 7 * 24 * 60

    case endMeeting
    case start
    case startBreak(long: Bool)
    case endBreak
    case pause(minutes: Int)
    case resume

    public init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == Self.scheme,
              let host = components.host?.lowercased(),
              !host.isEmpty else {
            return nil
        }

        // Allow optional trailing slash(es), reject unexpected subpaths.
        let trimmedPath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard trimmedPath.isEmpty else {
            return nil
        }

        let queryItems = components.queryItems ?? []

        switch host {
        case "end-meeting":
            self = .endMeeting
        case "start":
            self = .start
        case "break":
            let rawLong = queryItems
                .first { $0.name.lowercased() == "long" }?
                .value?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let isLong = (rawLong == "true" || rawLong == "1")
            self = .startBreak(long: isLong)
        case "end-break":
            self = .endBreak
        case "pause":
            let rawMinutes = queryItems
                .first { $0.name.lowercased() == "minutes" }?
                .value?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let parsedMinutes: Int
            if let raw = rawMinutes,
               let value = Int(raw),
               value > 0,
               value <= Self.maxPauseMinutes {
                parsedMinutes = value
            } else {
                parsedMinutes = Self.defaultPauseMinutes
            }
            self = .pause(minutes: parsedMinutes)
        case "resume":
            self = .resume
        default:
            return nil
        }
    }
}
