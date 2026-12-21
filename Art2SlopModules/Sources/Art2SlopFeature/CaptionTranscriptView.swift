import SwiftUI
import UIKit

/// A non-editable text view supplies the system selection handles on both
/// iOS and Catalyst. Only a range can flow back into the caption.
@MainActor
struct CaptionTranscriptView: UIViewRepresentable {
    @Binding var transcript: CaptionTranscript

    func makeCoordinator() -> Coordinator { Coordinator(transcript: $transcript) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.textColor = .label
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainer.lineFragmentPadding = 0
        view.accessibilityIdentifier = "tv.caption.transcript"
        view.accessibilityHint = "Select text to use it as the caption."
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.transcript = $transcript
        // Avoid replacing the text or moving the handles during a drag.
        guard view.text != transcript.text || coordinator.displayedRange != transcript.selection else { return }
        view.delegate = nil
        if view.text != transcript.text { view.text = transcript.text }
        let selection = transcript.selection
        view.selectedRange = selection
        coordinator.displayedRange = selection
        view.delegate = coordinator
        // The Form has to lay out the row before the selected line can scroll into view.
        Task { @MainActor [weak view] in
            guard let view, view.selectedRange == selection else { return }
            view.scrollRangeToVisible(selection)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0, let font = uiView.font else { return nil }
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: max(44, min(size.height, 7 * font.lineHeight)))
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var transcript: Binding<CaptionTranscript>
        var displayedRange: NSRange?

        init(transcript: Binding<CaptionTranscript>) { self.transcript = transcript }

        func textViewDidChangeSelection(_ textView: UITextView) {
            var updated = transcript.wrappedValue
            guard textView.text == updated.text else { return }
            updated.select(textView.selectedRange)
            guard updated.selection != displayedRange else { return }
            displayedRange = updated.selection
            transcript.wrappedValue = updated
        }
    }
}
