import Combine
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
    /// MSGR-21.5-IOS: the list has just come back to its newest message (`isAtBottom` turned true) — once per return,
    /// never per sample — so the view hides the new-messages pill.
    var onReachedBottom: (@MainActor () -> Void)?

    /// Whether a finger is on the list: a queued follow is dropped rather than fight it.
    var isDragging: Bool {
        state.isDragging
    }

    /// Whether the list is at its newest message, as the latest sample or release judged it (MSGR-21.5-IOS reads it
    /// when a message arrives, before the grown content is sampled).
    var isAtBottom: Bool {
        state.isAtBottom
    }

    func observe(_ sample: ConversationScrollState.Sample?) {
        guard let sample else { return }
        let wasAtBottom = state.isAtBottom
        let action = state.observe(sample)
        reportReachedBottom(from: wasAtBottom)
        // MSGR-21.2-IOS: while a row opens, a growth frame's follow is dropped while the previous one has not
        // scrolled yet: each new request restarts the view's follow task, so a follow per frame cancelled every
        // earlier one between its row-id and its sentinel scroll. The pending follow reads the grown layout when it
        // runs, and the end of the growth settles the list once more (`rowGrowth`). MSGR-4.29-IOS: so does the open.
        if action == .followToBottom, state.isGrowingRows || state.isSettlingOpen, followInFlight {
            return
        }
        perform(action)
    }

    /// MSGR-4.29-IOS: how long after the open late content (a decrypted photo) is followed without a touch. Bounded,
    /// so a pan-less scroll (VoiceOver) is never pulled back for long and a follow cannot repeat for ever.
    static let openSettleWindow: Duration = .seconds(5)
    private var openSettleBegun = false
    private(set) var openSettleTask: Task<Void, Never>? // the pending end of the open's settle; tests await it

    /// MSGR-4.29-IOS: the screen opened. Begins `ConversationScrollState.beginOpenSettle` once per coordinator (the
    /// screen's `@State`, so returning from a pushed screen never re-pins history), ended by a drag or `window`.
    func conversationOpened(settlingFor window: Duration = ConversationScrollCoordinator.openSettleWindow) {
        guard !openSettleBegun else { return }
        openSettleBegun = true
        state.beginOpenSettle()
        openSettleTask = Task { [weak self] in
            try? await Task.sleep(for: window)
            self?.state.endOpenSettle()
        }
    }

    /// Missing anchors cannot supply a distance, but their own viewport can still report a resize.
    func observeMissingViewport(_ projection: ConversationSentinelProjection) {
        guard projection.owner == ObjectIdentifier(self), let height = projection.missingViewportHeight else { return }
        perform(state.observeMissingViewport(height))
    }

    /// `distanceToBottom`: the scroll view's own reading at the edge (MSGR-4.13-IOS), so a release is judged from where
    /// the list is, not from a sentinel sample the lazy stack stopped delivering.
    func dragChanged(_ dragging: Bool, distanceToBottom: CGFloat? = nil) {
        let wasAtBottom = state.isAtBottom
        let action = state.dragChanged(dragging, distanceToBottom: distanceToBottom)
        reportReachedBottom(from: wasAtBottom)
        perform(action)
    }

    /// MSGR-21.2-IOS: the rows whose entrance is opening them (`MessageEntranceModifier`).
    private var growingRows: Set<String> = []

    /// Row `rowID` started (`true`) or stopped opening; while any row opens, growth at the bottom is followed, and the
    /// last one to stop settles a list at its newest message (called from the entrance's `onDisappear`, so after the
    /// row went back to rest).
    func rowGrowth(_ rowID: String, growing: Bool) {
        if growing {
            if growingRows.isEmpty {
                // A fresh growth never inherits a follow the view did not report finished (a list torn down
                // mid-follow).
                followInFlight = false
            }
            growingRows.insert(rowID)
        } else {
            growingRows.remove(rowID)
        }
        perform(state.rowsGrowing(!growingRows.isEmpty))
    }

    /// MSGR-4.30-IOS: the typing row appeared or changed its copy under the rows; a list at its newest message re-pins
    /// so the row is never left cut off at the list's bottom edge (`ConversationScrollState.trailingRowChanged`).
    func trailingRowChanged() {
        perform(state.trailingRowChanged())
    }

    /// MSGR-4.30-IOS: the typing row's own layout, measured against the list's visible bounds (`overhang`: how far its
    /// bottom lies below the visible bottom edge; nil before it is inside a scroll view). It re-pins while the row's
    /// follow is open and the row is still cut, so the follow lands on the laid-out row, not the pre-row layout.
    func trailingRowMeasured(overhang: CGFloat?) {
        guard let overhang else { return }
        perform(state.trailingRowMeasured(overhang: overhang))
    }

    /// MSGR-21.2-IOS: whether a requested follow has not yet scrolled (`followFinished`); growth frames coalesce on it.
    private(set) var followInFlight = false

    /// The view's follow task for the latest request has scrolled, or will not (a finger is on the list). Not called
    /// for a task a newer request replaced: that newer one reports instead.
    func followFinished() {
        followInFlight = false
    }

    func keyboardWillChange(showing: Bool) {
        if showing {
            state.keyboardWillShow()
        } else {
            state.keyboardWillHide()
        }
    }

    func keyboardDidHide() {
        let wasAtBottom = state.isAtBottom
        let action = state.keyboardDidHide()
        reportReachedBottom(from: wasAtBottom)
        perform(action)
    }

    /// A decision, not a sample: only the false → true transition reaches the view.
    private func reportReachedBottom(from wasAtBottom: Bool) {
        guard !wasAtBottom, state.isAtBottom else { return }
        onReachedBottom?()
    }

    private func perform(_ action: ConversationScrollState.Action) {
        guard action == .followToBottom else { return }
        followInFlight = true
        onFollow?()
    }

    /// `shouldFollow` for a follow task, reporting `followFinished` when the answer is "no" for any reason but a newer
    /// request replacing the task.
    func shouldFollowOrFinish(_ request: Int) async -> Bool {
        let follow = await shouldFollow(request)
        if !follow, !Task.isCancelled {
            followFinished()
        }
        return follow
    }

    /// Whether the view's follow task for `request` should scroll: never for the initial 0, and only once SwiftUI has
    /// laid out the resized viewport (a yield) and while no finger is on the list.
    func shouldFollow(_ request: Int) async -> Bool {
        guard request > 0 else { return false }
        await Task.yield()
        return !Task.isCancelled && !isDragging
    }

    /// Whether the view's new-last-message follow should scroll: the database observation arrives asynchronously, so
    /// only once SwiftUI has installed the new rows (a yield) and the task was not replaced meanwhile.
    static func rowsInstalled() async -> Bool {
        await Task.yield()
        return !Task.isCancelled
    }

    /// The 1 pt sentinel under the last row.
    static let bottomID = "conversation-bottom"
    /// MSGR-4.30-IOS: the typing row's scroll id. A re-pin scrolls it to the bottom edge before the sentinel, so the
    /// row ends wholly on screen even when the sentinel under it is not realized yet: at AccessibilityL on iOS 17.5 the
    /// row-then-sentinel follow left the last message on the edge and the row below it (measured). Scrolling to an id
    /// the list does not hold (no typing row) does nothing.
    static let typingRowID = "conversation-typing-row"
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

    /// Scrolls the message list to the end of the messages for a new followed message (MSGR-4.11-IOS: once SwiftUI has
    /// installed the new rows, after a yield; MSGR-21.5-IOS: `lastMessageID` is the row the list FOLLOWS, which a
    /// message received while reading history does not advance — `ConversationNewMessagesFollow` decides it) and
    /// for each new re-pin `request` of the coordinator (once SwiftUI has laid out the resized viewport, after a
    /// yield, unless a finger is on the list). On iOS 18 and later each realizes the newest row by proxy ID, yields,
    /// then requests the bottom edge through `ScrollPosition`.
    /// This preserves the final edge operation: on iOS 26.2 a `ScrollViewProxy` scroll to the
    /// bottom sentinel after the keyboard shrank the list was issued and left the offset where it was (measured),
    /// while the edge scroll moved it to the end. On iOS 17 both go through `proxy`, as before.
    ///
    /// On iOS 17 a new last message and a re-pin are both first scrolled to by the row id, then to the sentinel: deep
    /// in history the lazy sentinel is not realized, so a proxy scroll to it alone did nothing (measured on iOS 17.5).
    /// The same holds after a resize the list fell behind: on a loaded iOS 17.5 simulator each keyboard frame's re-pin
    /// replaced the previous one before it scrolled, the sentinel ended 300 pt below the list and stopped reporting,
    /// and every later sentinel-only scroll left the newest message under the keyboard (MSGR-21.2-IOS). The iOS 18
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
                ScrollDragProbe { coordinator.dragChanged($0, distanceToBottom: $1) }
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

private struct ConversationBottomFollow: ViewModifier {
    let lastMessageID: String?
    let request: Int
    let coordinator: ConversationScrollCoordinator
    let proxy: ScrollViewProxy

    func body(content: Content) -> some View {
        follow(content)
            // MSGR-4.29-IOS: opening lands at the newest message even when rows size in after the open's follow.
            .onAppear { coordinator.conversationOpened() }
    }

    @ViewBuilder
    private func follow(_ content: Content) -> some View {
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
                    guard await coordinator.shouldFollowOrFinish(request) else { return }
                    // The row first here too: a resize can leave the sentinel unrealized (`conversationBottomFollow`).
                    if let lastMessageID {
                        proxy.scrollTo(lastMessageID, anchor: .bottom)
                        guard await coordinator.shouldFollowOrFinish(request) else { return }
                    }
                    proxy.scrollTo(ConversationScrollCoordinator.typingRowID, anchor: .bottom)
                    proxy.scrollTo(ConversationScrollCoordinator.bottomID, anchor: .bottom)
                    coordinator.followFinished()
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
                position.scrollTo(edge: .bottom)
            }
            .task(id: request) {
                guard await coordinator.shouldFollowOrFinish(request) else { return }
                if let lastMessageID {
                    proxy.scrollTo(lastMessageID, anchor: .bottom)
                    guard await coordinator.shouldFollowOrFinish(request) else { return }
                }
                proxy.scrollTo(ConversationScrollCoordinator.typingRowID, anchor: .bottom)
                position.scrollTo(edge: .bottom)
                coordinator.followFinished()
            }
    }
}

#if os(iOS)
    /// An empty view inside the list's content that finds the enclosing `UIScrollView` and listens to its pan
    /// gesture — iOS 17 has no SwiftUI scroll-phase API. If no scroll view is found, nothing is reported and the policy
    /// falls back to geometry alone.
    private struct ScrollDragProbe: UIViewRepresentable {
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
