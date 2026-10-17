import Combine
import SwiftUI
#if os(iOS)
    import UIKit
#endif

/// Applies `ConversationScrollState` to the message list (MSGR-4.12-IOS). A plain reference held in `@State`, so a
/// per-frame layout sample never re-renders the screen; only a decided `followToBottom` touches the scroll position,
/// and only after a yield, once SwiftUI has laid out the resized viewport.
@MainActor
final class ConversationScrollCoordinator {
    private(set) var state = ConversationScrollState(bottomTolerance: ConversationStyle.scrollBottomTolerance)
    private var pending: Task<Void, Never>?
    /// The list's `ScrollViewReader` proxy, handed over when the list appears.
    private var proxy: ScrollViewProxy?

    func attach(_ proxy: ScrollViewProxy) {
        self.proxy = proxy
    }

    func observe(_ sample: ConversationScrollState.Sample?) {
        guard let sample else { return }
        perform(state.observe(sample))
    }

    func dragChanged(_ dragging: Bool) {
        if dragging {
            // A finger on the list wins over any settle still queued.
            pending?.cancel()
            pending = nil
        }
        perform(state.dragChanged(dragging))
    }

    func keyboardWillChange(showing: Bool) {
        if showing {
            state.keyboardWillShow()
        } else {
            state.keyboardWillHide()
        }
    }

    func keyboardDidHide() {
        perform(state.keyboardDidHide())
    }

    private func perform(_ action: ConversationScrollState.Action) {
        guard action == .followToBottom else { return }
        pending?.cancel()
        pending = Task { @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled, let self, !state.isDragging else { return }
            proxy?.scrollTo(ConversationScrollCoordinator.bottomID, anchor: .bottom)
        }
    }

    /// The 1 pt sentinel under the last row.
    static let bottomID = "conversation-bottom"
}

extension ConversationScrollState.Sample {
    /// The sample read off the 1 pt bottom sentinel, measured against the scroll view's visible bounds (iOS 17 /
    /// macOS 14), or nil before it is inside a scroll view. The sentinel, not the whole lazy stack: the stack's total
    /// height is an estimate that jumps by thousands of points while rows load (measured on iOS 17.5), the position
    /// of the realized last row does not.
    init?(sentinel proxy: GeometryProxy) {
        guard let visible = proxy.bounds(of: .scrollView) else { return nil }
        self.init(viewportHeight: visible.height, distanceToBottom: proxy.size.height - visible.maxY)
    }
}

extension View {
    /// Feeds `coordinator` the list's pan gesture edges and the keyboard's will-show / will-hide / did-hide (iOS); a
    /// no-op on macOS, where there is neither.
    func conversationScrollSignals(_ coordinator: ConversationScrollCoordinator) -> some View {
        #if os(iOS)
            background(
                ScrollDragProbe { coordinator.dragChanged($0) }
                    .accessibilityHidden(true)
            )
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                coordinator.keyboardWillChange(showing: true)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                coordinator.keyboardWillChange(showing: false)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                coordinator.keyboardDidHide()
            }
        #else
            self
        #endif
    }
}

#if os(iOS)
    /// An empty view inside the list's content that finds the enclosing `UIScrollView` and listens to its pan
    /// gesture — iOS 17 has no SwiftUI scroll-phase API. If no scroll view is found, nothing is reported and the policy
    /// falls back to geometry alone.
    private struct ScrollDragProbe: UIViewRepresentable {
        let onChange: @MainActor (Bool) -> Void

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
            var onChange: (@MainActor (Bool) -> Void)?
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
                    onChange?(true)
                case .ended, .cancelled, .failed:
                    onChange?(false)
                default:
                    break
                }
            }
        }
    }
#endif
