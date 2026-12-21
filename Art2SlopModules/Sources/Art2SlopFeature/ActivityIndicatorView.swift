import SwiftUI

struct ActivityIndicatorView: View {
    let text: String

    var body: some View {
        if text.isEmpty {
            ProgressView().accessibilityLabel("Loading")
        } else {
            ProgressView(text)
        }
    }
}
