import MsgrCore
import MsgrDesign
import SwiftUI

/// Whether the viewer's motion is reduced: the system's Reduce Motion, or — DEBUG builds only — the override the app
/// shell installs for `-msgr-ui-test-reduce-motion` (XCUITest cannot turn the system setting on).
@MainActor
public enum StoryViewerMotion {
    #if DEBUG
        /// Set by the app shell in a UI-test launch that asks for reduced motion; false in every other launch.
        public static var uiTestReducesMotion = false
    #endif

    static func isReduced(system: Bool) -> Bool {
        #if DEBUG
            system || uiTestReducesMotion
        #else
            system
        #endif
    }
}

/// MsgrStoryViewer (MSGR-23.12-IOS, design/msgr/StoryViewer.dc.html's "Story viewer" artboard): the full-screen,
/// always-dark viewer a Stories row opens. The stage stops 96 pt above the bottom (the reply bar's place) with 24 pt
/// bottom corners; three-pt progress bars, the author header with Pause / More options / Close, and the story itself.
/// A tap on the left third goes back, the right two thirds forward; a long press holds; a swipe down closes. Below the
/// stage, the reply bar (MSGR-23.6-IOS, `StoryReplyBar`). The whole screen is the sensitive `.storyViewer` screen.
public struct StoryViewerView: View {
    private let model: StoryViewerModel
    private let accessory: AnyView?
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var pendingLink: URL?

    public init(model: StoryViewerModel, accessory: AnyView? = nil) {
        self.model = model
        self.accessory = accessory
    }

    public var body: some View {
        content
            .msgrSensitiveScreen(.storyViewer)
            // The environment above darkens only SwiftUI's content; the status bar over the black stage takes its
            // style from the presentation's trait collection, which this sets dark in either system appearance.
            .preferredColorScheme(.dark)
            // Above the reply bar's area (MSGR-23.6-IOS), so a UI-test probe never covers the field or the buttons.
            .overlay(alignment: .bottomLeading) { accessory?.padding(.bottom, StoryViewerStyle.replyBarGap) }
            .confirmationDialog(
                pendingLink.map(StoryViewerPresenter.openPrompt(for:)) ?? "",
                isPresented: Binding(
                    get: { pendingLink != nil },
                    set: { shown in
                        if !shown {
                            pendingLink = nil
                            model.setConfirmingLink(false)
                        }
                    }
                ),
                titleVisibility: .visible,
                presenting: pendingLink
            ) { prompted in
                // The dismissal may clear `pendingLink` before this action runs, so the prompted URL travels with it.
                Button(StoryViewerPresenter.openLink) {
                    pendingLink = nil
                    model.openLink(prompted)
                }
                .accessibilityIdentifier("msgr-alert-open-story-link")
                Button(StoryViewerPresenter.cancel, role: .cancel) {
                    pendingLink = nil
                    model.setConfirmingLink(false)
                }
                .accessibilityIdentifier("msgr-alert-cancel")
            }
            .onChange(of: systemReduceMotion, initial: true) { _, system in
                model.reducesMotion = StoryViewerMotion.isReduced(system: system)
            }
            .task(id: model.id) {
                model.start()
                while !Task.isCancelled {
                    model.tick()
                    try? await Task.sleep(for: model.tickInterval)
                }
            }
    }

    private var content: some View {
        ZStack(alignment: .top) {
            StoryViewerStyle.stage.ignoresSafeArea()
            ZStack(alignment: .top) {
                StoryViewerStyle.background(model.current.flatMap {
                    model.kind(of: $0) == .text ? $0.background : nil
                })
                StoryViewerGestures(model: model)
                    .padding(.top, StoryViewerStyle.tapZoneTop)
                // Above the touch layer so the link chip takes its own taps; the rest of the stage lets them through.
                StoryViewerStage(model: model) { url in
                    model.setConfirmingLink(true)
                    pendingLink = url
                }
                VStack(spacing: 0) {
                    StoryProgressBars(model: model)
                        .padding(.top, StoryViewerStyle.barsTop)
                    StoryViewerHeader(model: model)
                }
            }
            .clipShape(UnevenRoundedRectangle(
                bottomLeadingRadius: StoryViewerStyle.stageBottomRadius,
                bottomTrailingRadius: StoryViewerStyle.stageBottomRadius
            ))
            .padding(.bottom, StoryViewerStyle.replyBarGap)
            .ignoresSafeArea(edges: .top)
            // MSGR-23.6-IOS: the reply bar in the reserved area, measured from the bottom safe-area edge like the
            // stage's 96 pt reserve above it, so the artboard's 18 pt gap holds and the bar stays clear of the home
            // indicator; the keyboard still lifts it.
            // MSGR-23.17-IOS: your own stories have no one to reply to.
            if !model.isOwn {
                StoryReplyBar(model: model)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .foregroundStyle(StoryViewerStyle.chrome)
        .environment(\.colorScheme, .dark)
    }
}

/// One 3 pt bar per unexpired story of the row, hidden from VoiceOver: the stage's label and the Previous / Next
/// actions carry the position instead.
struct StoryProgressBars: View {
    let model: StoryViewerModel

    /// Drawn as one canvas: shapes laid out as views surfaced as accessibility elements even when hidden.
    var body: some View {
        let count = model.items.count
        let current = model.index
        let fill = model.displayedProgress
        Canvas { context, size in
            for (index, bar) in Self.bars(count: count, width: size.width).enumerated() {
                let rect = CGRect(x: bar.minX, y: 0, width: bar.width, height: size.height)
                let shape = Path(roundedRect: rect, cornerRadius: StoryViewerStyle.barRadius)
                let color = index < current ? StoryViewerStyle.watched : StoryViewerStyle.upcoming
                context.fill(shape, with: .color(color))
                if index == current {
                    var filled = context
                    filled.clip(to: shape)
                    filled.fill(
                        Path(CGRect(x: rect.minX, y: 0, width: rect.width * fill, height: size.height)),
                        with: .color(StoryViewerStyle.fill)
                    )
                }
            }
        }
        .frame(height: StoryViewerStyle.barHeight)
        .padding(.horizontal, StoryViewerStyle.barInset)
        .accessibilityHidden(true)
    }

    /// Each bar's x and width: `count` equal bars `barGap` apart across `width`.
    static func bars(count: Int, width: CGFloat) -> [(minX: CGFloat, width: CGFloat)] {
        guard count > 0 else { return [] }
        let gap = min(StoryViewerStyle.barGap, width / (2 * CGFloat(count)))
        let each = max(0, (width - gap * CGFloat(count - 1)) / CGFloat(count))
        return (0 ..< count).map { (CGFloat($0) * (each + gap), each) }
    }
}

/// The author avatar, name, `<age> · <i> of <n>` and the 44 pt Pause / More options / Close buttons.
struct StoryViewerHeader: View {
    let model: StoryViewerModel

    var body: some View {
        HStack(spacing: StoryViewerStyle.headerGap) {
            if let row = model.row {
                Self.avatarTile(for: row)
                VStack(alignment: .leading, spacing: 0) {
                    Text(row.name).font(StoryViewerStyle.nameFont)
                        .accessibilityIdentifier("story-viewer-name")
                    Text(model.subtitle).font(StoryViewerStyle.subtitleFont)
                        .opacity(StoryViewerStyle.subtitleOpacity)
                        .accessibilityIdentifier("story-viewer-subtitle")
                }
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            button(
                StoryViewerPresenter.pauseLabel(isPaused: model.isPaused),
                symbol: model.isPaused ? "play.fill" : "pause.fill", size: StoryViewerStyle.iconSize,
                id: "story-viewer-pause"
            ) { model.togglePause() }
            // MSGR-23.17-IOS: your own stories have no chat to go to.
            if !model.isOwn {
                MsgrPressMenu {
                    Button(StoryViewerPresenter.goToChat) { model.goToChat() }
                        .accessibilityIdentifier("story-viewer-go-to-chat")
                } label: {
                    icon("ellipsis", size: StoryViewerStyle.iconSize)
                }
                .accessibilityLabel(StoryViewerPresenter.moreOptions)
                .accessibilityIdentifier("story-viewer-more")
            }
            button(
                StoryViewerPresenter.close, symbol: "xmark", size: StoryViewerStyle.closeIconSize,
                id: "story-viewer-close"
            ) { model.dismiss() }
        }
        .padding(.leading, StoryViewerStyle.headerLeading)
        .padding(.trailing, StoryViewerStyle.headerTrailing)
        .frame(height: StoryViewerStyle.headerHeight)
        .padding(.top, StoryViewerStyle.headerTop - StoryViewerStyle.barsTop - StoryViewerStyle.barHeight)
    }

    /// MSGR-23.24-IOS: the author's tile — the row's profile picture (`Row.picture`, the own row's) cropped to fill the
    /// 36 pt rounded square, or, with none or bytes that do not decode, the initials on the row's tint. The shared
    /// `MsgrAvatarView` draws it (`story-viewer-avatar-image` / `-initials`); hidden from VoiceOver as before.
    static func avatarTile(for row: StoryViewerModel.Row) -> MsgrAvatarView<some View> {
        let tint = StoryViewerStyle.tint(row.tintIndex)
        return MsgrAvatarView(
            picture: row.picture,
            size: StoryViewerStyle.avatarSize,
            cornerRadius: StoryViewerStyle.avatarRadius,
            identifierPrefix: "story-viewer",
            pictureLabel: StoryViewerPresenter.avatarPictureLabel(name: row.name),
            placeholderLabel: StoryViewerPresenter.avatarPlaceholderLabel(name: row.name),
            accessibilityHidden: true,
            // MSGR-33.7-IOS: the poster's stored flag, carried from the Stories row (false for groups and the own row).
            screenshotsAllowed: row.screenshotsAllowed
        ) {
            Text(row.initials)
                .font(StoryViewerStyle.avatarFont)
                .foregroundStyle(tint.foreground)
                .frame(width: StoryViewerStyle.avatarSize, height: StoryViewerStyle.avatarSize)
                .background(tint.background, in: RoundedRectangle(cornerRadius: StoryViewerStyle.avatarRadius))
        }
    }

    private func button(
        _ label: String, symbol: String, size: CGFloat, id: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            icon(symbol, size: size)
        }
        .buttonStyle(MsgrPressStyle())
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func icon(_ symbol: String, size: CGFloat) -> some View {
        Image(systemName: symbol).resizable().scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(StoryViewerStyle.chrome)
            .frame(width: StoryViewerStyle.buttonSize, height: StoryViewerStyle.buttonSize)
            .contentShape(Rectangle())
    }
}

/// The stage's touch layer below the header: a tap on the left third goes back and the right two thirds forward, a
/// press holds the story until it is released, and a downward swipe closes the viewer. Hidden from VoiceOver, which
/// uses the stage's Previous story / Next story actions instead.
struct StoryViewerGestures: View {
    let model: StoryViewerModel
    @State private var pressedAt: Date?

    /// A press shorter than this, that barely moved, is a tap.
    static let tapDuration: TimeInterval = 0.35
    static let tapSlop: CGFloat = 12
    static let dismissDistance: CGFloat = 80

    var body: some View {
        GeometryReader { proxy in
            Color.clear
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { _ in
                    guard pressedAt == nil else { return }
                    pressedAt = Date()
                    model.setHeld(true)
                }.onEnded { value in
                    let held = pressedAt.map { Date().timeIntervalSince($0) } ?? 0
                    pressedAt = nil
                    model.setHeld(false)
                    switch Self.action(
                        translation: value.translation, location: value.location, width: proxy.size.width, held: held
                    ) {
                    case .previous: model.previous()
                    case .next: model.next()
                    case .dismiss: model.dismiss()
                    case .none: break
                    }
                })
        }
        .accessibilityHidden(true)
    }

    enum Action: Equatable {
        case previous
        case next
        case dismiss
        case none
    }

    /// What a finished touch means: a swipe down closes, a short still touch is a tap by thirds, anything else (a
    /// long press, a sideways drag) only held the story.
    static func action(translation: CGSize, location: CGPoint, width: CGFloat, held: TimeInterval) -> Action {
        if translation.height > dismissDistance, translation.height > abs(translation.width) {
            return .dismiss
        }
        guard held < tapDuration, abs(translation.width) < tapSlop, abs(translation.height) < tapSlop else {
            return .none
        }
        return location.x < width * StoryViewerStyle.previousZoneFraction ? .previous : .next
    }
}
