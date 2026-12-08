import AppKit
import PomodoroCore

/// Plays soft built-in macOS system sounds for coordinator sound-cue intents.
final class SoundPlayer {
    func play(_ cue: SoundCue) {
        let (name, volume) = soundSpec(for: cue)
        let sound: NSSound?
        if let named = NSSound(named: NSSound.Name(name)) {
            sound = named.copy() as? NSSound ?? named
        } else {
            let url = URL(fileURLWithPath: "/System/Library/Sounds/\(name).aiff")
            sound = NSSound(contentsOf: url, byReference: true)
        }
        guard let sound else { return }
        sound.volume = volume
        sound.play()
    }

    private func soundSpec(for cue: SoundCue) -> (name: String, volume: Float) {
        switch cue {
        case .headsUp:
            return ("Tink", 0.25)
        case .taskComplete:
            return ("Glass", 0.35)
        case .breakComplete:
            return ("Pop", 0.30)
        case .windDown:
            return ("Submarine", 0.25)
        case .bedtime:
            return ("Submarine", 0.35)
        }
    }
}
