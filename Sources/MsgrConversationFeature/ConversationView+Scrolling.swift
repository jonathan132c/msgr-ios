import Combine
import Foundation
import SwiftUI
#if os(iOS)
    import UIKit
#endif

/// Applies `ConversationScrollState` to the message list (MSGR-4.12-IOS). A plain reference held in `@State`, so a
/// per-frame layout sample never re-renders the screen; only a decided `followToBottom` reaches the view, as one more
/// re-pin request through `onFollow`, which the list performs (`conversationBottomFollow`).
@MainActor
final class ConversationScrollCoordinator {
    private(set) var state = ConversationScrollState(bottomTolerance: ConversationStyle.scrollBottomTolerance)
    /// Asks the view for one scroll to the end of the messages.
    var onFollow: (@MainActor () -> Void)?

    let diagnosticsEnabled = ProcessInfo.processInfo.arguments.contains("-msgr-ui-test-scroll")
    var traceSink: ((String) -> Void)?
    var traceGeometry: (() -> String)?
    private var traceLines: [String] = []
    private var traceSequence = 0

    func trace(_ event: String) {
        guard diagnosticsEnabled else { return }
        traceSequence += 1
        let sample = state.last.map { "h=\($0.viewportHeight),d=\($0.distanceToBottom)" } ?? "nil"
        let time = String(format: "%.3f", ProcessInfo.processInfo.systemUptime)
        traceLines.append("\(traceSequence) @\(time) \(event) last=\(sample) bottom=\(state.isAtBottom) drag=\(state.isDragging) hidden=\(state.followsWhenHidden) \(traceGeometry?() ?? "")")
        if traceLines.count > 120 { traceLines.removeFirst(traceLines.count - 120) }
        traceSink?(traceLines.joined(separator: "\n"))
    }

    /// Whether a finger is on the list: a queued follow is dropped rather than fight it.
    var isDragging: Bool {
        state.isDragging
    }

    func observe(_ sample: ConversationScrollState.Sample?) {
        trace("observe incoming=" + (sample.map { "h=\($0.viewportHeight),d=\($0.distanceToBottom)" } ?? "nil"))
        guard let sample else { trace("observe nil ignored"); return }
        let action = state.observe(sample)
        trace("observe after action=\(action)")
        perform(action)
    }

    /// Missing anchors cannot supply a distance, but their own viewport can still report a resize.
    func observeMissingViewport(_ projection: ConversationSentinelProjection) {
        guard projection.owner == ObjectIdentifier(self), let height = projection.missingViewportHeight else { return }
        trace("missing viewport before height=\(height)")
        perform(state.observeMissingViewport(height))
        trace("missing viewport after height=\(height)")
    }

    /// `distanceToBottom`: the scroll view's own reading at the edge (MSGR-4.13-IOS), so a release is judged from where
    /// the list is, not from a sentinel sample the lazy stack stopped delivering.
    func dragChanged(_ dragging: Bool, distanceToBottom: CGFloat? = nil) {
        trace("pan before dragging=\(dragging) measured=\(String(describing: distanceToBottom))")
        perform(state.dragChanged(dragging, distanceToBottom: distanceToBottom))
        trace("pan after")
    }

    func keyboardWillChange(showing: Bool) {
        trace("keyboard willChange before showing=\(showing)")
        if showing {
            state.keyboardWillShow()
        } else {
            state.keyboardWillHide()
        }
        trace("keyboard willChange after showing=\(showing)")
    }

    func keyboardDidHide() {
        trace("keyboard didHide before")
        perform(state.keyboardDidHide())
        trace("keyboard didHide after")
    }

    private func perform(_ action: ConversationScrollState.Action) {
        trace("perform action=\(action)")
        guard action == .followToBottom else { return }
        onFollow?()
    }

    /// Whether the view's follow task for `request` should scroll: never for the initial 0, and only once SwiftUI has
    /// laid out the resized viewport (a yield) and while no finger is on the list.
    func shouldFollow(_ request: Int) async -> Bool {
        trace("request=\(request) before yield")
        guard request > 0 else { return false }
        await Task.yield()
        let allowed = !Task.isCancelled && !isDragging
        trace("request=\(request) after yield allowed=\(allowed) cancelled=\(Task.isCancelled)")
        return allowed
    }

    /// Whether the view's new-last-message follow should scroll: the database observation arrives asynchronously, so
    /// only once SwiftUI has installed the new rows (a yield) and the task was not replaced meanwhile.
    static func rowsInstalled() async -> Bool {
        await Task.yield()
        return !Task.isCancelled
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
    /// Keep short chats bottom-aligned where SwiftUI supports an alignment-only anchor. Initial placement and
    /// content-size changes belong to the explicit row/edge follow below: an automatic bottom anchor competes
    /// with lazy rich-row realization on iOS 17 and can leave a restored preview below the reachable viewport.
    @ViewBuilder
    func conversationShortContentAlignment() -> some View {
        if #available(iOS 18, macOS 15, *) {
            defaultScrollAnchor(.bottom, for: .alignment)
        } else {
            self
        }
    }

    /// Scrolls the message list to the end of the messages for a new last message (MSGR-4.11-IOS: once SwiftUI has
    /// installed the new rows, after a yield) and for each new re-pin `request` of the coordinator (once SwiftUI has
    /// laid out the resized viewport, after a yield, unless a finger is on the list). On iOS 18 and later each
    /// realizes the newest row by proxy ID, yields, then requests the bottom edge through `ScrollPosition`.
    /// This preserves the final edge operation: on iOS 26.2 a `ScrollViewProxy` scroll to the
    /// bottom sentinel after the keyboard shrank the list was issued and left the offset where it was (measured),
    /// while the edge scroll moved it to the end. On iOS 17 both go through `proxy`, as before.
    ///
    /// On iOS 17 a new last message is first scrolled to by its row id, then to the sentinel: deep in history the
    /// lazy sentinel is not realized, so a proxy scroll to it alone did nothing (measured on iOS 17.5). The iOS 18
    /// path uses an edge-only position, with no configured automatic row-identity tracking. Its existing follow
    /// tasks realize the semantic last row before requesting an estimated bottom edge; no request is added while
    /// reading history. Proxy effects on SwiftUI's internal position binding remain unproven.
    func conversationBottomFollow(
        lastMessageID: String?,
        request: Int,
        coordinator: ConversationScrollCoordinator,
        proxy: ScrollViewProxy
    ) -> some View {
        modifier(
            ConversationBottomFollow(
                lastMessageID: lastMessageID, request: request, coordinator: coordinator, proxy: proxy
            )
        )
    }

    /// Feeds `coordinator` the list's pan gesture edges and the keyboard's will-show / will-hide / did-hide (iOS); a
    /// no-op on macOS, where there is neither.
    func conversationScrollSignals(_ coordinator: ConversationScrollCoordinator) -> some View {
        #if os(iOS)
            background(
                ScrollDragProbe(coordinator: coordinator) { coordinator.dragChanged($0, distanceToBottom: $1) }
                    .accessibilityHidden(!coordinator.diagnosticsEnabled)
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

private struct ConversationBottomFollow: ViewModifier {
    let lastMessageID: String?
    let request: Int
    let coordinator: ConversationScrollCoordinator
    let proxy: ScrollViewProxy

    func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, *) {
            content.modifier(
                ConversationEdgeFollow(
                    lastMessageID: lastMessageID, request: request, coordinator: coordinator, proxy: proxy
                )
            )
        } else {
            content
                .task(id: lastMessageID) {
                    guard await ConversationScrollCoordinator.rowsInstalled() else { return }
                    // The row first: deep in history the sentinel is not realized (`conversationBottomFollow`).
                    if let lastMessageID {
                        proxy.scrollTo(lastMessageID, anchor: .bottom)
                        guard await ConversationScrollCoordinator.rowsInstalled() else { return }
                    }
                    proxy.scrollTo(ConversationScrollCoordinator.bottomID, anchor: .bottom)
                }
                .task(id: request) {
                    guard await coordinator.shouldFollow(request) else { return }
                    proxy.scrollTo(ConversationScrollCoordinator.bottomID, anchor: .bottom)
                }
        }
    }
}

@available(iOS 18, macOS 15, *)
private struct ConversationEdgeFollow: ViewModifier {
    let lastMessageID: String?
    let request: Int
    let coordinator: ConversationScrollCoordinator
    let proxy: ScrollViewProxy
    @State private var position = ScrollPosition(edge: .bottom)

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .task(id: lastMessageID) {
                guard await ConversationScrollCoordinator.rowsInstalled() else { return }
                if let lastMessageID {
                    proxy.scrollTo(lastMessageID, anchor: .bottom)
                    guard await ConversationScrollCoordinator.rowsInstalled() else { return }
                }
                coordinator.trace("edge before request=\(request)")
                position.scrollTo(edge: .bottom)
                coordinator.trace("edge after request=\(request)")
            }
            .task(id: request) {
                coordinator.trace("follow task entered request=\(request)")
                guard await coordinator.shouldFollow(request) else { return }
                if let lastMessageID {
                    coordinator.trace("proxy before request=\(request) last=\(lastMessageID)")
                    proxy.scrollTo(lastMessageID, anchor: .bottom)
                    coordinator.trace("proxy after request=\(request)")
                    guard await coordinator.shouldFollow(request) else { return }
                }
                coordinator.trace("edge before request=\(request)")
                position.scrollTo(edge: .bottom)
                coordinator.trace("edge after request=\(request)")
            }
    }
}

#if os(iOS)
    /// An empty view inside the list's content that finds the enclosing `UIScrollView` and listens to its pan
    /// gesture — iOS 17 has no SwiftUI scroll-phase API. If no scroll view is found, nothing is reported and the policy
    /// falls back to geometry alone.
    private struct ScrollDragProbe: UIViewRepresentable {
        /// Whether a finger is on the list, and at the release how far the end of the messages lies below the viewport.
        let coordinator: ConversationScrollCoordinator
        let onChange: @MainActor (Bool, CGFloat?) -> Void

        func makeUIView(context _: Context) -> ProbeView {
            let view = ProbeView()
            // Never a touch target: it only listens to the scroll view's own pan recognizer.
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            if coordinator.diagnosticsEnabled {
                view.isAccessibilityElement = true
                view.accessibilityIdentifier = "conversation-scroll-debug"
                view.accessibilityLabel = "Scroll diagnostic"
                coordinator.traceSink = { [weak view] value in view?.accessibilityValue = value }
                coordinator.traceGeometry = { [weak view] in view?.diagnosticGeometry() ?? "probe gone" }
            }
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

            func diagnosticGeometry() -> String {
                guard let scroll = enclosingScrollView() else { return "scroll=nil" }
                return "offset=\(scroll.contentOffset) content=\(scroll.contentSize) bounds=\(scroll.bounds) insets=\(scroll.adjustedContentInset)"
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
