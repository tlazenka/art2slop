import Foundation
import Observation
import StateBlaster

/// The name shown for this account. The device credential still identifies it.
struct AccountUsername: Equatable {
    let value: String

    init?(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        func isAlphanumeric(_ character: Character) -> Bool {
            character.isASCII && (character.isLetter || character.isNumber)
        }
        guard text.utf8.count <= 32, let first = text.first, isAlphanumeric(first),
              text.dropFirst().allSatisfy({ isAlphanumeric($0) || "._-".contains($0) })
        else { return nil }
        value = text
    }
}

@StateMachine(mode: .transitionAuthority)
enum AccountSetupState {
    @MachineState(initial: true, transitions: ["review"])
    @Screen(
        title: "Choose a username", message: "Give your account a name you’ll recognize in Settings.",
        systemImage: "person.crop.circle", kind: .form,
        fields: [.text("username", label: "Username", contentType: "username")],
        actions: [.sync("reviewUsername", title: "Continue", enabledWhen: .flag("isUsernameValid"))]
    )
    case entry

    @MachineState(transitions: ["saved"], back: "entry")
    @Screen(
        title: "Check your username",
        message: "This username will be saved to your account. It syncs only when you connect to the server.",
        systemImage: "person.crop.circle", kind: .form,
        actions: [.sync("saveUsername", title: "Save username")]
    )
    case review(name: AccountUsername, pageID: UUID)

    @MachineState
    @Screen(
        title: "Username saved", message: "Your server sync setting is unchanged.",
        systemImage: "checkmark.circle", kind: .success
    )
    case saved(name: AccountUsername, pageID: UUID)
}

@MainActor
@Observable
@StateMachineModel(AccountSetupState.self)
final class AccountSetupModel: AccountSetupStateMachine.PresentationModel {
    typealias Machine = AccountSetupStateMachine
    private(set) var state = Machine.initialState()
    private let onSaveUsername: (String) -> Void
    private var draft = ""

    init(onSaveUsername: @escaping (String) -> Void) {
        self.onSaveUsername = onSaveUsername
    }

    var username: String {
        get { draft }
        set { if state.isInitial { draft = newValue } }
    }

    var isUsernameValid: Bool { AccountUsername(username) != nil }
    var presentationErrorMessage: String? {
        username.isEmpty || isUsernameValid ? nil : "Start with a letter or number. Use up to 32 English letters, digits, periods, underscores or hyphens."
    }

    var screen: Machine.Screen { state.kind.screen }

    // Each review attempt has a new identity. SwiftUI can request a pop,
    // but a path write alone cannot skip validation or save a username.
    var navigationPath: [Machine.NavigationEntry] {
        switch state {
        case .entry: []
        case let .review(_, _, id), let .saved(_, _, id): [.init(id: id, screen: screen)]
        }
    }

    func setNavigationPath(_ proposed: [Machine.NavigationEntry]) {
        guard proposed.isEmpty, case let .review(witness, _, _) = state,
              let authority = machine.authorizeBack(using: witness) else { return }
        machine.state = .back(consume authority)
    }

    func isEnabled(_ action: Machine.ScreenDescriptor.Action) -> Bool {
        switch action.enabledWhen {
        case .always: true
        case .flag("isUsernameValid"): isUsernameValid
        default: false
        }
    }

    func perform(_ action: Machine.ScreenDescriptor.Action, on page: Machine.NavigationEntry?) {
        guard navigationPath.last == page, isEnabled(action) else { return }
        switch action.name {
        case "reviewUsername": reviewUsername()
        case "saveUsername": saveUsername()
        default: return
        }
    }

    func reviewUsername() {
        guard let name = AccountUsername(username), case let .entry(witness) = state,
              let authority = machine.authorizeReview(using: witness) else { return }
        machine.state = .review(consume authority, name: name, pageID: UUID())
    }

    func saveUsername() {
        guard case let .review(witness, name, _) = state,
              let authority = machine.authorizeSaved(using: witness) else { return }
        machine.state = .saved(consume authority)
        onSaveUsername(name.value)
    }
}
