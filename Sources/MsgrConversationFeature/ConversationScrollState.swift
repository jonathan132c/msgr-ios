import CoreGraphics

/// The message list's keyboard / composer scroll policy (MSGR-4.12-IOS), kept free of SwiftUI so every branch is
/// pinned by `ConversationScrollStateTests` on macOS.
///
/// The list used to answer EVERY viewport height change (the keyboard showing or hiding, an interactive dismissal,
/// the 1…5-line draft growing, a reply bar appearing) with a scroll to the newest message, so a reader of older
/// messages was thrown to the bottom and a drag fought the programmatic scroll. The invariant now:
/// - a height change while the list was at its newest message re-pins the bottom (`followToBottom`), once the layout
///   has settled — so the last bubble stays above the composer;
/// - a height change while reading older messages does nothing: the scroll view keeps its offset, so the visible
///   messages stay where they were under the header (measured on iOS 17.5), and no scroll is forced;
/// - nothing is performed while the user's finger is on the list; a drag that ends within `bottomTolerance` of the
///   bottom settles onto it;
/// - a keyboard dismissed by a drag that STARTED at the newest message returns there once the keyboard is gone (the
///   drag itself scrolled the list; a scroll during the dismissal would pull the keyboard back up), while one that
///   started in older messages leaves the list where the finger left it; a drag released with the keyboard where it
///   was (the viewport no taller than when it began, and no hide came) disarms, so a later hide no drag caused (a
///   long press's menu) never throws a reader of history to the newest message;
/// - a new last message is NOT decided here: `ConversationView` keeps MSGR-4.11-IOS's follow on `lastMessageID`,
///   except that a message RECEIVED while `isAtBottom` is false is added without motion and counted into the
///   new-messages pill instead (MSGR-21.5-IOS, `ConversationNewMessagesFollow` reading this state);
/// - MSGR-21.2-IOS: while a new row opens (`rowsGrowing`), its growth is treated like a viewport change — re-pinned
///   only for a list at its newest message, never while the finger is down;
/// - MSGR-4.29-IOS: a conversation just opened (`beginOpenSettle`) is pinned to its newest message until the reader
///   first touches the list or the settle ends (`endOpenSettle`): content that sizes in after the open's follow (a
///   photo thumbnail replacing its placeholder) pushes the end of the messages below the viewport with no resize and
///   no entrance, which used to read as "the reader left the bottom" and left the newest message off screen.
///
/// "At the bottom" is judged from the sample taken BEFORE a height change, because the change itself moves the
/// bottom edge. Feed it with `observe(_:)` (each layout sample), `dragChanged(_:)` (the list's pan gesture) and the
/// keyboard's will-show / will-hide / did-hide edges.
struct ConversationScrollState: Equatable, Sendable {
    /// What the list should do after a sample or an edge.
    enum Action: Equatable, Sendable {
        /// Scroll the bottom sentinel to the bottom of the viewport.
        case followToBottom
        /// Leave the scroll position alone.
        case none
    }

    /// One layout sample of the list: its visible height and how far the end of the messages lies below the
    /// viewport's bottom edge (about 0 at the bottom, positive while reading older messages, negative in a bounce or
    /// when the list's bottom padding is showing).
    struct Sample: Equatable, Sendable {
        let viewportHeight: CGFloat
        let distanceToBottom: CGFloat
    }

    /// How close to the end of the content still counts as "at the newest message".
    let bottomTolerance: CGFloat
    /// Height and distance differences below this are layout rounding, not a resize or a scroll.
    static let epsilon: CGFloat = 0.5

    private(set) var isAtBottom = true
    private(set) var isDragging = false
    /// MSGR-21.2-IOS: a new row is opening at the end of the list (its entrance's 0 → measured-height growth), so the
    /// end of the messages moving down is a content change to follow like a resize — re-pinned only at the newest
    /// message, never while the finger is down.
    private(set) var isGrowingRows = false
    /// MSGR-4.30-IOS: the typing row appeared (or changed its copy) at the newest message and has not yet been seen
    /// whole inside the list (`trailingRowMeasured`): its measured layout keeps re-pinning until it is.
    private(set) var followsTrailingRow = false
    /// The typing row's previous overhang while its follow is open; an unchanged one means the scroll stopped
    /// moving it.
    private var lastTrailingOverhang: CGFloat?
    /// MSGR-4.29-IOS: the conversation has just opened and nobody has touched the list yet, so every sample that
    /// finds the end of the messages below the viewport is followed (`beginOpenSettle` / `endOpenSettle`).
    private(set) var isSettlingOpen = false
    private(set) var last: Sample?
    private var lastObservedViewportHeight: CGFloat?
    /// Whether the latest drag since the keyboard showed began at the newest message; nil without one, and cleared on
    /// release when that drag left the keyboard where it was.
    private(set) var dragStartedAtBottom: Bool?
    /// A keyboard hide that a drag from the bottom caused: once the keyboard is gone the list returns to the bottom.
    private(set) var followsWhenHidden = false
    /// The viewport height when the current drag began (the latest sample), nil before any sample.
    private var dragStartHeight: CGFloat?

    /// Whether the viewport is now taller than when the drag began: the keyboard is still down from where the finger
    /// found it (an interactive dismissal in progress), not back where it was.
    private var keyboardMovedDuringDrag: Bool {
        guard let height = last?.viewportHeight, let dragStartHeight else { return false }
        return height - dragStartHeight > Self.epsilon
    }

    init(bottomTolerance: CGFloat) {
        self.bottomTolerance = bottomTolerance
    }

    /// Takes one layout sample and answers whether to re-pin the bottom.
    mutating func observe(_ sample: Sample) -> Action {
        defer {
            last = sample
            lastObservedViewportHeight = sample.viewportHeight
        }
        // MSGR-4.29-IOS: while the open settles, the reader has not scrolled, so wherever the lazy layout or late
        // content left the end of the messages below the viewport, the list belongs at its newest message; a resize
        // keeps the at-the-bottom rule below (blank space under the last bubble re-pins too). A drag ends the
        // settle, so no finger is on the list here.
        if isSettlingOpen {
            isAtBottom = true
            let resized = last.map { abs(sample.viewportHeight - $0.viewportHeight) > Self.epsilon } ?? false
            let off = resized ? abs(sample.distanceToBottom) : sample.distanceToBottom
            return off > Self.epsilon ? .followToBottom : .none
        }
        guard let last else {
            isAtBottom = sample.distanceToBottom <= bottomTolerance
            return .none
        }
        let resized = abs(sample.viewportHeight - last.viewportHeight) > Self.epsilon
        // MSGR-21.2-IOS: an opening row pushed the end of the messages further below the viewport.
        let grew = isGrowingRows && sample.distanceToBottom - last.distanceToBottom > Self.epsilon
        // Mid-drag, or while a dismissal is still animating out, only track where the list is.
        guard resized || grew, !isDragging, !followsWhenHidden else {
            // MSGR-21.2-IOS: while a row opens at the newest message, a sample whose end moved back up but is still
            // past the tolerance is the re-pin catching up with a growth that outran it (a loaded simulator lays the
            // growth out faster than the follow scrolls), not the reader leaving: the list stays at its newest message
            // so the rest of the growth is followed. Only a finger (or a dismissal) decides otherwise.
            // MSGR-4.30-IOS: the same while the typing row's follow is open — the row's own height (31 pt at
            // AccessibilityL, plus its gap) can push the end past the tolerance before the follow lands.
            let catchingUp = (isGrowingRows || followsTrailingRow) && !isDragging && !followsWhenHidden && isAtBottom
            if !catchingUp {
                isAtBottom = sample.distanceToBottom <= bottomTolerance
            }
            return .none
        }
        // A resize: the decision belongs to where the reader was before it.
        guard isAtBottom else {
            isAtBottom = sample.distanceToBottom <= bottomTolerance
            return .none
        }
        // At the newest message the end of the messages must stay on the bottom edge. A smaller viewport leaves it
        // below (positive); a LARGER one — the draft shrinking, a reply bar going, the keyboard leaving without a drag
        // (a long press's menu takes it down) — leaves it above, with blank space under the last bubble, because the
        // scroll view keeps its offset (measured on iOS 17.5: 19 pt per shrunk draft line, 300 pt for the menu). Both
        // re-pin.
        return abs(sample.distanceToBottom) > Self.epsilon ? .followToBottom : .none
    }

    /// A real viewport resize while the lazy sentinel is unrealized. Preserve the last real distance;
    /// a known bottom reader still needs a follow, while history and active drags keep their position.
    mutating func observeMissingViewport(_ height: CGFloat) -> Action {
        guard height.isFinite, height > 0 else { return .none }
        let previous = lastObservedViewportHeight
        lastObservedViewportHeight = height
        guard last != nil, let previous, abs(height - previous) > Self.epsilon,
              isAtBottom, !isDragging, !followsWhenHidden else { return .none }
        return .followToBottom
    }

    /// The list's drag began (`true`) or ended (`false`). `measured` is how far the end of the messages lies below the
    /// viewport's bottom edge at that moment, read off the scroll view itself (nil when it cannot be read).
    ///
    /// MSGR-4.13-IOS: a release is judged from `measured` when there is one, not from the latest sentinel sample. On
    /// iOS 18.5 every slow, held drag into the history was pulled straight back to the newest message by a re-pin
    /// (measured: with the re-pin disabled the drags scrolled). The 1 pt sentinel lives in the lazy stack; once a drag
    /// carries it out of the viewport its samples stop, so the last one can still read "at the bottom" (inferred, not
    /// traced). A fling escaped because the edge scroll is ignored while the list decelerates; on iOS 17 the proxy
    /// re-pin to the unlaid-out sentinel does nothing. The viewport height is kept, so this is never a resize.
    mutating func dragChanged(_ dragging: Bool, distanceToBottom measured: CGFloat? = nil) -> Action {
        guard dragging != isDragging else { return .none }
        isDragging = dragging
        if dragging {
            // MSGR-4.29-IOS: the reader's first touch ends the open's settle; from here the list is theirs.
            isSettlingOpen = false
            dragStartedAtBottom = isAtBottom
            followsWhenHidden = false
            trailingRowEnded()
            dragStartHeight = last?.viewportHeight
            return .none
        }
        if let measured, let sample = last {
            last = Sample(viewportHeight: sample.viewportHeight, distanceToBottom: measured)
            isAtBottom = measured <= bottomTolerance
        }
        // A drag released with the keyboard where it began dismissed nothing: it only scrolled above the keyboard, or
        // the keyboard followed the finger down and sprang back (no will-show need come after the release): a later
        // hide is not its doing. Judged from the viewport at release, not from whether it ever grew under the finger.
        if !followsWhenHidden, !keyboardMovedDuringDrag {
            dragStartedAtBottom = nil
        }
        guard !followsWhenHidden, isAtBottom, let last, last.distanceToBottom > Self.epsilon else { return .none }
        return .followToBottom
    }

    /// MSGR-21.2-IOS: whether any new row is opening (`MessageEntranceModifier`); while one is, `observe(_:)` follows
    /// the growth at the bottom. When the last row stops opening, a list still at its newest message whose end is left
    /// below the viewport (the growth's final frames landed after the last re-pin) settles onto it once more, whatever
    /// the frame timing was; a reader of history or a finger on the list is never moved.
    @discardableResult
    mutating func rowsGrowing(_ growing: Bool) -> Action {
        let ended = isGrowingRows && !growing
        isGrowingRows = growing
        guard ended, isAtBottom, !isDragging, !followsWhenHidden, let last,
              last.distanceToBottom > Self.epsilon else { return .none }
        return .followToBottom
    }

    /// MSGR-4.30-IOS: the typing row appeared (or its copy changed) under the rows. That grows the content with no
    /// resize and no entrance, which `observe(_:)` deliberately leaves alone, so the row's bottom (its descenders and
    /// dots) was left below the list's visible edge, cut off above the composer. A list at its newest message re-pins;
    /// a reader of history, a finger on the list or a drag's keyboard dismissal (whose did-hide settles) never moves.
    ///
    /// The change is signalled before SwiftUI lays the row out, so that first follow can scroll the pre-row layout and
    /// leave the row below the edge (measured at AccessibilityL on iOS 17.5: the follow ran to its last scroll, the row
    /// stayed wholly below the list). The follow therefore stays open (`followsTrailingRow`) until the row's own
    /// measured layout says it is whole, or a re-pin leaves that measurement unchanged (`trailingRowMeasured`), the row
    /// goes away (`trailingRowEnded`), a finger lands, or the coordinator's bounded window ends it.
    mutating func trailingRowChanged() -> Action {
        guard isAtBottom, !isDragging, !followsWhenHidden else { return .none }
        followsTrailingRow = true
        lastTrailingOverhang = nil
        return .followToBottom
    }

    /// MSGR-4.30-IOS: the typing row went away (a peer's stop, the 15 s expiry, a receive's fade) or its follow's
    /// window ended. A removed row is never measured again, so without this the follow would outlive it and keep
    /// treating a pan-less scroll into history as catching up.
    mutating func trailingRowEnded() {
        followsTrailingRow = false
        lastTrailingOverhang = nil
    }

    /// MSGR-4.30-IOS: the typing row was laid out with its bottom `overhang` points below the list's visible bottom
    /// edge (≤ 0: wholly inside). While its follow is open a cut row re-pins — each re-pin moves the row, which
    /// measures again — and the follow closes once the row is whole, a measurement repeats the previous one (the
    /// scroll stopped moving it) or exceeds it (the reader scrolled it further away). A reader of history, a finger or
    /// a drag's keyboard dismissal is never moved.
    mutating func trailingRowMeasured(overhang: CGFloat) -> Action {
        guard followsTrailingRow, !isDragging, !followsWhenHidden else { return .none }
        let previous = lastTrailingOverhang
        lastTrailingOverhang = overhang
        let unchanged = previous.map { abs(overhang - $0) <= Self.epsilon } ?? false
        // MSGR-11.185-IOS: a re-pin only ever moves the row UP toward the visible edge, so an overhang that GREW is a
        // pan-less scroll into history (VoiceOver, a status-bar tap), not the follow catching up: the follow closes
        // and the reader keeps their place, instead of being pulled back to the newest message.
        let grew = previous.map { overhang - $0 > Self.epsilon } ?? false
        guard overhang > Self.epsilon, !unchanged, !grew else {
            trailingRowEnded()
            return .none
        }
        return .followToBottom
    }

    /// MSGR-4.29-IOS: the conversation has just opened. Until the reader first drags the list (`dragChanged(true)`)
    /// or `endOpenSettle()`, the list is at its newest message whatever a sample says, and a sample that finds the
    /// end of the messages below the viewport — the open's follow landing before the lazy rows were laid out, or a
    /// row growing after it (a photo replacing its placeholder) — re-pins the bottom. Begun once per screen.
    mutating func beginOpenSettle() {
        isSettlingOpen = true
        isAtBottom = true
    }

    /// MSGR-4.29-IOS: the open has settled: from here only a resize, an opening row or a release follows.
    mutating func endOpenSettle() {
        isSettlingOpen = false
    }

    /// The keyboard is about to show. Outside a drag that is a fresh focus, so no earlier drag decides anything; during
    /// an interactive dismissal UIKit posts it as the keyboard tracks the finger (measured on iOS 17.5), and the drag
    /// that began it still decides.
    mutating func keyboardWillShow() {
        guard !isDragging else { return }
        dragStartedAtBottom = nil
        followsWhenHidden = false
    }

    /// The keyboard is about to hide. On this screen that is an interactive dismissal (a drag on the list); if that
    /// drag began at the newest message, the list returns there once the keyboard is gone. Only the first hide of a
    /// drag arms it (UIKit may post a second one), and a hide never disarms it. A drag released without moving the
    /// keyboard has already disarmed, so a hide it did not cause (a long press's menu) arms nothing.
    mutating func keyboardWillHide() {
        guard dragStartedAtBottom == true else { return }
        dragStartedAtBottom = nil
        followsWhenHidden = true
    }

    /// The keyboard has gone: the one settle a dismissal from the bottom asked for.
    mutating func keyboardDidHide() -> Action {
        guard followsWhenHidden else { return .none }
        followsWhenHidden = false
        isAtBottom = true
        guard let last, last.distanceToBottom > Self.epsilon else { return .none }
        return .followToBottom
    }
}
