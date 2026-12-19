import MsgrCore
import MsgrDesign
import SwiftUI

/// One protected phone card. The container preserves two separate accessibility actions and only sanitized copy.
struct InAppBannerView: View {
    let model: InAppBannerModel
    var onLayout: (@MainActor ([String: CGRect]) -> Void)?
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @GestureState private var touching = false
    @State private var dragged = false
    @State private var touchStarted: Date?
    @State private var contactActive = false
    @State private var entered = false
    private typealias Style = InAppBannerStyle
    private typealias Metric = InAppBannerStyle.Metric

    private var reduced: Bool {
        InAppBannerMotion.isReduced(system: systemReduceMotion)
    }

    var body: some View {
        if let banner = model.current {
            card(banner)
                .offset(y: entered || reduced ? 0 : Metric.entryOffset)
                .opacity(entered || reduced ? 1 : 0)
                // The card is hosted in the secure bar's own hosting controller, which a `withAnimation` transaction
                // from this graph never reaches: the entry is animated here, inside the hosted content.
                .animation(reduced ? nil : Style.entry, value: entered)
                // Started from the hosted content's own appearance, so it has drawn the card at its entry offset
                // before `entered` changes; an outer onAppear could run before that first hosted render.
                .onAppear {
                    #if DEBUG
                        if UITestInAppBanner.isRequested {
                            UITestInAppBanner.shared.beginEntry()
                        }
                    #endif
                    entered = true
                }
                // Inside the secure bar's hosted content, beside Open and Dismiss: attached outside it, the
                // zero-distance drag became a UIKit recognizer over that hosting view and cancelled their taps.
                .simultaneousGesture(touch)
                .msgrSensitiveBar()
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("in-app-banner")
                .onChange(of: touching) { _, held in
                    model.setHeld(held)
                    if !held {
                        contactActive = false
                    }
                }
                .onDisappear {
                    model.setHeld(false)
                    entered = false
                    touchStarted = nil
                    dragged = false
                    contactActive = false
                }
                .onChange(of: model.current?.messageID, initial: true) { _, _ in
                    if let current = model.current {
                        #if DEBUG
                            if UITestInAppBanner.isRequested {
                                UITestInAppBanner.shared.recordAnnouncement(current.announcement)
                            }
                        #endif
                        AccessibilityNotification.Announcement(InAppBannerPresenter.speech(current)).post()
                    }
                }
        }
    }

    private func card(_ banner: InAppBannerPresentation) -> some View {
        Button {
            let wasHeld = touchStarted.map { Date().timeIntervalSince($0) >= Metric.holdSeconds } ?? false
            guard !dragged, !wasHeld else {
                dragged = false
                touchStarted = nil
                return
            }
            model.open()
        } label: { openContent(banner) }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            // On the Button itself: a wrapper element around it is replaced by the Button's own merged node, which
            // then exposes the children's text and identifiers instead of this label, value and identifier.
            .accessibilityLabel(banner.openLabel)
            .accessibilityValue(banner.body)
            .accessibilityIdentifier("in-app-banner-open")
            .inAppBannerFrame("open")
            .overlay(alignment: .topTrailing) { dismissButton }
            .overlay(alignment: .bottom) {
                Capsule().fill(Style.handle).frame(width: Metric.handleWidth, height: Metric.handleHeight)
                    .inAppBannerFrame("handle")
                    .padding(.bottom, Metric.handleBottom).accessibilityHidden(true).allowsHitTesting(false)
            }
            .overlay {
                MsgrColor.transparent
                    .overlay(alignment: .bottomLeading) { timerLine.padding(.bottom, Metric.border) }
                    .clipShape(RoundedRectangle(cornerRadius: Metric.corner))
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: Metric.corner).strokeBorder(Style.border, lineWidth: Metric.border)
            }
            // One shadow, cast by the opaque card shape behind everything: per-layer shadows would shade the surface
            // under the timer line, and a compositingGroup re-rasterized the whole card offscreen on every frame,
            // which dropped the entry's first animated frame.
            .background {
                RoundedRectangle(cornerRadius: Metric.corner).fill(Style.surface)
                    .shadow(color: Style.shadow, radius: Metric.shadowRadius, y: Metric.shadowY)
            }
            .inAppBannerFrame("card")
            .onPreferenceChange(InAppBannerLayoutKey.self) { frames in
                onLayout?(frames)
                #if DEBUG
                    if UITestInAppBanner.isRequested {
                        UITestInAppBanner.shared.recordGeometry(frames)
                    }
                #endif
            }
            .background {
                #if DEBUG && canImport(UIKit)
                    if UITestInAppBanner.isRequested {
                        InAppBannerFrameProbe(messageID: banner.messageID, held: model.isHeld)
                    }
                #endif
            }
    }

    private func openContent(_ banner: InAppBannerPresentation) -> some View {
        HStack(alignment: .top, spacing: Metric.gap) {
            // MSGR-11.277-IOS: hidden whole (the dot included): the Open button's label names the flag.
            avatar(banner).accessibilityHidden(true).inAppBannerFrame("avatar")
            VStack(alignment: .leading, spacing: Metric.textGap) {
                HStack(alignment: .firstTextBaseline, spacing: Metric.titleGap) {
                    Text(banner.title).font(Style.titleFont).foregroundStyle(Style.text)
                        .lineLimit(1).truncationMode(.tail)
                        .inAppBannerFrame("title")
                    Text("now").font(Style.timeFont).foregroundStyle(Style.muted).fixedSize()
                        .inAppBannerFrame("time")
                }
                Text(banner.body).font(Style.bodyFont).foregroundStyle(Style.muted)
                    .lineSpacing(Metric.bodyLineSpacing).lineLimit(Metric.bodyLines)
                    .multilineTextAlignment(.leading)
                    .inAppBannerFrame("body")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, Metric.padding)
        .padding(.trailing, Metric.trailingPadding)
        .padding(.top, Metric.padding)
        .padding(.bottom, Metric.bottomPadding)
        .frame(maxWidth: .infinity, minHeight: Style.target, alignment: .leading)
        .msgrPressFill(Style.surface, in: RoundedRectangle(cornerRadius: Metric.corner))
        .contentShape(Rectangle())
    }

    @ViewBuilder private var timerLine: some View {
        if !reduced {
            InAppBannerTimerLine(model: model)
                .frame(height: Metric.timerHeight).accessibilityHidden(true).allowsHitTesting(false)
        }
    }

    private var dismissButton: some View {
        Button { model.dismiss() } label: {
            Image(systemName: "xmark")
                .font(Style.glyphFont)
                .frame(width: Metric.closeGlyph, height: Metric.closeGlyph)
                .frame(width: Metric.closeArtwork, height: Metric.closeArtwork)
                .inAppBannerFrame("close-artwork")
                .frame(width: Style.target, height: Style.target)
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle()).foregroundStyle(Style.muted)
        .inAppBannerFrame("dismiss")
        .padding(Metric.closeInset)
        .accessibilityLabel("Dismiss").accessibilityIdentifier("in-app-banner-dismiss")
    }

    private func avatar(_ banner: InAppBannerPresentation) -> some View {
        let tint = Style.tint(banner.conversationID)
        return MsgrAvatarView(
            picture: banner.avatar, size: Metric.avatar, cornerRadius: Metric.avatarCorner,
            identifierPrefix: "in-app-banner", pictureLabel: "", placeholderLabel: "", accessibilityHidden: true,
            // MSGR-11.277-IOS: the sender's stored flag, never a group's; the Open button's label names it.
            screenshotsAllowed: banner.screenshotsAllowed, screenshotDotAccessibilityHidden: true
        ) {
            Text(AvatarMonogram.initials(for: banner.title)).font(Style.avatarFont).foregroundStyle(tint.foreground)
                .lineLimit(1).minimumScaleFactor(Metric.avatarInitialsMinScale)
                .frame(width: Metric.avatar, height: Metric.avatar)
                .background(tint.background, in: RoundedRectangle(cornerRadius: Metric.avatarCorner))
        }
    }

    private var touch: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($touching) { _, state, _ in state = true }
            .onChanged { value in
                // One clock for the whole hold check: Open compares against `Date()`, and the gesture's event
                // `value.time` is on another base, which made every tap read as a held contact and never open.
                let now = Date()
                if !contactActive {
                    touchStarted = now
                    dragged = false
                    contactActive = true
                }
                // Movement or a held contact must never become an accidental Open on release.
                let moved = abs(value.translation.height) > Metric.swipeDistance
                let held = now.timeIntervalSince(touchStarted ?? now) >= Metric.holdSeconds
                if moved || held {
                    dragged = true
                }
                model.setHeld(true)
                #if DEBUG
                    if UITestInAppBanner.isRequested {
                        UITestInAppBanner.shared.heldTouchBegan()
                    }
                #endif
            }
            .onEnded { value in
                let now = Date()
                if now.timeIntervalSince(touchStarted ?? now) >= Metric.holdSeconds {
                    dragged = true
                }
                contactActive = false
                if value.translation.height < -Metric.swipeDistance {
                    model.dismiss()
                }
                model.setHeld(false)
            }
    }
}

/// The banner's draining line, redrawn each frame from the main actor. Never a `TimelineView`: the card lives in the
/// secure bar host, where SwiftUI evaluates a timeline's content on its async render thread. A main-actor content
/// closure trapped there (the second-banner crash, iOS 27.3), and a `@Sendable` one was never composited into the
/// secure canvas (the line froze). A plain state tick keeps every read and redraw on the main actor; it pauses while
/// the banner is held, and `model.progress` (the injectable clock) decides the width.
private struct InAppBannerTimerLine: View {
    let model: InAppBannerModel
    @State private var frame: UInt64 = 0
    private typealias Style = InAppBannerStyle
    private typealias Metric = InAppBannerStyle.Metric

    var body: some View {
        let progress = withFrame(model.progress)
        GeometryReader { geometry in
            Rectangle().fill(Style.accent)
                .frame(width: geometry.size.width * progress, height: Metric.timerHeight)
                .modifier(InAppBannerTimerProbe())
        }
        .task(id: model.isHeld) {
            guard !model.isHeld else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Metric.frameInterval))
                frame &+= 1
            }
        }
    }

    /// Reads `frame` so each tick re-runs the body.
    private func withFrame(_ progress: Double) -> Double {
        _ = frame
        return progress
    }
}

/// The per-frame timer width is published only for the DEBUG geometry proof: tagged in production, the 60 fps line
/// would republish the card's layout preference on every frame of the banner's life.
private struct InAppBannerTimerProbe: ViewModifier {
    func body(content: Content) -> some View {
        #if DEBUG
            if UITestInAppBanner.isRequested {
                content.inAppBannerFrame("timer")
            } else {
                content
            }
        #else
            content
        #endif
    }
}
