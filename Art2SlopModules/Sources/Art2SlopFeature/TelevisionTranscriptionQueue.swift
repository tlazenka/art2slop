import Foundation
import os
import Art2SlopCore

/// Works through transcription_pending one file at a time, each through the
/// core's transcription workflow:
///
/// - A file without a workflow, or whose last one finished, gets a new one.
///   One left mid-way, as by a relaunch, is brought back to queued first.
/// - start, then the transcriber. A transcript is saved in one transaction
///   and the workflow moves on with transcribed, which records
///   transcript_ready and leaves it summarizing, for the details step.
/// - No audio, no speech or an unsupported language: no_speech, skipped.
/// - Recognition cannot run yet, or the task was cancelled: deferred, back to
///   queued, and the drain stops, since nothing else could run either.
/// - Anything else: failed. The next drain retries it.
///
/// With a details writer, each new transcript then gets its details:
/// summarized records summary_ready and completes the workflow. Details
/// that already wait, as after a relaunch, come first.
actor TelevisionTranscriptionQueue {
    enum Outcome: Equatable, Sendable {
        case transcribed(words: Int)
        case described(MediaDetails.Model)
        case skipped
        case deferred
        case failed
    }

    let content: TelevisionContentLibrary
    let transcriber: any TelevisionTranscribing
    let describer: (any TelevisionDetailsWriting)?
    private let exchange: CloudMediaExchange?
    private var running: Task<[Outcome], Never>?
    private var retired = false
    private var activePath: String?
    private var observers: [UUID: (path: String, updates: AsyncStream<Bool>.Continuation)] = [:]
    private var libraryObservers: [UUID: AsyncStream<String?>.Continuation] = [:]
    private let logger = Logger(subsystem: "com.muttniks.art2slop", category: "Transcription")

    init(
        content: TelevisionContentLibrary,
        transcriber: any TelevisionTranscribing,
        describer: (any TelevisionDetailsWriting)? = nil,
        exchange: CloudMediaExchange? = nil
    ) {
        self.content = content
        self.transcriber = transcriber
        self.describer = describer
        self.exchange = exchange
    }

    /// The background task may own the drain even when the app is visible.
    func stopForSignOut() async {
        retired = true
        for observer in observers.values { observer.updates.finish() }
        observers.removeAll()
        for updates in libraryObservers.values { updates.finish() }
        libraryObservers.removeAll()
        running?.cancel()
        _ = await running?.value
    }

    /// Observe one file even when the background task owns the drain. Queued,
    /// deferred and summarizing files aren't actively being transcribed.
    func transcriptionActivity(for path: String) -> AsyncStream<Bool> {
        let (stream, updates) = AsyncStream<Bool>.makeStream()
        guard !retired else { updates.finish(); return stream }
        let id = UUID()
        updates.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(id) }
        }
        observers[id] = (path, updates)
        updates.yield(activePath == path)
        return stream
    }

    /// The library follows whichever file is active, even if another scene
    /// or the background processing task started transcription.
    func activeTranscription() -> AsyncStream<String?> {
        let (stream, updates) = AsyncStream<String?>.makeStream(bufferingPolicy: .bufferingNewest(1))
        guard !retired else { updates.finish(); return stream }
        let id = UUID()
        updates.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(id) }
        }
        libraryObservers[id] = updates
        updates.yield(activePath)
        return stream
    }

    private func removeObserver(_ id: UUID) {
        observers[id] = nil
        libraryObservers[id] = nil
    }

    private func setTranscribing(_ active: Bool, path: String) {
        activePath = active ? path : nil
        for updates in libraryObservers.values { updates.yield(activePath) }
        for observer in observers.values where observer.path == path {
            observer.updates.yield(active)
        }
    }

    /// Transcribes until nothing is pending, a file has to wait, or the task
    /// is cancelled; each file is tried once per drain. Asked for while a
    /// drain runs, it waits for that one, which sees new files too.
    /// Cancelling the caller that started a drain stops it; cancelling one
    /// that joined it does not. `after` is called after each file, and the
    /// outcomes are returned in order.
    @discardableResult
    func drain(
        authorize: (@MainActor () async -> Bool)? = nil,
        after: (@Sendable (Outcome) async -> Void)? = nil
    ) async -> [Outcome] {
        guard !retired else { return [] }
        if let running { return await running.value }
        let task = Task { await self.work(authorize: authorize, after: after) }
        running = task
        let outcomes = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        running = nil
        return outcomes
    }

    private func work(
        authorize: (@MainActor () async -> Bool)?,
        after: (@Sendable (Outcome) async -> Void)?
    ) async -> [Outcome] {
        var outcomes = await describeWaiting(after: after)
        if outcomes.last == .deferred { return outcomes }
        var tried = Set<String>()
        var speechAllowed: Bool?
        while !Task.isCancelled {
            let pending: [PendingTranscription]
            do {
                pending = try await content.store.pendingTranscriptions(limit: tried.count + 1)
            } catch {
                logger.error("The transcription queue could not be read: \(String(describing: error), privacy: .private)")
                break
            }
            guard let item = pending.first(where: { !tried.contains($0.mediaID) }) else { break }
            tried.insert(item.mediaID)
            let cached = await exchange?.lookup(item, in: content)
            guard !Task.isCancelled else { break }
            if cached == nil {
                if speechAllowed == nil { speechAllowed = await authorize?() ?? true }
                guard !Task.isCancelled else { break }
                // A denied permission must not hide later cloud hits.
                if speechAllowed == false {
                    if await exchange?.isEnabled == true { continue }
                    break
                }
            }
            let outcome = await transcribe(item, cached: cached)
            outcomes.append(outcome)
            await after?(outcome)
            if outcome == .deferred {
                guard !Task.isCancelled, await exchange?.isEnabled == true else { break }
                speechAllowed = false
                continue
            }
            if case .transcribed = outcome { await upload(mediaID: item.mediaID) }
            if case .transcribed = outcome, describer != nil,
               let summary = try? await content.store.pendingSummaries(limit: 1_000).first(where: { $0.mediaID == item.mediaID }) {
                let described = await describe(summary)
                outcomes.append(described)
                await after?(described)
                if described == .deferred { break }
            }
        }
        // Also covers shows with no speech, permission or transcript yet.
        await upload()
        return outcomes
    }

    private func upload(mediaID: String? = nil) async {
        guard !Task.isCancelled else { return }
        do {
            try await exchange?.upload(content, mediaID: mediaID)
        } catch {
            logger.error("Media sync will retry later: \(String(describing: error), privacy: .private)")
        }
    }

    /// Details for transcripts that wait for them, each tried once.
    private func describeWaiting(after: (@Sendable (Outcome) async -> Void)?) async -> [Outcome] {
        guard describer != nil else { return [] }
        var tried = Set<String>()
        var outcomes: [Outcome] = []
        while !Task.isCancelled {
            guard let waiting = try? await content.store.pendingSummaries(limit: tried.count + 1),
                  let item = waiting.first(where: { !tried.contains($0.mediaID) }) else { break }
            tried.insert(item.mediaID)
            let outcome = await describe(item)
            outcomes.append(outcome)
            await after?(outcome)
            if outcome == .deferred { break }
        }
        return outcomes
    }

    /// Writes one transcript's details and completes its workflow. A
    /// cancelled attempt leaves the workflow summarizing, for the next drain;
    /// a failed one marks it failed, and it is retried from its transcript.
    func describe(_ item: PendingSummary) async -> Outcome {
        guard let describer else { return .failed }
        let witness: WorkflowWitness
        do {
            witness = try await summarizing(item)
        } catch {
            logger.error("Details could not start: \(String(describing: error), privacy: .private)")
            return .failed
        }
        do {
            let segments = try await content.store.transcriptSegments(mediaID: item.mediaID)
            let written = try await describer.write(TelevisionTranscriptText(
                title: item.title, seriesName: item.seriesName, locale: item.locale, segments: segments
            ))
            try Task.checkCancellation()
            try await content.store.saveDetails(mediaID: item.mediaID, model: written.model, details: written.details)
            let ready = AnalyticsEvent.summaryReady(mediaID: item.mediaID, model: written.model.rawValue)
            _ = try await apply(.summarized, witness, analytics: [ready])
            return .described(written.model)
        } catch {
            if error is CancellationError || Task.isCancelled { return .deferred }
            logger.error("Details failed: \(String(describing: error), privacy: .private)")
            _ = try? await apply(.failed, witness)
            return .failed
        }
    }

    /// The workflow of a transcript waiting for details, moved to summarizing.
    /// The transcript is complete, so transcribed is recorded again from it.
    private func summarizing(_ item: PendingSummary) async throws -> WorkflowWitness {
        let store = content.store
        var snapshot: WorkflowSnapshot<TranscriptionWorkflow>?
        if let instanceID = item.instanceID, let state = item.state, !TranscriptionWorkflow.isTerminal(state) {
            snapshot = try await store.workflow(TranscriptionWorkflow.self, instanceID: instanceID)
        }
        if snapshot == nil {
            switch try await store.createWorkflow(TranscriptionWorkflow.self, subjectID: item.mediaID) {
            case let .created(created):
                snapshot = try await store.workflow(TranscriptionWorkflow.self, instanceID: created.instanceID)
            case let .busy(holder):
                snapshot = try await store.workflow(TranscriptionWorkflow.self, instanceID: holder)
            case .unknownKind:
                throw TelevisionTranscriptionQueueError.workflow("the transcription workflow is not defined")
            }
        }
        guard let found = snapshot else { throw TelevisionTranscriptionQueueError.workflow("no transcription workflow") }
        let ready = AnalyticsEvent.transcriptReady(
            mediaID: item.mediaID, locale: item.locale, wordCount: Int64(item.wordCount), engine: item.engine.rawValue
        )
        var witness = found.witness
        for event in Self.eventsToSummarize(from: found.state) {
            witness = try await apply(event, witness, analytics: event == .transcribed ? [ready] : [])
        }
        return witness
    }

    /// From any state that is not final, the events that reach summarizing.
    static func eventsToSummarize(from state: TranscriptionWorkflow.State) -> [TranscriptionWorkflow.Event] {
        switch state {
        case .summarizing: return []
        case .transcribing: return [.transcribed]
        case .queued: return [.start, .transcribed]
        case .failed: return [.retry, .start, .transcribed]
        case .complete, .skipped: return []
        }
    }

    /// One file, start to finish.
    func transcribe(_ item: PendingTranscription, cached: TelevisionTranscript? = nil) async -> Outcome {
        setTranscribing(true, path: item.relativePath)
        defer { setTranscribing(false, path: item.relativePath) }
        let witness: WorkflowWitness
        do {
            witness = try await start(item)
        } catch {
            logger.error("Transcription could not start: \(String(describing: error), privacy: .private)")
            return .failed
        }
        do {
            let transcript: TelevisionTranscript
            if let cached {
                transcript = cached
            } else {
                transcript = try await transcriber.transcribe(content.fileURL(for: item))
            }
            try Task.checkCancellation()
            guard transcript.segments.contains(where: {
                !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) else {
                _ = try await apply(.noSpeech, witness)
                return .skipped
            }
            let words = try await content.store.saveTranscript(
                mediaID: item.mediaID, locale: transcript.locale, engine: transcript.engine, segments: transcript.segments
            )
            let ready = AnalyticsEvent.transcriptReady(
                mediaID: item.mediaID, locale: transcript.locale, wordCount: Int64(words), engine: transcript.engine.rawValue
            )
            _ = try await apply(.transcribed, witness, analytics: [ready])
            return .transcribed(words: words)
        } catch {
            return await settle(witness, after: error)
        }
    }

    /// The workflow that `item` is transcribed under, moved to transcribing.
    private func start(_ item: PendingTranscription) async throws -> WorkflowWitness {
        let store = content.store
        var snapshot: WorkflowSnapshot<TranscriptionWorkflow>?
        if let instanceID = item.instanceID, let state = item.state, !TranscriptionWorkflow.isTerminal(state) {
            snapshot = try await store.workflow(TranscriptionWorkflow.self, instanceID: instanceID)
        }
        if snapshot == nil {
            switch try await store.createWorkflow(TranscriptionWorkflow.self, subjectID: item.mediaID) {
            case let .created(created):
                snapshot = try await store.workflow(TranscriptionWorkflow.self, instanceID: created.instanceID)
            case let .busy(holder):
                snapshot = try await store.workflow(TranscriptionWorkflow.self, instanceID: holder)
            case .unknownKind:
                throw TelevisionTranscriptionQueueError.workflow("the transcription workflow is not defined")
            }
        }
        guard let found = snapshot else { throw TelevisionTranscriptionQueueError.workflow("no transcription workflow") }
        var witness = found.witness
        for event in Self.eventsToStart(from: found.state) {
            witness = try await apply(event, witness)
        }
        return witness
    }

    /// From any state that is not final, the events that reach transcribing.
    static func eventsToStart(from state: TranscriptionWorkflow.State) -> [TranscriptionWorkflow.Event] {
        switch state {
        case .queued: return [.start]
        case .transcribing: return [.deferred, .start]
        case .summarizing: return [.failed, .retry, .start]
        case .failed: return [.retry, .start]
        case .complete, .skipped: return []
        }
    }

    /// What an error means for a file whose workflow is transcribing.
    static func classify(_ error: Error, cancelled: Bool) -> (Outcome, TranscriptionWorkflow.Event) {
        if let failure = error as? TelevisionTranscriptionFailure {
            switch failure {
            case .noAudio, .unsupportedLanguage: return (.skipped, .noSpeech)
            case .notReady: return (.deferred, .deferred)
            case .unreadable: return cancelled ? (.deferred, .deferred) : (.failed, .failed)
            }
        }
        if error is CancellationError || cancelled { return (.deferred, .deferred) }
        return (.failed, .failed)
    }

    private func settle(_ witness: WorkflowWitness, after error: Error) async -> Outcome {
        let (outcome, event) = Self.classify(error, cancelled: Task.isCancelled)
        if outcome == .failed {
            logger.error("Transcription failed: \(String(describing: error), privacy: .private)")
        }
        do {
            _ = try await apply(event, witness)
        } catch {
            logger.error("The transcription workflow did not move: \(String(describing: error), privacy: .private)")
        }
        return outcome
    }

    private func apply(
        _ event: TranscriptionWorkflow.Event,
        _ witness: WorkflowWitness,
        analytics: [AnalyticsEvent] = []
    ) async throws -> WorkflowWitness {
        let outcome = try await content.store.applyWorkflow(
            TranscriptionWorkflow.self, event, instanceID: witness.instanceID, witness: witness,
            analytics: analytics, device: content.device
        )
        guard case let .applied(next) = outcome else {
            throw TelevisionTranscriptionQueueError.workflow("\(event.rawValue) was \(outcome)")
        }
        return next
    }
}

enum TelevisionTranscriptionQueueError: Error, Equatable {
    case workflow(String)
}
