import AVFoundation

@MainActor
protocol PlaybackAudioSession: AnyObject {
    func resetConfiguration() throws
    func activate() throws
    func deactivate() throws
}

/// The system operations used by the playback session, injectable for failures.
@MainActor
protocol PlaybackAudioSessionDriver: AnyObject {
    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions
    ) throws

    func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws
}

extension AVAudioSession: PlaybackAudioSessionDriver {}

@MainActor
final class SystemPlaybackAudioSession: PlaybackAudioSession {
    private let session: any PlaybackAudioSessionDriver

    init(session: (any PlaybackAudioSessionDriver)? = nil) {
        self.session = session ?? AVAudioSession.sharedInstance()
    }

    func resetConfiguration() throws {
        // A media-services reset loses session policy. Reapply it without
        // activating audio until an explicit playback command arrives.
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
    }

    func activate() throws {
        try resetConfiguration()
        try session.setActive(true, options: [])
    }

    func deactivate() throws {
        // The owner stops its player first. This mixable session keeps the
        // existing policy of not requesting other apps to resume playback.
        try session.setActive(false, options: [])
    }
}
