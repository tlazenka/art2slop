import AVFoundation
import Foundation
import Speech
import Art2SlopCore

/// What speech recognition heard in one file, on the file's timeline.
struct TelevisionTranscript: Equatable, Sendable {
    /// BCP-47, such as en-US.
    var locale: String
    var engine: TranscriptEngine
    var segments: [TranscriptSegment]
}

/// Why a file was not transcribed. The queue decides what each one means for
/// the file's transcription workflow.
enum TelevisionTranscriptionFailure: Error, Equatable {
    /// The file has no audio track: it is skipped.
    case noAudio
    /// The device's language is not one this device can recognize: skipped.
    case unsupportedLanguage
    /// Recognition cannot run yet: no permission, no on-device model yet, or
    /// the recognizer is busy. The file waits for a later attempt.
    case notReady(String)
    /// The audio could not be read: the attempt failed and is retried later.
    case unreadable(String)
}

protocol TelevisionTranscribing: Sendable {
    func transcribe(_ url: URL) async throws -> TelevisionTranscript
}

/// On-device speech recognition in the device's language: SpeechAnalyzer on
/// iOS 26 and later, otherwise SFSpeechRecognizer with on-device recognition
/// required. Audio never leaves the device. The system may download its
/// speech model for the language; the app itself makes no network requests.
struct TelevisionSpeechTranscriber: TelevisionTranscribing {
    var locale: Locale = .autoupdatingCurrent

    func transcribe(_ url: URL) async throws -> TelevisionTranscript {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            throw TelevisionTranscriptionFailure.notReady("Speech recognition is not allowed for art2slop.")
        }
        if #available(iOS 26.0, *) {
            return try await TelevisionSpeechAnalyzerEngine(locale: locale).transcribe(url)
        }
        return try await TelevisionSpeechRecognizerEngine(locale: locale).transcribe(url)
    }

    /// Asks once, from the foreground, whether the app may use speech
    /// recognition; a background task never asks. True when it may.
    @MainActor
    static func requestAuthorization() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        default:
            return false
        }
    }
}

/// The audio track of a video or audio file as mono PCM buffers in one
/// format, read with AVAssetReader, so a video's sound is recognized like an
/// audio file's.
struct TelevisionAudioReader {
    let url: URL
    /// Mono, 32-bit float or 16-bit integer samples, at any rate.
    let format: AVAudioFormat

    /// Calls `receive` with each buffer in order and the frame it starts at.
    func read(_ receive: (AVAudioPCMBuffer, AVAudioFramePosition) async throws -> Void) async throws {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = tracks.first else { throw TelevisionTranscriptionFailure.noAudio }
        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw TelevisionTranscriptionFailure.unreadable(error.localizedDescription)
        }
        let isInteger = format.commonFormat == .pcmFormatInt16
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: isInteger ? 16 : 32,
            AVLinearPCMIsFloatKey: !isInteger,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw TelevisionTranscriptionFailure.unreadable("The audio track cannot be decoded.")
        }
        reader.add(output)
        guard reader.startReading() else {
            throw TelevisionTranscriptionFailure.unreadable(reader.error?.localizedDescription ?? "Reading did not start.")
        }
        defer {
            if reader.status == .reading { reader.cancelReading() }
        }
        var position: AVAudioFramePosition = 0
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let frames = CMSampleBufferGetNumSamples(sample)
            guard frames > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { continue }
            buffer.frameLength = AVAudioFrameCount(frames)
            let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
                sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList
            )
            guard status == noErr else {
                throw TelevisionTranscriptionFailure.unreadable("Audio samples could not be copied (\(status)).")
            }
            try await receive(buffer, position)
            position += AVAudioFramePosition(frames)
        }
        if reader.status == .failed {
            throw TelevisionTranscriptionFailure.unreadable(reader.error?.localizedDescription ?? "Reading the audio failed.")
        }
    }

    /// Mono `format`'s sample format at its rate: what this reader produces.
    static func mono(like format: AVAudioFormat) -> AVAudioFormat? {
        let common: AVAudioCommonFormat = format.commonFormat == .pcmFormatInt16 ? .pcmFormatInt16 : .pcmFormatFloat32
        return AVAudioFormat(commonFormat: common, sampleRate: format.sampleRate, channels: 1, interleaved: false)
    }
}
