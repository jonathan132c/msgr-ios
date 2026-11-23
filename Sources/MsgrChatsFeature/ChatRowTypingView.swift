import SwiftUI

/// A chat row's typing line (MSGR-22.4-IOS, design/msgr/ChatListTyping.dc.html `.row-typing`): the typing copy in the
/// accent at 15 pt weight 500, then three 4 pt accent dots on the text's baseline, each rising 3 pt and 50 → 100 %
/// opacity on a 1.2 s loop, 150 ms apart (`ChatRowTypingAnimation`). ONE `TimelineView(.animation)` drives the dots
/// and runs only while the line is on screen: it is paused from the moment the row leaves the screen (`onDisappear`;
/// the List also stops drawing the row) until it comes back (`onAppear`), and a row that stops typing drops it.
/// Reduce Motion (or `ChatRowTypingMotion`'s DEBUG UI-test override) pauses it too: static text, dots at 90 %. The
/// line (dots included) is hidden from VoiceOver; the row's own label carries the copy
/// (`ChatRowPresenter.rowAccessibilityLabel`). Every visual value comes from `ChatListStyle`.
struct ChatRowTypingView: View {
    let conversationID: String
    let text: String

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    /// When this line appeared: the animation's time origin.
    @State private var start = Date()
    /// Whether the line is on screen: between `onAppear` and `onDisappear`, and (iOS 18+) while any of it is visible in
    /// the scrolling list. A List keeps a row scrolled just past its edge alive without `onDisappear`, so on iOS 26 the
    /// visibility signal is what pauses that row's timeline (ChatListTypingUITests, a slow runner's short swipes).
    @State private var isOnScreen = false

    var body: some View {
        let reduced = ChatRowTypingMotion.isReduced(system: systemReduceMotion)
        let paused = ChatRowTypingMotion.isTimelinePaused(reduced: reduced, onScreen: isOnScreen)
        HStack(alignment: .lastTextBaseline, spacing: ChatListStyle.typingDotGap) {
            Text(text)
                .font(ChatListStyle.typingFont)
                .foregroundStyle(ChatListStyle.typingText)
                .lineLimit(1)
                .truncationMode(.tail)
            TimelineView(.animation(minimumInterval: nil, paused: paused)) { context in
                ChatRowTypingDots(elapsed: context.date.timeIntervalSince(start), reduced: reduced)
            }
            .fixedSize()
        }
        // The row's ONE element carries the copy as its label's trailing phrase. The row's `children: .ignore` alone
        // still left this text as a second static text on iOS 17 (ChatListTypingUITests), so the whole line, dots
        // included, is hidden here.
        .accessibilityHidden(true)
        .onAppear { setOnScreen(true, reduced: reduced) }
        .onDisappear { setOnScreen(false, reduced: reduced) }
        .modifier(ChatRowScrollVisibility { visible in setOnScreen(visible, reduced: reduced) })
        .onChange(of: reduced) { _, nowReduced in
            ChatRowTypingMotion.timelineChanged(conversationID, running: isOnScreen && !nowReduced)
        }
    }

    private func setOnScreen(_ onScreen: Bool, reduced: Bool) {
        guard onScreen != isOnScreen else { return }
        isOnScreen = onScreen
        ChatRowTypingMotion.timelineChanged(conversationID, running: onScreen && !reduced)
    }
}

/// iOS 18+ / macOS 15+: reports whether any of the line is visible in its scroll container. Earlier systems rely on
/// `onAppear` / `onDisappear` alone.
private struct ChatRowScrollVisibility: ViewModifier {
    let onChange: (Bool) -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            content.onScrollVisibilityChange(threshold: 0.01) { visible in onChange(visible) }
        } else {
            content
        }
    }
}

/// The three dots at one instant, bottom-aligned so their bottoms sit on the text's baseline in the line's
/// `lastTextBaseline` stack. Its own view so a render test can draw one frame of it.
struct ChatRowTypingDots: View {
    let elapsed: TimeInterval
    let reduced: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: ChatListStyle.typingDotGap) {
            ForEach(ChatRowTypingAnimation.dots, id: \.self) { dot in
                let pose = ChatRowTypingAnimation.dotPose(dot: dot, elapsed: elapsed, reduced: reduced)
                RoundedRectangle(cornerRadius: ChatListStyle.typingDotRadius, style: .continuous)
                    .fill(ChatListStyle.typingDot)
                    .frame(width: ChatListStyle.typingDotSize, height: ChatListStyle.typingDotSize)
                    .opacity(pose.opacity)
                    .offset(y: -pose.rise * ChatListStyle.typingDotRise)
            }
        }
    }
}

/// Whether the chat row's typing motion is reduced: the system's Reduce Motion setting, or — DEBUG builds only — the
/// UI-test override the app shell installs for `-msgr-ui-test-reduce-motion` (the same launch argument that drives the
/// conversation screen's `TypingIndicatorMotion`; XCUITest cannot turn the system setting on). Compiled out of Release.
@MainActor
public enum ChatRowTypingMotion {
    #if DEBUG
        /// Set by the app shell in a UI-test launch that asks for reduced motion; false in every other launch.
        public static var uiTestReducesMotion = false
    #endif

    /// Whether to draw the static line, given the system's Reduce Motion setting.
    static func isReduced(system: Bool) -> Bool {
        #if DEBUG
            system || uiTestReducesMotion
        #else
            system
        #endif
    }

    /// Whether a typing line's timeline is paused: under Reduce Motion, and whenever the line is off screen.
    static func isTimelinePaused(reduced: Bool, onScreen: Bool) -> Bool {
        reduced || !onScreen
    }

    /// Records that `conversationID`'s typing timeline started or stopped running (DEBUG: `ChatRowTypingTimelines`,
    /// read by the UI-test probe; nothing in Release).
    static func timelineChanged(_ conversationID: String, running: Bool) {
        #if DEBUG
            ChatRowTypingTimelines.shared.set(conversationID, running: running)
        #endif
    }
}

#if DEBUG
    /// DEBUG builds only (MSGR-22.4-IOS AC4): which chat rows' typing timelines are running right now — on screen and
    /// not reduced — so a UI test can see a row's timeline stop as it leaves the screen (the app shell's typing launch
    /// shows `running` in an invisible probe, `ui-test-typing-timelines`). Compiled out of Release.
    @MainActor
    @Observable
    public final class ChatRowTypingTimelines {
        public static let shared = ChatRowTypingTimelines()

        /// The conversation ids whose typing timeline runs, sorted.
        public private(set) var running: [String] = []

        func set(_ conversationID: String, running isRunning: Bool) {
            var ids = Set(running)
            if isRunning {
                ids.insert(conversationID)
            } else {
                ids.remove(conversationID)
            }
            let sorted = ids.sorted()
            if sorted != running {
                running = sorted
            }
        }
    }
#endif
