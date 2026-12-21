import Art2SlopFeature
import UIKit

/// UIKit entry point only; application composition and behavior live in SwiftPM.
@MainActor
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let application = Art2SlopApplication(
        serverAddress: Bundle.main.object(forInfoDictionaryKey: "Art2SlopServerURL") as? String
    )

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        window = application.connect(to: windowScene, opening: connectionOptions.urlContexts.map(\.url))
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        application.open(urls: contexts.map(\.url))
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        application.becameActive()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        application.enteredBackground()
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        application.disconnect()
    }
}
