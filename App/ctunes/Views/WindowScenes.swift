import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// Hands the view's window to `onWindow` once it is attached.
struct WindowReader: UIViewRepresentable {
    let onWindow: (UIWindow?) -> Void

    func makeUIView(context: Context) -> View { View(onWindow: onWindow) }
    func updateUIView(_ view: View, context: Context) { view.onWindow = onWindow }

    final class View: UIView {
        var onWindow: (UIWindow?) -> Void

        init(onWindow: @escaping (UIWindow?) -> Void) {
            self.onWindow = onWindow
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindow(window)
        }
    }
}

extension View {
    /// Tells this view which of the app's windows it is in, by the scene
    /// session's identifier, and has that window's touches noted
    /// (`TouchedScene`). An iPad or a Mac can have several windows open on
    /// the one runtime, and what the runtime holds for all of them (the
    /// unlock offer, the presentations a rating may go up over) has to
    /// land in one.
    func readsScene(_ found: @escaping (String) -> Void) -> some View {
        background {
            WindowReader { window in
                guard let window, let scene = window.windowScene?.session.persistentIdentifier else { return }
                TouchedScene.watch(window)
                found(scene)
            }
        }
    }
}

/// The window scene a touch last began in, which is where the person is.
/// UIKit has no word for it once two windows are side by side: both
/// scenes are foreground-active, and since iPadOS 15 each keeps a key
/// window of its own.
@MainActor
enum TouchedScene {
    /// The scene session's identifier; nil until something is touched.
    private(set) static var id: String?

    /// Notes the touches that begin in `window`. Once per window.
    static func watch(_ window: UIWindow) {
        guard !(window.gestureRecognizers ?? []).contains(where: { $0 is Note }) else { return }
        window.addGestureRecognizer(Note())
    }

    /// Sees a touch begin and fails at once, so it takes nothing from the
    /// views under it and holds no other gesture up.
    private final class Note: UIGestureRecognizer {
        init() {
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesEnded = false
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            TouchedScene.id = (view as? UIWindow)?.windowScene?.session.persistentIdentifier
            state = .failed
        }
    }
}
