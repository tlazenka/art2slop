import XCTest
@testable import Art2SlopFeature

final class AccountSetupTests: XCTestCase {
    @MainActor
    func testUsernameOnlyFormAndNavigationComeFromTheMachine() async throws {
        let screens = AccountSetupModel.Machine.screens
        let entry = try XCTUnwrap(screens.first { $0.state == .entry })
        XCTAssertEqual(screens.flatMap(\.fields).map(\.name), ["username"])
        XCTAssertEqual(entry.fields.first?.label, "Username")
        XCTAssertEqual(entry.fields.first?.contentType, "username")
        XCTAssertEqual(entry.actions.first?.enabledWhen, .flag("isUsernameValid"))
        XCTAssertEqual(entry.transitions, [.review])
        let review = try XCTUnwrap(screens.first { $0.state == .review })
        XCTAssertEqual(review.back, .entry)
        XCTAssertEqual(review.transitions, [.saved])
    }

    @MainActor
    func testInvalidUsernameAndPathInjectionCannotBypassReview() async throws {
        let model = AccountSetupModel { _ in XCTFail("Unexpected save") }
        let action = try XCTUnwrap(AccountSetupModel.Machine.screens.first { $0.state == .entry }?.actions.first)
        for input in ["", " ", "a@host", "a@host.test", "full name", "ø", "9é", ".name", "_name", "-name",
                      "a/b", "a+b", "a\nb", String(repeating: "x", count: 33)] {
            model.username = input
            XCTAssertFalse(model.isEnabled(action))
            model.reviewUsername()
            XCTAssertTrue(model.navigationPath.isEmpty)
        }
        for input in ["1", "Jane.Doe-2_4", String(repeating: "a", count: 32)] {
            XCTAssertEqual(AccountUsername("  " + input + "\n")?.value, input)
        }
        model.setNavigationPath([.init(screen: .saved)])
        model.saveUsername()
        XCTAssertEqual(model.screen, .entry)
    }

    @MainActor
    func testOnlyTheCurrentReviewedUsernameIsSavedOnce() async throws {
        var saved: [String] = []
        let model = AccountSetupModel { saved.append($0) }
        let screens = AccountSetupModel.Machine.screens
        let next = try XCTUnwrap(screens.first { $0.state == .entry }?.actions.first)
        let save = try XCTUnwrap(screens.first { $0.state == .review }?.actions.first)
        model.username = "first.viewer"
        model.perform(next, on: nil)
        let first = try XCTUnwrap(model.navigationPath.first)
        XCTAssertEqual(first.screen, .review)
        XCTAssertTrue(saved.isEmpty)
        model.setNavigationPath([])
        XCTAssertEqual(model.screen, .entry)
        XCTAssertEqual(model.username, "first.viewer")

        model.username = "  next-tv_2\n"
        XCTAssertTrue(model.isEnabled(next))
        model.perform(next, on: nil)
        let second = try XCTUnwrap(model.navigationPath.first)
        XCTAssertNotEqual(second.id, first.id)
        model.perform(save, on: first)
        XCTAssertTrue(saved.isEmpty)
        model.username = "edited"
        model.perform(save, on: second)
        model.setNavigationPath([])
        model.saveUsername()
        XCTAssertEqual(model.screen, .saved)
        XCTAssertEqual(saved, ["next-tv_2"])
    }
}
