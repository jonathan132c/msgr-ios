#if os(iOS)
    import SwiftUI
    import UIKit

    /// An empty view inside the list's content that finds the enclosing `UIScrollView`. It listens to the native pan
    /// for the scroll coordinator and lets the native scroll view recognize a hold anywhere in its viewport.
    struct ScrollDragProbe: UIViewRepresentable {
        /// Whether a finger is on the list, and at the release how far the end of the messages lies below the viewport.
        let onChange: @MainActor (Bool, CGFloat?) -> Void
        let onBackgroundPress: (() -> Void)?

        func makeUIView(context _: Context) -> ProbeView {
            let view = ProbeView()
            // The enclosing scroll view receives all touches.
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            return view
        }

        func updateUIView(_ view: ProbeView, context _: Context) {
            view.onChange = onChange
            view.onBackgroundPress = onBackgroundPress
            view.attach()
        }

        final class ProbeView: UIView, UIGestureRecognizerDelegate {
            var onChange: (@MainActor (Bool, CGFloat?) -> Void)?
            var onBackgroundPress: (() -> Void)? {
                didSet {
                    let enabled = onBackgroundPress != nil
                    if backgroundPress.isEnabled != enabled {
                        backgroundPress.isEnabled = enabled
                    }
                }
            }

            private weak var scrollView: UIScrollView?
            private lazy var backgroundPress: UILongPressGestureRecognizer = {
                let press = UILongPressGestureRecognizer(target: self, action: #selector(backgroundPressed(_:)))
                press.minimumPressDuration = ConversationStyle.chatBackgroundPressDuration
                // UIKit fails the hold once the touch moves beyond its default allowable distance.
                press.cancelsTouchesInView = false
                press.delaysTouchesEnded = false
                press.delegate = self
                press.isEnabled = false
                return press
            }()

            /// SwiftUI may insert the view first and move it under the scroll view later (same window), so the
            /// enclosing scroll view is looked up again on every move and layout until it is found.
            override func didMoveToWindow() {
                super.didMoveToWindow()
                attach()
            }

            override func didMoveToSuperview() {
                super.didMoveToSuperview()
                attach()
            }

            override func layoutSubviews() {
                super.layoutSubviews()
                attach()
            }

            func attach() {
                let enclosing = window == nil ? nil : enclosingScrollView()
                guard enclosing !== scrollView else { return }
                scrollView?.panGestureRecognizer.removeTarget(self, action: #selector(panChanged(_:)))
                scrollView?.removeGestureRecognizer(backgroundPress)
                scrollView = enclosing
                enclosing?.panGestureRecognizer.addTarget(self, action: #selector(panChanged(_:)))
                enclosing?.addGestureRecognizer(backgroundPress)
            }

            func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
                guard let scrollView else { return false }
                // Reject a touch on a bubble even if the row moves or disappears before the hold is recognized.
                return isBackground(touch.location(in: scrollView), in: scrollView)
            }

            override func gestureRecognizerShouldBegin(_ press: UIGestureRecognizer) -> Bool {
                guard super.gestureRecognizerShouldBegin(press), let scrollView else { return false }
                let panState = scrollView.panGestureRecognizer.state
                guard panState == .possible || panState == .failed else { return false }
                return isBackground(press.location(in: scrollView), in: scrollView)
            }

            private func isBackground(_ point: CGPoint, in scrollView: UIScrollView) -> Bool {
                scrollView.bounds.contains(point) && !ChatBackgroundBubbleBounds.containsPoint(point, in: scrollView)
            }

            func gestureRecognizer(
                _: UIGestureRecognizer,
                shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
            ) -> Bool {
                other === scrollView?.panGestureRecognizer
            }

            @objc private func backgroundPressed(_ press: UILongPressGestureRecognizer) {
                if press.state == .began {
                    onBackgroundPress?()
                }
            }

            private func enclosingScrollView() -> UIScrollView? {
                var ancestor = superview
                while let candidate = ancestor {
                    if let scrollView = candidate as? UIScrollView {
                        return scrollView
                    }
                    ancestor = candidate.superview
                }
                return nil
            }

            @objc private func panChanged(_ pan: UIPanGestureRecognizer) {
                switch pan.state {
                case .began:
                    onChange?(true, nil)
                case .ended, .cancelled, .failed:
                    onChange?(false, (pan.view as? UIScrollView).map(Self.distanceToBottom))
                default:
                    break
                }
            }

            /// How far the end of the messages (the content minus the list's bottom padding, where the sentinel sits)
            /// lies below the visible bottom edge — the sentinel sample's measure, read off the scroll view, which
            /// reports it wherever the list is (MSGR-4.13-IOS).
            static func distanceToBottom(_ scrollView: UIScrollView) -> CGFloat {
                let visibleBottom = scrollView.contentOffset.y + scrollView.bounds.height
                    - scrollView.adjustedContentInset.bottom
                return scrollView.contentSize.height - ConversationStyle.listBottomPadding - visibleBottom
            }
        }
    }
#endif
