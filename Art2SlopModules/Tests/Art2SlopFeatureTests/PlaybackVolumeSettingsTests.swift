import Combine
import Foundation
import XCTest
@testable import Art2SlopFeature

final class PlaybackVolumeSettingsTests: XCTestCase {
    func testMissingSettingUsesExistingHalfVolumeDefault() async throws {
        try await MainActor.run {
            try withVolumeDefaults { defaults in
                let settings = PlaybackVolumeSettings(userDefaults: defaults)

                XCTAssertEqual(settings.volume, 0.5)
                XCTAssertEqual(defaults.double(forKey: "volumeSetting"), 0.5)
            }
        }
    }

    func testLoadsAndPersistsUsingTheExistingKey() async throws {
        try await MainActor.run {
            try withVolumeDefaults { defaults in
                defaults.set(0.23, forKey: "volumeSetting")
                let settings = PlaybackVolumeSettings(userDefaults: defaults)
                XCTAssertEqual(settings.volume, 0.23)

                settings.setVolume(0.71)
                let restored = PlaybackVolumeSettings(userDefaults: defaults)
                XCTAssertEqual(restored.volume, 0.71)
            }
        }
    }

    func testNormalizesInvalidStoredValues() async throws {
        try await MainActor.run {
            let cases: [(name: String, value: Any, expected: Double)] = [
                ("below range", -0.4, 0),
                ("above range", 1.3, 1),
                ("string", "loud", 0.5),
                ("Boolean", true, 0.5),
                ("NaN", Double.nan, 0.5),
                ("positive infinity", Double.infinity, 0.5),
                ("negative infinity", -Double.infinity, 0.5),
            ]

            for example in cases {
                try withVolumeDefaults { defaults in
                    defaults.set(example.value, forKey: "volumeSetting")
                    let settings = PlaybackVolumeSettings(userDefaults: defaults)

                    XCTAssertEqual(settings.volume, example.expected, example.name)
                    XCTAssertEqual(defaults.double(forKey: "volumeSetting"), example.expected, example.name)
                }
            }
        }
    }

    func testClampsFiniteWritesAndRejectsNonfiniteWritesWithoutPublishing() async throws {
        try await MainActor.run {
            try withVolumeDefaults { defaults in
                let settings = PlaybackVolumeSettings(userDefaults: defaults)
                var values: [Double] = []
                let subscription = settings.$volume.dropFirst().sink { values.append($0) }
                defer { subscription.cancel() }

                settings.setVolume(-2)
                XCTAssertEqual(settings.volume, 0)
                settings.setVolume(3)
                XCTAssertEqual(settings.volume, 1)
                settings.setVolume(0.25)
                settings.setVolume(.nan)
                settings.setVolume(.infinity)
                settings.setVolume(-Double.infinity)
                settings.setVolume(0.25)

                XCTAssertEqual(settings.volume, 0.25)
                XCTAssertEqual(defaults.double(forKey: "volumeSetting"), 0.25)
                XCTAssertEqual(values, [0, 1, 0.25])
            }
        }
    }

    func testEveryIntermediateVolumePublishesSynchronouslyAfterPersistence() async throws {
        try await MainActor.run {
            try withVolumeDefaults { defaults in
                let settings = PlaybackVolumeSettings(userDefaults: defaults)
                var emitted: [Double] = []
                var persistedAtEmission: [Double] = []
                let subscription = settings.$volume.dropFirst().sink { value in
                    emitted.append(value)
                    persistedAtEmission.append(defaults.double(forKey: "volumeSetting"))
                }
                defer { subscription.cancel() }

                for (index, value) in [0.1, 0.2, 0.3, 0.4].enumerated() {
                    settings.setVolume(value)
                    XCTAssertEqual(emitted.count, index + 1, "Gain must not wait for a run-loop turn or the drag to end")
                    XCTAssertEqual(emitted.last, value)
                    XCTAssertEqual(settings.volume, value)
                }

                XCTAssertEqual(emitted, [0.1, 0.2, 0.3, 0.4])
                XCTAssertEqual(persistedAtEmission, emitted)
            }
        }
    }

    func testInjectedDefaultsSuitesRemainIndependent() async throws {
        try await MainActor.run {
            try withVolumeDefaults { firstDefaults in
                try withVolumeDefaults { secondDefaults in
                    let first = PlaybackVolumeSettings(userDefaults: firstDefaults)
                    let second = PlaybackVolumeSettings(userDefaults: secondDefaults)

                    first.setVolume(0.2)
                    second.setVolume(0.8)

                    XCTAssertEqual(first.volume, 0.2)
                    XCTAssertEqual(second.volume, 0.8)
                    XCTAssertEqual(firstDefaults.double(forKey: "volumeSetting"), 0.2)
                    XCTAssertEqual(secondDefaults.double(forKey: "volumeSetting"), 0.8)
                }
            }
        }
    }
}

@MainActor
private func withVolumeDefaults(_ body: (UserDefaults) throws -> Void) throws {
    let suiteName = "PlaybackVolumeSettingsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    try body(defaults)
}
