import Foundation

/// Persists lightweight user preferences such as sound mute state and daily desk-check pause.
public protocol PreferencesStoring: AnyObject {
    var soundsEnabled: Bool { get set }
    var deskChecksPausedUntil: Date? { get set }
}

public final class InMemoryPreferencesStore: PreferencesStoring {
    public var soundsEnabled: Bool
    public var deskChecksPausedUntil: Date?

    public init(soundsEnabled: Bool = true, deskChecksPausedUntil: Date? = nil) {
        self.soundsEnabled = soundsEnabled
        self.deskChecksPausedUntil = deskChecksPausedUntil
    }
}

public final class UserDefaultsPreferencesStore: PreferencesStoring {
    private let defaults: UserDefaults
    private static let soundsEnabledKey = "soundsEnabled"
    private static let deskChecksPausedUntilKey = "deskChecksPausedUntil"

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
}
