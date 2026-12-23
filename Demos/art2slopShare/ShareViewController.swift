import UIKit

/// The UIKit shell is intentionally small; ShareIntake does the work.
@MainActor
final class ShareViewController: UIViewController {
    private var started = false
    private var intakeTask: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        var loading = UIContentUnavailableConfiguration.loading()
        loading.text = "Saving shared files…"
        contentUnavailableConfiguration = loading
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard !started else { return }
        started = true
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        intakeTask = Task { [weak self] in
            do {
                let report = try await ShareIntake.receive(items)
                guard !Task.isCancelled, let self else { return }
                if report.failures.isEmpty {
                    self.finish()
                } else {
                    self.showFailure(report.message)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.showFailure(error.localizedDescription)
            }
        }
    }

    private func showFailure(_ message: String) {
        var failure = UIContentUnavailableConfiguration.empty()
        failure.image = UIImage(systemName: "exclamationmark.triangle")
        failure.text = "Some files couldn’t be saved"
        failure.secondaryText = message
        var done = UIButton.Configuration.filled()
        done.title = "Done"
        failure.button = done
        failure.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.finish() }
        contentUnavailableConfiguration = failure
    }

    private func finish() { extensionContext?.completeRequest(returningItems: nil) }

    deinit { intakeTask?.cancel() }
}
