import SwiftUI
import UIKit
#if canImport(ImagePlayground)
import ImagePlayground
#endif

/// Each tap snapshots the original frame and a prompt. The original video URL,
/// playback history and the rest of the transcript never enter this request.
struct CaptionGeneration {
    enum Speaker: String, CaseIterable, Sendable {
        case off = "Off"
        case meryl = "Meryl Stroop"
        case urban = "Pope Urban VI"
        case teddy = "Teddy Riley"
    }

    struct Request: Identifiable {
        let id = UUID()
        let frame: UIImage
        let prompt: String
    }

    var speaker: Speaker = .off
    private(set) var request: Request?
    private(set) var isPresentingPlayground = false
    private(set) var generated: UIImage?
    var showGenerated = false
    var readFailed = false

    mutating func prepare(frame: UIImage, caption: String) {
        guard !caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        // A fresh tap can recover even if the system never presented its sheet.
        isPresentingPlayground = false
        readFailed = false
        let prompt = speaker == .off ? caption : "\"\(caption)\", as spoken by \(speaker.rawValue)"
        request = Request(frame: frame, prompt: prompt)
    }

    mutating func present(requestID: UUID, supported: Bool) {
        guard request?.id == requestID else { return }
        guard supported else { dismiss(); return }
        isPresentingPlayground = true
    }

    // SwiftUI can reset the binding before the result callback arrives.
    mutating func sheetDidClose(requestID: UUID?) {
        guard request?.id == requestID else { return }
        isPresentingPlayground = false
    }

    mutating func cancel(requestID: UUID?) {
        guard request?.id == requestID else { return }
        dismiss()
    }

    mutating func dismiss() {
        request = nil
        isPresentingPlayground = false
    }

    mutating func receive(temporaryFile url: URL, requestID: UUID?) throws {
        // Apple returns a temporary file in our container. Discard stale results too.
        defer { if url.isFileURL { try? FileManager.default.removeItem(at: url) } }
        guard let requestID, request?.id == requestID else { return }
        dismiss()
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let data = try Data(contentsOf: url)
        guard let image = UIImage(data: data) else { throw CocoaError(.fileReadCorruptFile) }
        generated = image
        showGenerated = true
    }
}

private extension EnvironmentValues {
    var captionGenerationUnavailableReason: String? {
        #if canImport(ImagePlayground)
        if #available(iOS 27.0, macCatalyst 27.0, *) {
            return supportsImagePlayground ? nil
                : "Image Playground isn’t available on this device. You can still edit and share the frame."
        }
        return "Image Playground requires iOS 27 or macOS 27 for this feature."
        #else
        return "Image Playground is unavailable in this build."
        #endif
    }
}

@MainActor
struct CaptionGenerationControl: View {
    let original: UIImage
    let caption: String
    @Binding var generation: CaptionGeneration
    @Environment(\.captionGenerationUnavailableReason) private var unavailableReason

    var body: some View {
        Section {
            Button("Generate Image", systemImage: "wand.and.stars") {
                generation.prepare(frame: original, caption: caption)
            }
            .disabled(unavailableReason != nil || caption.isEmpty)
            .accessibilityIdentifier("tv.caption.generate")
        } footer: {
            if let unavailableReason {
                Text(unavailableReason)
            } else if caption.isEmpty {
                Text("Generate Image needs transcript text from this video.")
            } else if generation.readFailed {
                Text("The generated image couldn’t be opened. Try again or keep the current picture.")
            } else {
                Text("Apple Image Playground uses the original frame, your caption and any selected speaker. Requires internet.")
            }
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
private struct PlaygroundSheets: ViewModifier {
    @Binding var generation: CaptionGeneration
    @Environment(\.supportsImagePlayground) private var supported

    func body(content: Content) -> some View {
        let requestID = generation.request?.id
        content
            .imagePlaygroundSheet(
                isPresented: Binding(
                    get: { generation.isPresentingPlayground },
                    set: { if !$0 { generation.sheetDidClose(requestID: requestID) } }
                ),
                concept: generation.request?.prompt ?? "",
                sourceImage: generation.request.map { Image(uiImage: $0.frame) },
                onCompletion: { url in
                    do { try generation.receive(temporaryFile: url, requestID: requestID) }
                    catch { generation.readFailed = true }
                },
                onCancellation: { generation.cancel(requestID: requestID) }
            )
            .imagePlaygroundGenerationStyle(.illustration, in: [.illustration, .sketch, .animation])
            // Let the sheet modifier receive the inputs before raising its binding.
            .onChange(of: requestID) { _, id in
                if let id { generation.present(requestID: id, supported: supported) }
            }
            .onChange(of: supported) { _, available in
                if !available { generation.dismiss() }
            }
    }
}
#endif
