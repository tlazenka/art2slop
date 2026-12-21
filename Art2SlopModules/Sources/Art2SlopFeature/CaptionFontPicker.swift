import CoreText
import SwiftUI
import UIKit

@MainActor
struct CaptionFontPicker: View {
    @Binding var selection: UIFontDescriptor?
    @State private var showingPicker = false

    private var displayName: String {
        guard let selection else { return "Rounded Semibold" }
        let font = UIFont(descriptor: selection, size: UIFont.labelFontSize)
        return CTFontCopyDisplayName(font) as String
    }

    var body: some View {
        Button {
            showingPicker = true
        } label: {
            LabeledContent("Font") {
                Text(displayName)
                Image(systemName: "chevron.up.chevron.down").font(.caption)
            }
        }
        .accessibilityIdentifier("tv.caption.font")
        .sheet(isPresented: $showingPicker) {
            SystemFontPicker(current: selection) { picked in
                if let picked { selection = picked }
                showingPicker = false
            }
        }
    }
}

@MainActor
private struct SystemFontPicker: UIViewControllerRepresentable {
    let current: UIFontDescriptor?
    let finish: (UIFontDescriptor?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish: finish) }

    func makeUIViewController(context: Context) -> UIFontPickerViewController {
        let configuration = UIFontPickerViewController.Configuration()
        configuration.includeFaces = true
        let picker = UIFontPickerViewController(configuration: configuration)
        picker.selectedFontDescriptor = current
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIFontPickerViewController, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, UIFontPickerViewControllerDelegate {
        let finish: (UIFontDescriptor?) -> Void

        init(finish: @escaping (UIFontDescriptor?) -> Void) { self.finish = finish }

        func fontPickerViewControllerDidPickFont(_ viewController: UIFontPickerViewController) {
            finish(viewController.selectedFontDescriptor)
        }

        func fontPickerViewControllerDidCancel(_ viewController: UIFontPickerViewController) {
            finish(nil)
        }
    }
}
