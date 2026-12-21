import SwiftUI
import UIKit

@MainActor
struct CaptionFrameButton: View {
    let frame: TranscriptFrame
    @ObservedObject var playback: PlaybackModel
    let edit: () -> Void

    var body: some View {
        Button {
            playback.pause()
            edit()
        } label: {
            Label("Caption", systemImage: "text.bubble")
                .labelStyle(.titleAndIcon)
        }
        .disabled(playback.mediaState != .ready || playback.isSeeking || playback.media?.id != frame.url)
        .accessibilityHint("Pause and caption the frame at \(frame.timestamp)")
        .accessibilityIdentifier("tv.player.caption")
    }
}

@MainActor
struct TranscriptCaptionEditor: View {
    let frame: TranscriptFrame
    @Environment(\.dismiss) private var dismiss
    @State private var caption: FrameCaption
    @State private var original: UIImage?
    @State private var generation = CaptionGeneration()
    @State private var failed = false
    @State private var attempt = 0

    init(frame: TranscriptFrame) {
        self.frame = frame
        _caption = State(initialValue: FrameCaption(transcript: frame.transcript))
    }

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

    private func editor(original: UIImage) -> some View {
        let image = generation.showGenerated ? generation.generated ?? original : original
        let picture = CaptionPicture(image: image, caption: caption)
        return Form {
            Section {
                picture.canvas { caption.placement = $0 }
                    .frame(maxWidth: .infinity, maxHeight: 360)
                    .listRowInsets(EdgeInsets())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(generation.showGenerated ? "Generated image" : "Frame at \(frame.timestamp)")
                    .accessibilityValue(caption.message)
                    .accessibilityAction(named: "Move bubble to top") { caption.placement = CaptionPlacement() }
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
            } footer: {
                Text("Drag the bubble or tap the picture to move it.")
            }

            Section {
                CaptionTranscriptView(transcript: $caption.transcript)
            } header: {
                HStack {
                    Text("Transcript")
                    Spacer()
                    Button("Use matched line") { caption.transcript.reset() }
                        .textCase(nil)
                        .disabled(caption.transcript.selection == caption.transcript.match)
                }
            } footer: {
                Text("Select words in the transcript to change the bubble. Drag the handles to include nearby lines.")
            }

            CaptionGenerationControl(original: original, caption: caption.message, generation: $generation)

            Section("Bubble") {
                CaptionFontPicker(selection: $caption.fontDescriptor)
                Slider(value: $caption.size, in: 12...30, step: 1) {
                    Text("Font size")
                } minimumValueLabel: {
                    Image(systemName: "textformat.size.smaller")
                } maximumValueLabel: {
                    Image(systemName: "textformat.size.larger")
                }
                ColorPicker("Text color", selection: $caption.ink, supportsOpacity: false)
                ColorPicker("Bubble color", selection: $caption.fill, supportsOpacity: false)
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
}
