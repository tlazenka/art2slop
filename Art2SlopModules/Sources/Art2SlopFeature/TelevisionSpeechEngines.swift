import AVFoundation
import CoreMedia
import Foundation
import Speech
import Art2SlopCore

/// iOS 26 and later: SpeechAnalyzer with a SpeechTranscriber, which is made
/// for long recordings. Each final result becomes one timed segment.
@available(iOS 26.0, *)
struct TelevisionSpeechAnalyzerEngine {
    let locale: Locale

    func transcribe(_ url: URL) async throws -> TelevisionTranscript {
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else {
            throw TelevisionTranscriptionFailure.unsupportedLanguage
        }
        let transcriber = SpeechTranscriber(
            locale: supported, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange]
        )
        try await Self.installModel(for: transcriber)
        guard let best = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]),
              let format = TelevisionAudioReader.mono(like: best) else {
            throw TelevisionTranscriptionFailure.notReady("Speech analysis offered no audio format.")
        }
        // The analyzer reads a file at its own pace, so the audio track goes
        // to a temporary file first: memory stays flat however long the video.
        let audio = try await Self.extractAudio(from: url, format: format)
        defer { try? FileManager.default.removeItem(at: audio) }
        let file = try AVAudioFile(forReading: audio)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        async let segments = Self.collect(transcriber)
        do {
            if let end = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            await analyzer.cancelAndFinishNow()
            throw error
        }
        return TelevisionTranscript(
            locale: supported.identifier(.bcp47), engine: .speechAnalyzer, segments: try await segments
        )
    }

    /// The speech model for the language. When it is not on the device, the
    /// system is asked to download it; until it has, the file waits.
    static func installModel(for transcriber: SpeechTranscriber) async throws {
        switch await AssetInventory.status(forModules: [transcriber]) {
        case .installed:
            return
        case .unsupported:
            throw TelevisionTranscriptionFailure.unsupportedLanguage
        default:
            break
        }
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
        } catch {
            throw TelevisionTranscriptionFailure.notReady("The speech model is not on this device yet: \(error.localizedDescription)")
        }
    }

    static func collect(_ transcriber: SpeechTranscriber) async throws -> [TranscriptSegment] {
        var segments: [TranscriptSegment] = []
        for try await result in transcriber.results {
            let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            segments.append(TranscriptSegment(
                startMilliseconds: milliseconds(result.range.start),
                endMilliseconds: milliseconds(result.range.end),
                text: text
            ))
        }
        return segments
    }

    static func extractAudio(from url: URL, format: AVAudioFormat) async throws -> URL {
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("transcription-\(UUID().uuidString).caf")
        do {
            let file = try AVAudioFile(
                forWriting: destination, settings: format.settings,
                commonFormat: format.commonFormat, interleaved: format.isInterleaved
            )
            try await TelevisionAudioReader(url: url, format: format).read { buffer, _ in
                try file.write(from: buffer)
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        return destination
    }

    static func milliseconds(_ time: CMTime) -> Int64 {
        guard time.isNumeric else { return 0 }
        return Int64((time.seconds * 1000).rounded())
    }
}

/// iOS 17 to 25: SFSpeechRecognizer with on-device recognition required.
/// Audio goes in chunks of under a minute, each its own request; their words
/// are moved onto the file's timeline and grouped into sentences.
struct TelevisionSpeechRecognizerEngine {
    let locale: Locale
    static let chunkSeconds: Double = 50

    func transcribe(_ url: URL) async throws -> TelevisionTranscript {
        guard let recognizer = SFSpeechRecognizer(locale: locale) else {
            throw TelevisionTranscriptionFailure.unsupportedLanguage
        }
        // Without its on-device model the recognizer would need a server,
        // which the app never uses. The model can arrive later, with the
        // language's dictation download.
        guard recognizer.supportsOnDeviceRecognition, recognizer.isAvailable else {
            throw TelevisionTranscriptionFailure.notReady("On-device speech recognition is not available for \(locale.identifier).")
        }
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false) else {
            throw TelevisionTranscriptionFailure.notReady("No audio format for speech recognition.")
        }
        let framesPerChunk = AVAudioFramePosition(format.sampleRate * Self.chunkSeconds)
        var segments: [TranscriptSegment] = []
        var chunk: TelevisionRecognitionChunk?
        try await TelevisionAudioReader(url: url, format: format).read { buffer, position in
            let current = chunk ?? TelevisionRecognitionChunk(
                recognizer: recognizer, startFrame: position, sampleRate: format.sampleRate
            )
            chunk = current
            current.append(buffer)
            if position + AVAudioFramePosition(buffer.frameLength) - current.startFrame >= framesPerChunk {
                chunk = nil
                segments += try await current.finish()
            }
        }
        if let chunk {
            segments += try await chunk.finish()
        }
        return TelevisionTranscript(
            locale: recognizer.locale.identifier(.bcp47), engine: .sfSpeechRecognizer, segments: segments
        )
    }
}

/// One SFSpeechRecognizer request for a chunk of the file's audio.
final class TelevisionRecognitionChunk: @unchecked Sendable {
    let startFrame: AVAudioFramePosition
    private let offsetSeconds: Double
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private var task: SFSpeechRecognitionTask?
    private let lock = NSLock()
    private var outcome: Result<[TranscriptSegment], Error>?
    private var waiter: CheckedContinuation<[TranscriptSegment], Error>?

    init(recognizer: SFSpeechRecognizer, startFrame: AVAudioFramePosition, sampleRate: Double) {
        self.startFrame = startFrame
        offsetSeconds = Double(startFrame) / sampleRate
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.addsPunctuation = true
        request.taskHint = .dictation
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            self?.receive(result, error)
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        request.append(buffer)
    }

    /// Ends the chunk's audio and waits for its final result.
    func finish() async throws -> [TranscriptSegment] {
        request.endAudio()
        let task = task
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[TranscriptSegment], Error>) in
                lock.lock()
                if let outcome {
                    lock.unlock()
                    continuation.resume(with: outcome)
                } else {
                    waiter = continuation
                    lock.unlock()
                }
            }
        } onCancel: {
            task?.cancel()
        }
    }

    private func receive(_ result: SFSpeechRecognitionResult?, _ error: Error?) {
        let delivered: Result<[TranscriptSegment], Error>
        if let result, result.isFinal {
            delivered = .success(Self.sentences(in: result.bestTranscription, offsetSeconds: offsetSeconds))
        } else if let error {
            delivered = Self.isNoSpeech(error) ? .success([]) : .failure(error)
        } else {
            return
        }
        lock.lock()
        guard outcome == nil else {
            lock.unlock()
            return
        }
        outcome = delivered
        let waiting = waiter
        waiter = nil
        lock.unlock()
        waiting?.resume(with: delivered)
    }

    /// A quiet chunk ends with "No speech detected", which is not a failure.
    static func isNoSpeech(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == "kAFAssistantErrorDomain" && error.code == 1110
    }

    /// Words joined into sentences: a segment ends at a full stop, a question
    /// or exclamation mark, a pause of over 1.5 seconds, or after 15 seconds.
    static func sentences(in transcription: SFTranscription, offsetSeconds: Double) -> [TranscriptSegment] {
        var sentences: [TranscriptSegment] = []
        var words: [String] = []
        var start = 0.0
        var end = 0.0
        func flush() {
            guard !words.isEmpty else { return }
            sentences.append(TranscriptSegment(
                startMilliseconds: Int64((start * 1000).rounded()),
                endMilliseconds: Int64((end * 1000).rounded()),
                text: words.joined(separator: " ")
            ))
            words.removeAll()
        }
        for segment in transcription.segments {
            let wordStart = offsetSeconds + segment.timestamp
            if !words.isEmpty, wordStart - end > 1.5 || wordStart - start > 15 { flush() }
            if words.isEmpty { start = wordStart }
            words.append(segment.substring)
            end = wordStart + segment.duration
            if let last = segment.substring.last, ".?!".contains(last) { flush() }
        }
        flush()
        return sentences
    }
}
