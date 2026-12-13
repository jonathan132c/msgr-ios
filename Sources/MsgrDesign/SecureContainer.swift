import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

public extension EnvironmentValues {
    /// Whether sensitive screens are hidden from screenshots and screen recording: the persisted Block screenshots
    /// preference (MSGR-4.8-IOS), set by the app shell at the root. It defaults to `true`, so a screen shown outside
    /// the shell (a preview, a test host) fails safe — protected.
    @Entry var msgrBlockScreenshots: Bool = true

    /// Turns the Block screenshots preference on (MSGR-33.10-IOS): what a locked chat's "Turn on Block screenshots"
    /// button runs. The shell sets it to the SAME `PrivacySettingsModel` write that drives `msgrBlockScreenshots`, so
    /// the preference is saved and the chat unlocks at once. Outside the shell it does nothing (and the chat is never
    /// locked there, since `msgrBlockScreenshots` defaults to `true`).
    @Entry var msgrEnableBlockScreenshots: @MainActor () -> Void = {}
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
///
/// By default the container fills the space it is offered, safe area included (a whole screen). `sizedToContent`
/// (MSGR-11.46-IOS, for a bar in a stack) makes it take the offered width and only its content's own height, inside
/// the safe area, so the content is built once and the container covers exactly the content's frame.
public struct SecureContainer<Content: View>: View {
    private let enabled: Bool
    private let sizedToContent: Bool
    private let content: Content

    public init(enabled: Bool, sizedToContent: Bool = false, @ViewBuilder content: () -> Content) {
        self.enabled = enabled
        self.sizedToContent = sizedToContent
        self.content = content()
    }

    public var body: some View {
        #if canImport(UIKit)
            SecureHost(enabled: enabled, sizedToContent: sizedToContent, content: content)
                .ignoresSafeArea(sizedToContent ? [] : .all)
        #else
            content
        #endif
    }
}

#if canImport(UIKit)
    private struct SecureHost<Content: View>: UIViewControllerRepresentable {
        let enabled: Bool
        let sizedToContent: Bool
        let content: Content

        func makeUIViewController(context _: Context) -> SecureHostingController<Content> {
            let controller = SecureHostingController(rootView: content, enabled: enabled)
            if sizedToContent {
                controller.sizeToContent()
            }
            return controller
        }

        func updateUIViewController(_ controller: SecureHostingController<Content>, context _: Context) {
            controller.rootView = content
            controller.enabled = enabled
        }

        /// A sized-to-content container answers with its content's fitting size (the offered width, the content's
        /// height); a screen container keeps the representable's default — all the space it is offered.
        func sizeThatFits(
            _ proposal: ProposedViewSize,
            uiViewController controller: SecureHostingController<Content>,
            context _: Context
        ) -> CGSize? {
            guard sizedToContent else { return nil }
            return controller.fittingSize(for: proposal)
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

        /// MSGR-11.46-IOS: hosts the content for a container sized to it — the hosted view reports its intrinsic size
        /// and lays its content out without the window's safe-area insets (the container sits inside them already).
        func sizeToContent() {
            hosting.sizingOptions = .intrinsicContentSize
            hosting.safeAreaRegions = []
        }

        /// The content's size for a SwiftUI `proposal`: the offered width (the content's own when none is offered) and
        /// the height the content needs at that width.
        func fittingSize(for proposal: ProposedViewSize) -> CGSize {
            let width = proposal.width.flatMap { $0.isFinite ? $0 : nil }
            let fitted = hosting.sizeThatFits(in: CGSize(
                width: width ?? CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            ))
            return CGSize(width: width ?? fitted.width, height: fitted.height)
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
