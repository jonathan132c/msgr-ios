import SwiftUI

/// The typing row (MSGR-4.17-IOS, design/msgr/Conversation.dc.html's `role="status"` line): "<Name> is typing" in the
/// 13 pt caption face with a highlight sweeping across it, then three dots bouncing in sequence on the text's
/// baseline. ONE `TimelineView(.animation)` drives the shimmer and all three dots
/// (`TypingIndicatorAnimation.shimmerOffset(at:)` / `dotPhase(dot:at:)`), so they stay in step.
///
/// One identity spans live typing and its 140 ms receive fade (`ConversationListNotices`), retaining `start` while
/// opacity and offset advance from the separate `TypingFade.start`. Expiry and a peer's stop remove it immediately.
/// With Reduce Motion on the shimmer and dots stay static; the timeline pauses only outside a fade so its opacity
/// can still advance. Removing the row tears down the timeline.
///
/// Accessibility: the whole row is ONE element labelled with the copy (identifier `conversation-typing`); the dots are
/// hidden from VoiceOver. The appearance announcement is posted by `ConversationView`
/// (`ConversationPresenter.typingAnnouncement`). Every visual value comes from `ConversationStyle`.
struct TypingIndicatorView: View {
    let text: String
    let fade: TypingFade?
    let showsPhoto: Bool

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// When this row appeared: the animation's time origin.
    @State private var start = TypingIndicatorClock.date(fallback: Date())

    init(text: String, fade: TypingFade? = nil, showsPhoto: Bool = false) {
        self.text = text
        self.fade = fade
        self.showsPhoto = showsPhoto
    }

    var body: some View {
        let reduced = TypingIndicatorMotion.isReduced(system: systemReduceMotion)
        let paused = reduced && fade == nil
        // Read the DEBUG clock in this body as well, so a controlled clock change invalidates a paused timeline.
        let controlledDate = TypingIndicatorClock.controlledDate
        TimelineView(.animation(minimumInterval: nil, paused: paused)) { context in
            let date = controlledDate ?? context.date
            let elapsed = date.timeIntervalSince(start)
            let frame = TypingIndicatorFrame(
                origin: start,
                date: date,
                fadeStart: fade?.start,
                shimmerOffset: reduced ? nil : TypingIndicatorAnimation.shimmerOffset(at: elapsed),
                dots: TypingIndicatorAnimation.dots.map { Self.dotPose(dot: $0, elapsed: elapsed, reduced: reduced) },
                fade: fade.map {
                    MessageMotion.typingFadePose(elapsed: date.timeIntervalSince($0.start), reduced: reduced)
                } ?? TypingFadePose(opacity: 1, offsetY: 0),
                timelinePaused: paused
            )
            HStack(alignment: .lastTextBaseline, spacing: ConversationStyle.typingDotGap) {
                Text(text)
                    .font(ConversationStyle.captionFont)
                    .foregroundStyle(Self.textStyle(shimmerOffset: frame.shimmerOffset))
                dots(poses: frame.dots)
            }
            #if DEBUG
            .modifier(TypingIndicatorFrameObservation(frame: controlledDate == nil ? nil : frame))
            #endif
            .chatBackgroundCaptionSurface(when: showsPhoto)
            .opacity(frame.fade.opacity)
            .offset(y: frame.fade.offsetY)
        }
        // The drawn row's whole accessibility subtree is REPLACED by one text element. `.accessibilityElement(children:
        // .ignore)` (on the timeline or its content, even with the `Text` hidden) still left the shimmering `Text` as a
        // second static text with the copy inside the row on iOS 17 (ConversationTypingIndicatorUITests).
        // The representation carries the row's own caption face and fills the row's frame (leading), so the element's
        // frame is the drawn row's: a bare `Text(text)` in the default body face is taller and is centred on the row,
        // which moved the element's top 1.7 pt up and broke the 10 pt bubble -> typing gap
        // (ConversationSpacingUITests).
        .accessibilityRepresentation {
            Text(text)
                .font(ConversationStyle.captionFont)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("conversation-typing")
        .accessibilityHidden(fade != nil)
    }

    /// The three dots, bottom-aligned (so their bottoms sit on the text's baseline in the row's `lastTextBaseline`
    /// stack) and hidden from VoiceOver.
    private func dots(poses: [TypingDotPhase]) -> some View {
        HStack(alignment: .bottom, spacing: ConversationStyle.typingDotGap) {
            ForEach(TypingIndicatorAnimation.dots, id: \.self) { dot in
                let pose = poses[dot - 1]
                Circle()
                    .fill(ConversationStyle.typingDot)
                    .frame(width: ConversationStyle.typingDotSize, height: ConversationStyle.typingDotSize)
                    .opacity(pose.opacity)
                    .offset(y: -pose.rise * ConversationStyle.typingDotRise)
            }
        }
        .padding(.leading, ConversationStyle.typingDotLeadingInset)
        .accessibilityHidden(true)
    }

    /// A dot's pose: its bounce at `elapsed`, or at rest at `reducedDotOpacity` under Reduce Motion.
    static func dotPose(dot: Int, elapsed: TimeInterval, reduced: Bool) -> TypingDotPhase {
        reduced
            ? TypingDotPhase(rise: 0, opacity: TypingIndicatorAnimation.reducedDotOpacity)
            : TypingIndicatorAnimation.dotPhase(dot: dot, at: elapsed)
    }

    /// The text's fill: plain `typingText` under Reduce Motion, otherwise the shimmer gradient — muted, a `text`
    /// highlight band 30 % of the gradient wide, muted — laid over the text's own bounds (the design's
    /// `background-clip: text`, i.e. the gradient masked by the glyphs), its leading edge at
    /// `TypingIndicatorAnimation.shimmerOffset(at:)`.
    static func textStyle(elapsed: TimeInterval, reduced: Bool) -> AnyShapeStyle {
        textStyle(shimmerOffset: reduced ? nil : TypingIndicatorAnimation.shimmerOffset(at: elapsed))
    }

    private static func textStyle(shimmerOffset: Double?) -> AnyShapeStyle {
        guard let leading = shimmerOffset else { return AnyShapeStyle(ConversationStyle.typingText) }
        let gradient = LinearGradient(
            stops: [
                .init(color: ConversationStyle.typingText, location: 0),
                .init(color: ConversationStyle.typingText, location: ConversationStyle.typingHighlightStart),
                .init(color: ConversationStyle.typingHighlight, location: ConversationStyle.typingHighlightPeak),
                .init(color: ConversationStyle.typingText, location: ConversationStyle.typingHighlightEnd),
                .init(color: ConversationStyle.typingText, location: 1),
            ],
            startPoint: UnitPoint(x: leading, y: 0.5),
            endPoint: UnitPoint(x: leading + TypingIndicatorAnimation.shimmerGradientWidth, y: 0.5)
        )
        return AnyShapeStyle(gradient)
    }
}

/// Whether the typing row's motion is reduced: the system's Reduce Motion setting, or — DEBUG builds only — the
/// UI-test override the app shell installs for `-msgr-ui-test-reduce-motion` (XCUITest cannot turn the system setting
/// on, and `accessibilityReduceMotion` is read-only). A static seam rather than an environment value, like
/// `MessageLinkOpening.uiTestRecorder`, because the conversation is hosted in its own UIKit hosting controller
/// (`SecureContainer`), which a value set at the shell's root would not reliably cross. It is compiled out of Release,
/// so no launch argument can change a shipped build.
@MainActor
public enum TypingIndicatorMotion {
    #if DEBUG
        /// Set by the app shell in a UI-test launch that asks for reduced motion; false in every other launch.
        public static var uiTestReducesMotion = false
        /// Set by a hosted unit test to stand in for the host Mac's Reduce Motion setting, so a rendered proof does
        /// not depend on how the CI runner is configured; nil (every app launch) reads the system's setting.
        static var testSystemReducesMotion: Bool?
    #endif

    /// Whether to draw the static row, given the system's Reduce Motion setting.
    static func isReduced(system: Bool) -> Bool {
        #if DEBUG
            (testSystemReducesMotion ?? system) || uiTestReducesMotion
        #else
            system
        #endif
    }
}
