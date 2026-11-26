#if os(iOS)
    import SwiftUI
    import UIKit

    /// An empty view inside the list's content that finds the enclosing `UIScrollView` and listens to its pan
    /// gesture — iOS 17 has no SwiftUI scroll-phase API. If no scroll view is found, nothing is reported and the policy
    /// falls back to geometry alone.
    struct ScrollDragProbe: UIViewRepresentable {
        /// Whether a finger is on the list, and at the release how far the end of the messages lies below the viewport.
        let onChange: @MainActor (Bool, CGFloat?) -> Void

        func makeUIView(context _: Context) -> ProbeView {
            let view = ProbeView()
            // Never a touch target: it only listens to the scroll view's own pan recognizer.
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            return view
        }

        func updateUIView(_ view: ProbeView, context _: Context) {
            view.onChange = onChange
            view.attach()
        }

        final class ProbeView: UIView {
            var onChange: (@MainActor (Bool, CGFloat?) -> Void)?
            private weak var observed: UIPanGestureRecognizer?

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
                let pan = window == nil ? nil : enclosingScrollView()?.panGestureRecognizer
                guard pan !== observed else { return }
                observed?.removeTarget(self, action: #selector(panChanged(_:)))
                pan?.addTarget(self, action: #selector(panChanged(_:)))
                observed = pan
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
