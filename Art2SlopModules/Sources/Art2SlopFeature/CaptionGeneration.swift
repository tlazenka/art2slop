import SwiftUI
import UIKit
#if canImport(ImagePlayground)
import ImagePlayground
#endif

/// Each presentation gets its own approved input. The original video URL,
/// playback history and the rest of the transcript never enter this request.
struct CaptionGeneration {
    struct Request: Identifiable {
        let id = UUID()
        let frame: UIImage
        let caption: String
    }

    var review: Request?
    private(set) var request: Request?
    private(set) var isPresentingPlayground = false
    private(set) var generated: UIImage?
    var showGenerated = false
    var readFailed = false

    mutating func askForConsent(frame: UIImage, caption: String) {
        guard review == nil, !caption.isEmpty else { return }
        // A fresh tap can recover even if the system never presented its sheet.
        dismiss()
        review = Request(frame: frame, caption: caption)
    }

    mutating func approve(_ input: Request) {
        guard review?.id == input.id else { return }
        readFailed = false
        request = input
        review = nil
    }

    // Stage the approved inputs first. Only present once the consent sheet is gone.
    mutating func reviewDidDismiss(supported: Bool) {
        guard review == nil, request != nil, !isPresentingPlayground else { return }
        guard supported else { dismiss(); return }
        isPresentingPlayground = true
    }

    mutating func playgroundDidDismiss(requestID: UUID?) {
        // A delayed cancellation from an earlier attempt must not cancel a retry.
        guard isPresentingPlayground, request?.id == requestID else { return }
        dismiss()
    }

    mutating func dismiss() {
        review = nil
        request = nil
        isPresentingPlayground = false
    }

    mutating func receive(temporaryFile url: URL) throws {
        dismiss()
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        // Apple returns a temporary file in our container. Retain the image in memory.
        defer { try? FileManager.default.removeItem(at: url) }
        let data = try Data(contentsOf: url)
        guard let image = UIImage(data: data) else { throw CocoaError(.fileReadCorruptFile) }
        generated = image
        showGenerated = true
    }
}

@MainActor
struct CaptionGenerationControl: View {
    let original: UIImage
    let caption: String
    @Binding var generation: CaptionGeneration

    var body: some View {
        #if canImport(ImagePlayground)
        if #available(iOS 27.0, macCatalyst 27.0, *) {
            PlaygroundButton(original: original, caption: caption, generation: $generation)
        } else {
            Self.unavailable("Image Playground requires iOS 27 or macOS 27 for this feature.")
        }
        #else
        Self.unavailable("Image Playground is unavailable in this build.")
        #endif
    }

    static func unavailable(_ reason: String) -> some View {
        Section {
            Label("Generate Image", systemImage: "wand.and.stars").foregroundStyle(.secondary)
        } footer: {
            Text(reason)
        }
    }
}

extension View {
    @MainActor @ViewBuilder
    func captionGenerationSheets(_ generation: Binding<CaptionGeneration>) -> some View {
        #if canImport(ImagePlayground)
        if #available(iOS 27.0, macCatalyst 27.0, *) {
            modifier(PlaygroundSheets(generation: generation))
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if canImport(ImagePlayground)
@available(iOS 27.0, macCatalyst 27.0, *)
@MainActor
private struct PlaygroundButton: View {
    let original: UIImage
    let caption: String
    @Binding var generation: CaptionGeneration
    @Environment(\.supportsImagePlayground) private var supported

    var body: some View {
        if supported {
            Section {
                Button {
                    generation.askForConsent(frame: original, caption: caption)
                } label: {
                    Label("Generate Image", systemImage: "wand.and.stars")
                }
                .disabled(caption.isEmpty)
                .accessibilityIdentifier("tv.caption.generate")
            } footer: {
                if generation.readFailed {
                    Text("The generated image couldn’t be opened. Try again or keep the current picture.")
                } else if caption.isEmpty {
                    Text("Select transcript text to generate an image.")
                } else {
                    Text("Apple Image Playground uses the original frame and your caption. Requires internet.")
                }
            }
        } else {
            CaptionGenerationControl.unavailable("Image Playground isn’t available on this device. You can still edit and share the frame.")
        }
    }
}

@available(iOS 27.0, macCatalyst 27.0, *)
@MainActor
private struct PlaygroundSheets: ViewModifier {
    @Binding var generation: CaptionGeneration
    @Environment(\.supportsImagePlayground) private var supported

    func body(content: Content) -> some View {
        let requestID = generation.request?.id
        content
            .sheet(item: $generation.review, onDismiss: {
                generation.reviewDidDismiss(supported: supported)
            }) { input in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Send this frame and caption to Apple?")
                            .font(.title2.bold())
                            .accessibilityAddTraits(.isHeader)
                        Text("Image Playground needs an internet connection. Apple’s Private Cloud Compute will process the original frame and the selected transcript text. This applies only to this request, even if art2slop sync is off.")
                        Text(verbatim: input.caption).foregroundStyle(.secondary)
                    }
                    .padding()
                }
                .safeAreaInset(edge: .bottom) {
                    VStack {
                        Button("Continue to Image Playground") { generation.approve(input) }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("tv.caption.approve")
                        Button("Cancel", role: .cancel) { generation.review = nil }
                    }
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(.bar)
                }
                .presentationDetents([.medium, .large])
            }
            .imagePlaygroundSheet(
                isPresented: Binding(
                    get: { generation.isPresentingPlayground },
                    set: { if !$0 { generation.playgroundDidDismiss(requestID: requestID) } }
                ),
                concept: generation.request?.caption ?? "",
                sourceImage: generation.request.map { Image(uiImage: $0.frame) },
                onCompletion: { url in
                    do { try generation.receive(temporaryFile: url) }
                    catch { generation.readFailed = true }
                },
                onCancellation: { generation.playgroundDidDismiss(requestID: requestID) }
            )
            .imagePlaygroundGenerationStyle(.illustration, in: [.illustration, .sketch, .animation])
            .onChange(of: supported) { _, available in
                if !available { generation.dismiss() }
            }
    }
}
#endif
