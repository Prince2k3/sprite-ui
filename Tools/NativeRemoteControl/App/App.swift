import UIKit

@main
@MainActor
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Default", sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

@MainActor
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = GridController()
        window.makeKeyAndVisible()
        self.window = window
    }
}

@MainActor
final class GridController: UIViewController {
    private let status = UILabel()
    private var buttons: [NativeControl] = []
    override var preferredFocusEnvironments: [any UIFocusEnvironment] { buttons.first.map { [$0] } ?? [] }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .darkGray
        status.frame = CGRect(x: 100, y: 30, width: 900, height: 60)
        status.text = "Focused: None"
        status.accessibilityIdentifier = "focused-status"
        view.addSubview(status)
        for index in 0..<24 {
            let button = NativeControl()
            button.frame = CGRect(x: 150 + (index % 3) * 450, y: 150 + (index / 3) * 100, width: 300, height: 60)
            button.accessibilityLabel = "Item \(index + 1)"
            button.tag = index + 1
            view.addSubview(button)
            buttons.append(button)
        }
    }
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if let button = context.nextFocusedView as? NativeControl { status.text = "Focused: Item \(button.tag)" }
    }
}

@MainActor
final class NativeControl: UIControl {
    override var canBecomeFocused: Bool { isEnabled }
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .cyan
        isAccessibilityElement = true
        accessibilityTraits = .button
    }
    required init?(coder: NSCoder) { fatalError() }
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        coordinator.addCoordinatedAnimations { self.layer.borderWidth = self.isFocused ? 4 : 0 }
    }
}
