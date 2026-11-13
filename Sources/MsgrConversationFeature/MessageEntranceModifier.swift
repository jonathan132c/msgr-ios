import SwiftUI

/// MSGR-21.2-IOS: a message row's entrance (design/msgr/MessageMotion.dc.html). While the row's `MessageEntrance`
/// runs, ONE `TimelineView(.animation)` evaluates `MessageMotion.pose` each frame and applies it: the bubble's offset,
/// its scale about the bottom-trailing (send) or bottom-leading (receive) corner, its opacity, a sent bubble's fill /
/// ink / radius cross-fade from the composer field's (`messageEntranceLook`, read by `MessageBubbleView`), and the row
/// opening from 0 to its measured height (`MessageRowGrow`). A row without an entrance gets no `TimelineView` at all,
/// and `ConversationModel` drops the entrance once it ended, so nothing animates once a row is at rest.
///
/// A row at rest is the bare `content`, with no layout or effect wrapper around it: wrapping every resting row in
/// `MessageRowGrow` and identity effects (so the entrance's end would not rebuild the bubble) left a quick reaction's
/// context menu open on iOS 17.5 (ConversationReactionUITests). So the entrance's end, 340–380 ms after the row
/// appeared, rebuilds that one row once: its `@State` (a swipe-to-reply's `dragOffset`, the link memo) starts over, so
/// a swipe begun on a bubble still entering springs back and is started again. That is the accepted cost of keeping
/// resting rows bare; the rebuild happens only once per row, at most 380 ms after it appeared.
///
/// While the row opens it tells the scroll coordinator (`rowGrowth`), so `ConversationScrollState` follows the growth
/// like a viewport change: a list at its newest message stays pinned as older rows glide up; a list read in history,
/// or under a finger, is never moved. Under Reduce Motion (or the shared `-msgr-ui-test-reduce-motion` override) the
/// row is a 150 ms opacity fade only and does not grow. Accessibility is untouched: the row keeps its one element and
/// gains no motion hint, value or trait.
struct MessageEntranceModifier: ViewModifier {
    let entrance: MessageEntrance?
    let rowID: String
    let coordinator: ConversationScrollCoordinator

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    func body(content: Content) -> some View {
        if let entrance {
            let reduced = MessageMotion.isReduced(system: systemReduceMotion)
            TimelineView(.animation) { context in
                let pose = MessageMotion.pose(
                    entrance.kind,
                    elapsed: context.date.timeIntervalSince(entrance.start),
                    reduced: reduced
                )
                MessageRowGrow(fraction: pose.rowHeight) {
                    content
                        .environment(\.messageEntranceLook, Self.look(entrance.kind, pose: pose))
                        .scaleEffect(x: pose.scaleX, y: pose.scaleY, anchor: Self.anchor(entrance.kind))
                        .offset(x: pose.offsetX, y: pose.offsetY)
                        .opacity(pose.opacity)
                }
            }
            .onAppear { coordinator.rowGrowth(rowID, growing: !reduced) }
            .onDisappear { coordinator.rowGrowth(rowID, growing: false) }
        } else {
            content
        }
    }

    /// The corner the bubble scales about: `transform-origin: 100% 100%` (send) / `0% 100%` (receive).
    nonisolated static func anchor(_ kind: MessageMotion.Kind) -> UnitPoint {
        kind == .send ? ConversationStyle.sendAnchor : ConversationStyle.receiveAnchor
    }

    /// A sent bubble's fill, ink and corner share at `pose`; nil (the bubble's own look) for a received one.
    nonisolated static func look(_ kind: MessageMotion.Kind, pose: MessagePose) -> MessageEntranceLook? {
        guard kind == .send else { return nil }
        return MessageEntranceLook(
            fill: ConversationStyle.sendEntranceFill(progress: pose.fillProgress),
            ink: ConversationStyle.sendEntranceInk(progress: pose.fillProgress),
            statusInk: ConversationStyle.sendEntranceStatusInk(progress: pose.fillProgress),
            quoteFill: ConversationStyle.sendEntranceQuoteFill(progress: pose.fillProgress),
            cornerProgress: pose.cornerProgress
        )
    }
}

/// What a sent bubble draws with while it lifts out of the composer (`MessageBubbleView` reads it); nil at rest.
struct MessageEntranceLook: Equatable {
    let fill: Color
    let ink: Color
    /// The status caption's ink (the accent bubble's muted status ink would not read on the field's fill).
    let statusInk: Color
    /// The quote block's fill.
    let quoteFill: Color
    /// 0: the composer field's 15 pt radius; 1: the bubble's own corners.
    let cornerProgress: Double
}

extension EnvironmentValues {
    /// The sent bubble's entrance look (`MessageEntranceModifier`); nil everywhere else.
    @Entry var messageEntranceLook: MessageEntranceLook?
}

/// The row-grow keyframe (`max-height: 0 → measured`): reports `fraction` of its one subview's measured height to the
/// list and lays the subview out at full size from its top (`overflow: visible`), so the rows above glide up as the
/// fraction reaches 1 instead of jumping.
struct MessageRowGrow: Layout {
    let fraction: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let row = subviews.first else { return .zero }
        let size = row.sizeThatFits(proposal)
        return CGSize(width: size.width, height: size.height * min(max(fraction, 0), 1))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        guard let row = subviews.first else { return }
        let size = row.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        row.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: size.height)
        )
    }
}

/// MSGR-21.2-IOS: the typing row fading out before a received bubble (`typing-out`: opacity 1 → 0, 6 pt upward, 140 ms
/// ease-in; under Reduce Motion a fade only). It exists only while `ConversationModel.typingFade` runs, and is hidden
/// from VoiceOver: the peer is no longer typing, so `conversation-typing` is gone at once.
struct TypingFadeOutView: View {
    let fade: TypingFade

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    var body: some View {
        let reduced = MessageMotion.isReduced(system: systemReduceMotion)
        TimelineView(.animation) { context in
            let pose = MessageMotion.typingFadePose(
                elapsed: context.date.timeIntervalSince(fade.start),
                reduced: reduced
            )
            TypingIndicatorView(text: fade.text)
                .opacity(pose.opacity)
                .offset(y: pose.offsetY)
        }
        .accessibilityHidden(true)
    }
}
