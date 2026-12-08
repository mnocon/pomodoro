import Foundation

/// Persists lightweight user preferences such as sound mute state, daily desk-check pause,
/// and selected calendar identifiers.
public protocol PreferencesStoring: AnyObject {
    var soundsEnabled: Bool { get set }
    var deskChecksPausedUntil: Date? { get set }
    /// `nil` means no calendar selection has been persisted yet (default to enabled calendars on first auth).
    /// An empty set means the user explicitly unchecked all calendars.
    var selectedCalendarIDs: Set<String>? { get set }
}

public final class InMemoryPreferencesStore: PreferencesStoring {
    public var soundsEnabled: Bool
    public var deskChecksPausedUntil: Date?
    public var selectedCalendarIDs: Set<String>?

    public init(
        soundsEnabled: Bool = true,
        deskChecksPausedUntil: Date? = nil,
        selectedCalendarIDs: Set<String>? = nil
    ) {
        self.soundsEnabled = soundsEnabled
        self.deskChecksPausedUntil = deskChecksPausedUntil
        self.selectedCalendarIDs = selectedCalendarIDs
    }
}

public final class UserDefaultsPreferencesStore: PreferencesStoring {
    private let defaults: UserDefaults
    private static let soundsEnabledKey = "soundsEnabled"
    private static let deskChecksPausedUntilKey = "deskChecksPausedUntil"
    private static let selectedCalendarIDsKey = "selectedCalendarIDs"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var soundsEnabled: Bool {
        get {
            defaults.object(forKey: Self.soundsEnabledKey) == nil
                ? true
                : defaults.bool(forKey: Self.soundsEnabledKey)
        }
        set {
            defaults.set(newValue, forKey: Self.soundsEnabledKey)
        }
    }

    public var deskChecksPausedUntil: Date? {
        get {
            defaults.object(forKey: Self.deskChecksPausedUntilKey) as? Date
        }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Self.deskChecksPausedUntilKey)
            } else {
                defaults.removeObject(forKey: Self.deskChecksPausedUntilKey)
            }
        }
    }

    public var selectedCalendarIDs: Set<String>? {
        get {
            defaults.stringArray(forKey: Self.selectedCalendarIDsKey).map(Set.init)
        }
        set {
            if let newValue {
                defaults.set(Array(newValue).sorted(), forKey: Self.selectedCalendarIDsKey)
            } else {
                defaults.removeObject(forKey: Self.selectedCalendarIDsKey)
            }
        }
    }
}
