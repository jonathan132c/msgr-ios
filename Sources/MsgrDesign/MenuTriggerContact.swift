#if canImport(UIKit)
    import SwiftUI
    import UIKit

    /// A native menu can take over a SwiftUI drag, or keep its button highlighted after touch-up.
    /// Track physical contact independently, leaving recognition and selection to the menu.
    struct MenuTriggerContact: UIViewRepresentable {
        @Binding var isPressed: Bool

        func makeUIView(context _: Context) -> Anchor {
            let anchor = Anchor()
            anchor.isUserInteractionEnabled = false
            return anchor
        }

        func updateUIView(_ anchor: Anchor, context _: Context) {
            anchor.setPressed = { isPressed = $0 }
        }

        final class Anchor: UIView {
            var setPressed: ((Bool) -> Void)?
            private lazy var contact = Contact(anchor: self)

            override func didMoveToWindow() {
                super.didMoveToWindow()
                contact.view?.removeGestureRecognizer(contact)
                guard let window else { return }
                // Restrict observation to the hosting controller so a presented sheet cannot press a menu beneath it.
                var owner: UIResponder? = superview
                while let responder = owner, !(responder is UIViewController) {
                    owner = responder.next
                }
                ((owner as? UIViewController)?.view ?? window).addGestureRecognizer(contact)
            }
        }

        private final class Contact: UIGestureRecognizer {
            private weak var anchor: Anchor?
            private weak var trackedTouch: UITouch?
            private var pressed = false

            init(anchor: Anchor) {
                self.anchor = anchor
                super.init(target: nil, action: nil)
                cancelsTouchesInView = false
                delaysTouchesBegan = false
                delaysTouchesEnded = false
            }

            override func canPrevent(_: UIGestureRecognizer) -> Bool {
                false
            }

            override func canBePrevented(by _: UIGestureRecognizer) -> Bool {
                false
            }

            override func touchesBegan(_ touches: Set<UITouch>, with _: UIEvent) {
                guard trackedTouch == nil else { return }
                guard let anchor, let touch = touches.first, anchor.bounds.contains(touch.location(in: anchor)) else {
                    state = .failed
                    return
                }
                trackedTouch = touch
                update(true)
            }

            override func touchesMoved(_ touches: Set<UITouch>, with _: UIEvent) {
                guard let anchor, let touch = trackedTouch, touches.contains(touch) else { return }
                update(anchor.bounds.contains(touch.location(in: anchor)))
            }

            override func touchesEnded(_ touches: Set<UITouch>, with _: UIEvent) {
                finish(touches)
            }

            override func touchesCancelled(_ touches: Set<UITouch>, with _: UIEvent) {
                finish(touches)
            }

            private func finish(_ touches: Set<UITouch>) {
                guard let touch = trackedTouch, touches.contains(touch) else { return }
                update(false)
                state = .failed
            }

            override func reset() {
                trackedTouch = nil
                update(false)
            }

            private func update(_ value: Bool) {
                guard pressed != value else { return }
                pressed = value
                anchor?.setPressed?(value)
            }
        }
    }
#endif
