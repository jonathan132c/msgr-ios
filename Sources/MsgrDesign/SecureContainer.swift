import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

public extension EnvironmentValues {
    /// Whether sensitive screens are hidden from screenshots and screen recording: the persisted Block screenshots
    /// preference (MSGR-4.8-IOS), set by the app shell at the root. It defaults to `true`, so a screen shown outside
    /// the shell (a preview, a test host) fails safe — protected.
    @Entry var msgrBlockScreenshots: Bool = true
}

/// Hosts `content` so that, while `enabled`, a screenshot or a screen recording of the window shows black where it is
/// (MSGR-4.8-IOS), and the screen itself shows `MsgrShieldView` while it is being recorded, mirrored or AirPlayed.
///
/// The technique: a `UITextField` with `isSecureTextEntry = true` draws its text into a canvas view whose layer the
/// system excludes from every capture. `SecureHostingController` takes that canvas (the field layer's first sublayer's
/// owning view) out of the field and hosts the content inside it, so the whole screen inherits the exclusion. The
/// canvas is a UIKit implementation detail: if a future iOS stops providing it the content is hosted plainly
/// (`isSecured == false`) rather than hidden — the app stays usable, and the device step in docs/manual-tests.md
/// (MSGR-4.8-IOS — block screenshots) is what proves the blocking.
///
/// Turning `enabled` off or on moves the same hosted view in or out of the canvas, so the content keeps its state. On
/// macOS (`swift build`) the content passes through unchanged.
public struct SecureContainer<Content: View>: View {
    private let enabled: Bool
    private let content: Content

    public init(enabled: Bool, @ViewBuilder content: () -> Content) {
        self.enabled = enabled
        self.content = content()
    }

    public var body: some View {
        #if canImport(UIKit)
            SecureHost(enabled: enabled, content: content)
                .ignoresSafeArea()
        #else
            content
        #endif
    }
}

#if canImport(UIKit)
    private struct SecureHost<Content: View>: UIViewControllerRepresentable {
        let enabled: Bool
        let content: Content

        func makeUIViewController(context _: Context) -> SecureHostingController<Content> {
            SecureHostingController(rootView: content, enabled: enabled)
        }

        func updateUIViewController(_ controller: SecureHostingController<Content>, context _: Context) {
            controller.rootView = content
            controller.enabled = enabled
        }
    }

    /// The UIKit half of `SecureContainer`: a container controller whose child `UIHostingController` view lives in a
    /// secure text field's capture-excluded canvas while `enabled`, plus the recording shield above it. Child
    /// containment keeps sheets and focus working inside the hosted content.
    public final class SecureHostingController<Content: View>: UIViewController {
        private let hosting: UIHostingController<Content>
        private let shield = UIHostingController(rootView: MsgrShieldView())
        /// Kept alive for as long as its canvas is in use.
        private let secureField = UITextField()
        private let canvas: UIView?

        /// Whether the hosted content currently sits in the secure canvas.
        public var isSecured: Bool {
            enabled && canvas != nil && hosting.view.superview === canvas
        }

        /// Whether the recording shield is showing.
        public var isShieldVisible: Bool {
            !shield.view.isHidden
        }

        /// The hosted content's view.
        public var contentView: UIView {
            hosting.view
        }

        public var rootView: Content {
            get { hosting.rootView }
            set { hosting.rootView = newValue }
        }

        public var enabled: Bool {
            didSet {
                guard enabled != oldValue, isViewLoaded else { return }
                placeContent()
                updateShield()
            }
        }

        public init(rootView: Content, enabled: Bool) {
            hosting = UIHostingController(rootView: rootView)
            self.enabled = enabled
            secureField.isSecureTextEntry = true
            canvas = Self.secureCanvas(of: secureField)
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("SecureHostingController is never decoded")
        }

        /// The capture-excluded canvas of a secure `field`, emptied and made interactive, or nil when UIKit provides
        /// none.
        static func secureCanvas(of field: UITextField) -> UIView? {
            field.layoutIfNeeded()
            let candidate = (field.layer.sublayers?.first?.delegate as? UIView) ?? field.subviews.first
            guard let canvas = candidate, canvas !== field else { return nil }
            canvas.subviews.forEach { $0.removeFromSuperview() }
            canvas.removeFromSuperview()
            canvas.isUserInteractionEnabled = true
            canvas.backgroundColor = .clear
            return canvas
        }

        override public func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            if let canvas {
                pin(canvas, in: view)
            }
            addChild(hosting)
            hosting.view.backgroundColor = .clear
            placeContent()
            hosting.didMove(toParent: self)

            addChild(shield)
            pin(shield.view, in: view)
            shield.didMove(toParent: self)
            registerForTraitChanges([UITraitSceneCaptureState.self]) { (controller: Self, _) in
                controller.updateShield()
            }
            updateShield()
        }

        override public func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            updateShield()
        }

        /// Puts the hosted view in the canvas while enabled (and a canvas exists), directly in the root otherwise.
        private func placeContent() {
            let parent = enabled ? (canvas ?? view) : view
            guard let parent, hosting.view.superview !== parent else { return }
            hosting.view.removeFromSuperview()
            pin(hosting.view, in: parent)
            view.bringSubviewToFront(shield.view)
        }

        /// The shield covers the content while the scene is being captured (recording, mirroring) and blocking is on.
        private func updateShield() {
            let captured = traitCollection.sceneCaptureState == .active
            shield.view.isHidden = !(enabled && captured)
        }

        private func pin(_ child: UIView, in parent: UIView) {
            child.translatesAutoresizingMaskIntoConstraints = false
            parent.addSubview(child)
            NSLayoutConstraint.activate([
                child.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
                child.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
                child.topAnchor.constraint(equalTo: parent.topAnchor),
                child.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
            ])
        }
    }
#endif
