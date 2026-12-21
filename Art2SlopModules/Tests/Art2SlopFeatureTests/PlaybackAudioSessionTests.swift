import AVFoundation
import XCTest
@testable import Art2SlopFeature

final class PlaybackAudioSessionTests: XCTestCase {
    func testConfigurationResetDoesNotActivateOrDeactivateAudio() async {
        await MainActor.run {
            let driver = StubPlaybackAudioSessionDriver()
            let session = SystemPlaybackAudioSession(session: driver)

            XCTAssertNoThrow(try session.resetConfiguration())

            XCTAssertEqual(driver.events, [
                .category(.playback, .default, [.mixWithOthers])
            ], "Restoring session policy must leave activation to an explicit playback command.")
        }
    }

    func testConfigurationResetFailurePreservesErrorAndAllowsRetryBeforeActivation() async {
        await MainActor.run {
            let driver = StubPlaybackAudioSessionDriver()
            let expectedError = NSError(
                domain: "PlaybackAudioSessionTests.Reset",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Audio policy could not be restored after the reset."]
            )
            driver.categoryError = expectedError
            let session = SystemPlaybackAudioSession(session: driver)

            XCTAssertThrowsError(try session.resetConfiguration()) { error in
                XCTAssertTrue((error as NSError) === expectedError)
            }
            XCTAssertEqual(driver.events, [
                .category(.playback, .default, [.mixWithOthers])
            ])

            driver.categoryError = nil
            XCTAssertNoThrow(try session.resetConfiguration())
            XCTAssertEqual(driver.events, [
                .category(.playback, .default, [.mixWithOthers]),
                .category(.playback, .default, [.mixWithOthers])
            ], "A successful configuration retry must still leave the session inactive.")

            XCTAssertNoThrow(try session.activate())
            XCTAssertEqual(driver.events, [
                .category(.playback, .default, [.mixWithOthers]),
                .category(.playback, .default, [.mixWithOthers]),
                .category(.playback, .default, [.mixWithOthers]),
                .active(true, [])
            ], "Only an explicit activation should request active audio, after applying the policy again.")
        }
    }

    func testConfigurationFailurePreventsActivationAndPreservesError() async {
        await MainActor.run {
            let driver = StubPlaybackAudioSessionDriver()
            let expectedError = NSError(
                domain: "PlaybackAudioSessionTests.Configuration",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "The audio category could not be configured."]
            )
            driver.categoryError = expectedError
            let session = SystemPlaybackAudioSession(session: driver)

            XCTAssertThrowsError(try session.activate()) { error in
                XCTAssertTrue((error as NSError) === expectedError)
            }
            XCTAssertEqual(driver.events, [
                .category(.playback, .default, [.mixWithOthers])
            ], "A failed category change must not activate a session with an unintended policy.")
        }
    }

    func testActivationFailurePreservesErrorAndAllowsFreshRetry() async {
        await MainActor.run {
            let driver = StubPlaybackAudioSessionDriver()
            let expectedError = NSError(
                domain: "PlaybackAudioSessionTests.Activation",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Audio session activation was refused."]
            )
            driver.activationError = expectedError
            let session = SystemPlaybackAudioSession(session: driver)

            XCTAssertThrowsError(try session.activate()) { error in
                XCTAssertTrue((error as NSError) === expectedError)
            }
            XCTAssertEqual(driver.events, [
                .category(.playback, .default, [.mixWithOthers]),
                .active(true, [])
            ])

            driver.activationError = nil
            XCTAssertNoThrow(try session.activate())
            XCTAssertEqual(driver.events, [
                .category(.playback, .default, [.mixWithOthers]),
                .active(true, []),
                .category(.playback, .default, [.mixWithOthers]),
                .active(true, [])
            ], "A failed attempt must not be cached as an active session or block a later retry.")
        }
    }

    func testDeactivationFailureReachesOwnerWithoutChangingMixingPolicy() async {
        await MainActor.run {
            let driver = StubPlaybackAudioSessionDriver()
            let session = SystemPlaybackAudioSession(session: driver)
            XCTAssertNoThrow(try session.activate())
            let expectedError = NSError(
                domain: "PlaybackAudioSessionTests.Deactivation",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "An audio object was still running during deactivation."]
            )
            driver.deactivationError = expectedError

            XCTAssertThrowsError(try session.deactivate()) { error in
                XCTAssertTrue((error as NSError) === expectedError)
            }
            XCTAssertEqual(driver.events, [
                .category(.playback, .default, [.mixWithOthers]),
                .active(true, []),
                .active(false, [])
            ])
        }
    }
}

@MainActor
private final class StubPlaybackAudioSessionDriver: PlaybackAudioSessionDriver {
    enum Event: Equatable {
        case category(AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)
        case active(Bool, AVAudioSession.SetActiveOptions)
    }

    var events: [Event] = []
    var categoryError: Error?
    var activationError: Error?
    var deactivationError: Error?

    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions
    ) throws {
        events.append(.category(category, mode, options))
        if let categoryError {
            throw categoryError
        }
    }

    func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws {
        events.append(.active(active, options))
        if let error = active ? activationError : deactivationError {
            throw error
        }
    }
}
