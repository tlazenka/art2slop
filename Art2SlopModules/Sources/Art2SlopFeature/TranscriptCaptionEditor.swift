import SwiftUI
import UIKit

@MainActor
struct CaptionFrameButton: View {
    let media: PlaybackMedia
    @ObservedObject var playback: PlaybackModel
    let edit: (TranscriptFrame) -> Void
    @State private var transcribing = false

    var body: some View {
        Button {
            guard !transcribing, let frame = playback.pauseForCaption(of: media) else { return }
            edit(frame)
        } label: {
            if transcribing {
                ProgressView().accessibilityLabel("Transcribing video")
            } else {
                Label("Caption", systemImage: "text.bubble")
                    .labelStyle(.titleAndIcon)
            }
        }
        .disabled(transcribing || playback.mediaState != .ready || playback.isSeeking || playback.media?.id != media.id)
        .accessibilityHint(transcribing ? "Captions will be available after transcription."
            : "Pause and caption the current frame")
        .accessibilityIdentifier("tv.player.caption")
        .task(id: media.id) {
            guard let queue = await TelevisionContentService.shared.queue() else { return }
            for await active in await queue.transcriptionActivity(for: media.localUrl.lastPathComponent) {
                guard !Task.isCancelled else { return }
                transcribing = active
            }
        }
    }
}

@MainActor
struct TranscriptCaptionEditor: View {
    let frame: TranscriptFrame
    @Environment(\.dismiss) private var dismiss
    @State private var caption = FrameCaption(transcript: CaptionTranscript(line: ""))
    @State private var original: UIImage?
    @State private var generation = CaptionGeneration()
    @State private var failed = false
    @State private var attempt = 0
    @State private var transcriptState = TranscriptState.loading

    private enum TranscriptState { case loading, transcribing, waiting, unavailable }

    var body: some View {
        NavigationStack {
            Group {
                if let original {
                    editor(original: original)
                } else if failed {
                    ContentUnavailableView {
                        Label("Frame unavailable", systemImage: "film")
                    } description: {
                        Text("This video couldn’t be read at \(frame.timestamp).")
                    } actions: {
                        Button("Try Again") { attempt += 1 }
                    }
                } else {
                    ProgressView("Loading frame at \(frame.timestamp)…")
                }
            }
            .navigationTitle("Caption at \(frame.timestamp)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
        .captionGenerationSheets($generation)
        .task(id: frame.id) { await loadTranscript() }
        .task(id: attempt) {
            guard original == nil else { return }
            failed = false
            do {
                let frameImage = try await TranscriptFrameLoader.load(url: frame.url, at: frame.seconds)
                if !Task.isCancelled { original = frameImage }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }

    /// A queued video can start and finish transcription while the editor
    /// is open. Stop observing once we have words so a selection stays put.
    private func loadTranscript() async {
        guard caption.transcript.text.isEmpty else { return }
        guard let queue = await TelevisionContentService.shared.queue() else {
            transcriptState = .unavailable
            return
        }
        for await active in await queue.transcriptionActivity(for: frame.url.lastPathComponent) {
            guard !Task.isCancelled else { return }
            if active {
                transcriptState = .transcribing
                continue
            }
            do {
                let text = try await frame.transcript(in: queue.content)
                guard !Task.isCancelled else { return }
                if let text, !text.selectedText.isEmpty {
                    caption.transcript = text
                    return
                }
                transcriptState = .waiting
            } catch {
                transcriptState = .unavailable
            }
        }
    }

    private func editor(original: UIImage) -> some View {
        let image = generation.showGenerated ? generation.generated ?? original : original
        let picture = CaptionPicture(image: image, caption: caption)
        return Form {
            Section {
                picture.canvas { caption.placement = $0 }
                    .frame(maxWidth: .infinity, maxHeight: 360)
                    .listRowInsets(EdgeInsets())
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(generation.showGenerated ? "Generated image" : "Frame at \(frame.timestamp)")
                    .accessibilityValue(caption.message)
                    .accessibilityAction(named: "Move bubble to top") {
                        caption.placement.center = CaptionPlacement().center
                    }
                    .accessibilityAction(named: "Move bubble to bottom") {
                        caption.placement.center = CGPoint(x: 0.5, y: 0.82)
                    }
                if generation.generated != nil {
                    Picker("Background", selection: $generation.showGenerated) {
                        Text("Original").tag(false)
                        Text("Generated").tag(true)
                    }
                    .pickerStyle(.segmented)
                }
                CaptionFaceDetection(frame: original)
            } footer: {
                if !caption.message.isEmpty {
                    Text("Drag the arrow tip to the speaker’s mouth. Drag the bubble or tap the picture to move the text.")
                }
            }

            if caption.transcript.text.isEmpty {
                Section("Transcript") {
                    switch transcriptState {
                    case .loading: ProgressView("Looking up transcript…")
                    case .transcribing: ProgressView("Transcribing video…")
                    case .waiting: Text("No transcript text is available for this video yet.")
                    case .unavailable: Text("The transcript couldn’t be read.")
                    }
                }
            } else {
                Section {
                    CaptionTranscriptView(transcript: $caption.transcript)
                } header: {
                    HStack {
                        Text("Transcript")
                        Spacer()
                        Button("Reset selection") { caption.transcript.reset() }
                            .textCase(nil)
                            .disabled(caption.transcript.selection == caption.transcript.match)
                    }
                } footer: {
                    Text("Select words in the transcript to change the bubble. Drag the handles to include nearby lines.")
                }
            }

            CaptionGenerationControl(original: original, caption: caption.message, generation: $generation)

            if !caption.message.isEmpty {
                Section("Bubble") {
                    CaptionFontPicker(selection: $caption.fontDescriptor)
                    speakerMenu
                    Slider(value: $caption.size, in: 12...30, step: 1) {
                        Text("Font size")
                    } minimumValueLabel: {
                        Image(systemName: "textformat.size.smaller")
                    } maximumValueLabel: {
                        Image(systemName: "textformat.size.larger")
                    }
                    ColorPicker("Text color", selection: $caption.ink, supportsOpacity: false)
                    ColorPicker("Bubble color", selection: $caption.fill, supportsOpacity: false)
                    if caption.placement.arrowTarget != nil {
                        Button("Reset arrow") { caption.placement.arrowTarget = nil }
                    }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                ShareLink(item: picture, preview: SharePreview("Captioned frame")) {
                    Label("Share Image", systemImage: "square.and.arrow.up")
                }
                .disabled(caption.message.isEmpty)
                .accessibilityIdentifier("tv.caption.share")
            }
        }
    }

    private var speakerMenu: some View {
        Picker("Real™ Speaker (Beta)", selection: $generation.speaker) {
            ForEach(CaptionGeneration.Speaker.allCases, id: \.self) { speaker in
                Text(verbatim: speaker.rawValue).tag(speaker)
            }
        }
        .pickerStyle(.menu)
        .accessibilityHint("Adds the speaker’s name only to the Image Playground prompt.")
        .accessibilityIdentifier("tv.caption.speaker")
    }
}
