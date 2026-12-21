import Combine
import CoreFoundation
import Foundation

/// The app's playback gain, separate from the device's system volume.
/// Share one instance across Settings and the active playback session.
@MainActor
final class PlaybackVolumeSettings: ObservableObject {
    @Published private(set) var volume: Double

    private let userDefaults: UserDefaults
    private static let key = "volumeSetting"
    private static let defaultVolume = 0.5

    static func clearPreference(in defaults: UserDefaults) {
        defaults.removeObject(forKey: key)
    }

    init(userDefaults: UserDefaults) {
        self.userDefaults = userDefaults

        let initialVolume: Double
        if let stored = userDefaults.object(forKey: Self.key) as? NSNumber,
           CFGetTypeID(stored) != CFBooleanGetTypeID(),
           let normalized = Self.normalized(stored.doubleValue) {
            initialVolume = normalized
        } else {
            initialVolume = Self.defaultVolume
        }

        volume = initialVolume
        // Repair invalid persisted values so a later launch reads valid gain.
        userDefaults.set(initialVolume, forKey: Self.key)
    }

    func setVolume(_ value: Double) {
        guard let normalized = Self.normalized(value) else { return }

        // Persist before publishing. Subscribers use the emitted value because
        // @Published sends it from willSet, before `volume` itself is updated.
        userDefaults.set(normalized, forKey: Self.key)
        guard volume != normalized else { return }
        volume = normalized
    }

    private static func normalized(_ value: Double) -> Double? {
        guard value.isFinite else { return nil }
        return min(max(value, 0), 1)
    }
}
