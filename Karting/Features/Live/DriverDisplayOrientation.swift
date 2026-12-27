import SwiftUI

// Only constrain the window presenting Driver Display. Other scenes keep their normal rotation.
final class KartingOrientationDelegate: NSObject, UIApplicationDelegate {
    static weak var landscapeWindow: UIWindow?

    #if DEBUG
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // The optional background experiment must register before app launch completes.
        if #available(iOS 26.0, *) { _ = RaceContinuation.shared }
        return true
    }
    #endif

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        if let window, window === Self.landscapeWindow { return .landscape }
        return UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    }
}

struct DriverDisplayOrientation: UIViewControllerRepresentable {
    let landscape: Bool

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.landscape = landscape
        controller.update()
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.restore()
    }

    final class Controller: UIViewController {
        var landscape = false
        private weak var locked: UIWindow?
        private var original: UIInterfaceOrientationMask = .portrait

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            update()
        }

        func update() {
            guard landscape else { restore(); return }
            guard locked == nil, let window = viewIfLoaded?.window, let scene = window.windowScene else { return }
            original = scene.interfaceOrientation.isLandscape ? .landscape : .portrait
            locked = window
            KartingOrientationDelegate.landscapeWindow = window
            rotate(window, to: .landscape)
        }

        func restore() {
            guard let window = locked else { return }
            locked = nil
            KartingOrientationDelegate.landscapeWindow = nil
            rotate(window, to: original)
        }

        private func rotate(_ window: UIWindow, to mask: UIInterfaceOrientationMask) {
            var top = window.rootViewController
            while let next = top?.presentedViewController { top = next }
            window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            top?.setNeedsUpdateOfSupportedInterfaceOrientations()
            // A windowed iPad can reject rotation. The dashboard also adapts to narrow windows.
            window.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
        }
    }
}
