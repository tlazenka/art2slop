import UIKit

/// The UIKit shell is intentionally small; ShareIntake does the work.
@MainActor
final class ShareViewController: UIViewController {
    private var started = false
    private var intakeTask: Task<Void, Never>?
    private let done = UIButton(type: .system)
    private let status = UILabel()

    override func loadView() {
        let view = UIView()
        view.backgroundColor = .systemBackground
        status.numberOfLines = 0
        status.text = "Saving shared files…"
        done.isEnabled = false
        done.setTitle("Done", for: .normal)
        done.addTarget(self, action: #selector(finish), for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [status, done])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        self.view = view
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
                self.done.isEnabled = true
                self.status.text = report.message
                if report.failures.isEmpty { self.finish() }
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.done.isEnabled = true
                self.status.text = error.localizedDescription
            }
        }
    }

    @objc private func finish() { extensionContext?.completeRequest(returningItems: nil) }

    deinit { intakeTask?.cancel() }
}
