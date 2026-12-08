import Foundation

/// Persists lightweight user preferences such as sound mute state.
public protocol PreferencesStoring: AnyObject {
    var soundsEnabled: Bool { get set }
}

public final class InMemoryPreferencesStore: PreferencesStoring {
    public var soundsEnabled: Bool

    public init(soundsEnabled: Bool = true) {
        self.soundsEnabled = soundsEnabled
    }
}

public final class UserDefaultsPreferencesStore: PreferencesStoring {
    private let defaults: UserDefaults
    private static let soundsEnabledKey = "soundsEnabled"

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
}
