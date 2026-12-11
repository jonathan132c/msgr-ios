import MsgrCore
import MsgrDesign
import SwiftUI

/// MSGR-32.9-IOS: a regular-width bar control's fill — the shared accent fade while toggled (muted, camera off,
/// Accept), the shared neutral fade (flat `surface2` while disabled) otherwise. Comparable, so `CallStyleTests` pins
/// both branches.
public enum CallRegularControlFill: ShapeStyle, Hashable, Sendable {
    case toggled(MsgrAccentFade)
    case rest(MsgrNeutralFill)

    public func resolve(in environment: EnvironmentValues) -> LinearGradient {
        switch self {
        case let .toggled(fade): fade.resolve(in: environment)
        case let .rest(fill): fill.resolve(in: environment)
        }
    }
}

/// Every visual value the call screen draws with (design/msgr/Call.dc.html's audio state, MSGR-8.3-IOS), mapped to
/// MsgrDesign tokens only — no literal color or size is spelled here, so a design-system swap is a change to this file
/// or to Tokens.swift / CallMetrics.swift. `CallStyleTests` pins the values the artboard names.
public enum CallStyle {
    // MARK: Screen

    public static let screenBackground = MsgrColor.callBackground
    public static let screenInset = MsgrMetric.callScreenInset
    public static let screenBottomInset = MsgrMetric.callScreenBottomInset
    public static let screenGap = MsgrMetric.callScreenGap
    public static let minHitTarget = MsgrMetric.minHitTarget

    // MARK: Header

    public static let headerHeight = MsgrMetric.callHeaderHeight
    public static let headerGap = MsgrMetric.callHeaderGap
    public static let headerForeground = MsgrColor.text
    public static let titleSize = MsgrMetric.callTitleSize
    /// MSGR-8.6-IOS: the artboard's Minimize call control (`width: 44px; height: 44px`, a 22 px chevron-down drawn in
    /// the header's `currentColor`).
    public static let minimizeSize = MsgrMetric.minHitTarget
    public static let minimizeIconSize = MsgrMetric.iconSize
    public static let minimizeForeground = MsgrColor.text
    /// The lock + "Encrypted · relayed" line (the flat accent).
    public static let status = MsgrColor.accent
    public static let statusSize = MsgrMetric.captionSize
    public static let statusGap = MsgrMetric.callStatusGap
    public static let statusIconSize = MsgrMetric.callStatusIconSize
    /// The call state under the status ("Calling…", the duration).
    public static let stateText = MsgrColor.muted

    // MARK: Tiles

    public static let tileGap = MsgrMetric.callTileGap
    public static let tileCornerRadius = MsgrMetric.callTileCornerRadius
    public static let initialsSize = MsgrMetric.callTileInitialsSize
    /// This device's own tile ("You" over `surface2`, the artboard's self tile).
    public static let selfTileFill = MsgrColor.surface2
    public static let selfTileForeground = MsgrColor.text
    public static let captionFill = MsgrColor.callCaption
    public static let captionForeground = MsgrColor.text
    public static let captionSize = MsgrMetric.captionSize
    public static let captionInset = MsgrMetric.callCaptionInset
    public static let captionHeight = MsgrMetric.callCaptionHeight
    public static let captionPadding = MsgrMetric.callCaptionPadding
    public static let captionCornerRadius = MsgrMetric.callCaptionCornerRadius
    /// MSGR-11.42-IOS: the initials shrink (never wrap or spill) to fit a tile — the fixed self-view at large
    /// Dynamic Type sizes.
    public static let initialsMinScale = MsgrMetric.callTileInitialsMinScale

    /// How a tile's caption chip sits and fits (MSGR-11.42-IOS).
    public struct CaptionLayout: Equatable, Sendable {
        /// Inset of the chip from the tile's edges.
        public let inset: CGFloat
        /// Horizontal padding inside the chip.
        public let padding: CGFloat
        /// The smallest the caption text may shrink to fit (1: never).
        public let minScale: CGFloat
        /// The largest the caption may grow with Dynamic Type, in points (nil: without bound).
        public let maxSize: CGFloat?

        public init(inset: CGFloat, padding: CGFloat, minScale: CGFloat, maxSize: CGFloat? = nil) {
            self.inset = inset
            self.padding = padding
            self.minScale = minScale
            self.maxSize = maxSize
        }

        /// The caption's point size at a Dynamic Type `scale` (1: the default text size), capped at `maxSize`.
        public func captionSize(atScale scale: CGFloat) -> CGFloat {
            let scaled = CallStyle.captionSize * scale
            return maxSize.map { min(scaled, $0) } ?? scaled
        }

        /// Whether the caption may shrink (and tighten its letter spacing) to fit.
        public var shrinks: Bool {
            minScale < 1
        }

        /// The widest the caption's text may be drawn in a tile `tileWidth` wide, before shrinking.
        public func textWidth(inTileWidth tileWidth: CGFloat) -> CGFloat {
            tileWidth - 2 * inset - 2 * padding
        }
    }

    /// The artboard's tile caption.
    public static let tileCaption = CaptionLayout(
        inset: captionInset,
        padding: captionPadding,
        minScale: MsgrMetric.callCaptionMinScale
    )
    /// The narrow self-view's caption: closer to the edge, less padding, growing with Dynamic Type only up to
    /// `callSelfViewCaptionMaxSize` and allowed to shrink, so "Camera off · muted" fits whole at every text size.
    public static let selfViewCaption = CaptionLayout(
        inset: MsgrMetric.callSelfViewCaptionInset,
        padding: MsgrMetric.callSelfViewCaptionPadding,
        minScale: MsgrMetric.callSelfViewCaptionMinScale,
        maxSize: MsgrMetric.callSelfViewCaptionMaxSize
    )

    /// MSGR-8.4-IOS: a video call's small draggable self-view over the remote tile.
    public static let selfViewWidth = MsgrMetric.callSelfViewWidth
    public static let selfViewHeight = MsgrMetric.callSelfViewHeight
    public static let selfViewInset = MsgrMetric.callSelfViewInset
    /// The self-view's 2 pt outline in the artboard's speaking-tile accent (a 2 px flat-accent border), drawn only
    /// while the camera is on.
    public static let selfViewBorderWidth = MsgrMetric.hairline * 2
    public static let selfViewBorder = MsgrColor.accent

    /// The peer tile's tint: the same stable avatar tint the chat list draws for the conversation.
    public static func peerTint(index: Int) -> MsgrAvatarTint {
        let tints = MsgrColor.avatarTints
        return tints[((index % tints.count) + tints.count) % tints.count]
    }

    // MARK: Control bar

    public static let barFill = MsgrColor.surface
    public static let barPadding = MsgrMetric.callBarPadding
    public static let barCornerRadius = MsgrMetric.callBarCornerRadius
    public static let controlSize = MsgrMetric.callControlSize
    public static let controlCornerRadius = MsgrMetric.callControlCornerRadius
    /// MSGR-27.12-IOS: an inactive control (Mute, Speaker, Camera, Flip) on the shared neutral fade; a disabled one
    /// stays flat `surface2`.
    public static let controlFill = MsgrNeutralFill(disabled: MsgrColor.surface2)
    public static let controlForeground = MsgrColor.text
    /// Mute while muted, and Accept: `onAccent` on the shared accent fade (MSGR-27.7-IOS).
    public static let activeControlFill = MsgrColor.accentFade
    public static let activeControlForeground = MsgrColor.onAccent
    public static let iconSize = MsgrMetric.iconSize
    /// The End / Decline button: `onWarn` (white) on the shared warn fade (MSGR-27.8-IOS).
    public static let endFill = MsgrColor.warnFade
    public static let endForeground = MsgrColor.onWarn
    public static let endPadding = MsgrMetric.callEndPadding

    // MARK: Active-call banner (MSGR-8.6-IOS)

    /// The accent bar a minimized call leaves over the tabs. No artboard draws it (Call.dc.html shows only the Minimize
    /// control), so it is built from the palette's accent — the shared accent fade since MSGR-27.7-IOS — with
    /// `onAccent` content, at least `minHitTarget` tall.
    public static let bannerFill = MsgrColor.accentFade
    public static let bannerForeground = MsgrColor.onAccent
    public static let bannerHeight = MsgrMetric.minHitTarget
    public static let bannerInset = MsgrMetric.screenPadding
    public static let bannerGap = MsgrMetric.callHeaderGap
    public static let bannerIconSize = MsgrMetric.smallIconSize

    // MARK: Type

    /// The banner's peer name (Hanken 600, 15 pt) and its state / duration (Hanken 400, 15 pt).
    static var bannerNameFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.bodySize)
    }

    static var bannerStateFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.bodySize)
    }

    /// The peer name (Bricolage 700, 20 pt).
    static var titleFont: Font {
        MsgrFont.scaled(MsgrFont.displayBold, size: titleSize)
    }

    /// The status and state lines (Hanken 400, 13 pt).
    static var statusFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: statusSize)
    }

    /// A tile's initials (Bricolage 700, 34 pt).
    static var initialsFont: Font {
        MsgrFont.scaled(MsgrFont.displayBold, size: initialsSize)
    }

    /// A tile's caption chip (Hanken 400, 13 pt), never above `layout.maxSize`.
    static func captionFont(_ layout: CaptionLayout) -> Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: captionSize, maximumSize: layout.maxSize)
    }

    /// The End button's label (Hanken 600, 15 pt).
    static var endFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.bodySize)
    }

    // MARK: Regular width (MSGR-32.9-IOS)

    /// The regular-width call screen (design/msgr/iPadCall.dc.html): the same call over a header, two equal tiles and a
    /// floating control bar. Maps only to tokens; the compact values above stay as they are.
    public enum Regular {
        // Screen
        public static let screenBackground = MsgrColor.callBackground
        public static let screenTop = MsgrMetric.callRegularScreenTop
        public static let screenSide = MsgrMetric.callRegularScreenSide
        public static let screenBottom = MsgrMetric.callRegularScreenBottom
        public static let screenGap = MsgrMetric.callRegularScreenGap

        // Header
        public static let headerHeight = MsgrMetric.callRegularHeaderHeight
        public static let headerGap = MsgrMetric.callRegularHeaderGap
        public static let backSize = MsgrMetric.callRegularBackSize
        public static let backCornerRadius = MsgrMetric.callRegularBackCornerRadius
        public static let backIconSize = MsgrMetric.callRegularBackIconSize
        public static let backFill = MsgrNeutralFill(disabled: MsgrColor.surface2)
        public static let backForeground = MsgrColor.text
        public static let titleSize = MsgrMetric.callRegularTitleSize
        public static let titleGap = MsgrMetric.callRegularTitleGap
        public static let titleForeground = MsgrColor.text
        public static let statusSize = MsgrMetric.callRegularStatusSize
        public static let statusGap = MsgrMetric.callRegularStatusGap
        public static let statusForeground = MsgrColor.muted
        public static let lockSize = MsgrMetric.callRegularLockSize

        // Tiles
        public static let tileGap = MsgrMetric.callRegularTileGap
        public static let tileCornerRadius = MsgrMetric.callRegularTileCornerRadius
        public static let initialsBoxSize = MsgrMetric.callRegularInitialsBoxSize
        public static let initialsBoxCornerRadius = MsgrMetric.callRegularInitialsBoxCornerRadius
        public static let initialsBoxFill = MsgrColor.background
        public static let initialsSize = MsgrMetric.callRegularInitialsSize
        public static let selfTileFill = MsgrColor.surface
        public static let selfTileForeground = MsgrColor.text
        public static let captionInset = MsgrMetric.callRegularCaptionInset
        public static let captionHeight = MsgrMetric.callRegularCaptionHeight
        public static let captionPadding = MsgrMetric.callRegularCaptionPadding
        public static let captionCornerRadius = MsgrMetric.callRegularCaptionCornerRadius
        public static let captionGap = MsgrMetric.callRegularCaptionGap
        public static let captionIconSize = MsgrMetric.callRegularCaptionIconSize
        public static let captionFill = MsgrColor.background
        public static let captionForeground = MsgrColor.text
        public static let captionSize = MsgrMetric.callRegularStatusSize

        // Control bar
        public static let barFill = MsgrColor.surface
        public static let barBorder = MsgrColor.border
        public static let barBorderWidth = MsgrMetric.callRegularBarBorderWidth
        public static let barPadding = MsgrMetric.callRegularBarPadding
        public static let barGap = MsgrMetric.callRegularBarGap
        public static let barCornerRadius = MsgrMetric.callRegularBarCornerRadius
        public static let controlSize = MsgrMetric.callRegularControlSize
        public static let controlCornerRadius = MsgrMetric.callRegularControlCornerRadius
        public static let controlIconSize = MsgrMetric.callRegularControlIconSize
        public static let toggledForeground = MsgrColor.onAccent
        public static let restForeground = MsgrColor.text
        public static let dividerColor = MsgrColor.border
        public static let dividerWidth = MsgrMetric.callRegularDividerWidth
        public static let dividerHeight = MsgrMetric.callRegularDividerHeight
        public static let dividerMargin = MsgrMetric.callRegularDividerMargin
        public static let leaveWidth = MsgrMetric.callRegularLeaveWidth
        public static let leaveHeight = MsgrMetric.callRegularLeaveHeight
        public static let leaveIconSize = MsgrMetric.callRegularLeaveIconSize
        public static let leaveFill = MsgrColor.warnFade
        public static let leaveForeground = MsgrColor.onWarn

        public static func controlFill(toggled: Bool) -> CallRegularControlFill {
            toggled
                ? .toggled(MsgrColor.accentFade)
                : .rest(MsgrNeutralFill(disabled: MsgrColor.surface2))
        }

        public static func controlForeground(toggled: Bool) -> Color {
            toggled ? toggledForeground : restForeground
        }

        /// Type
        static var titleFont: Font {
            MsgrFont.scaled(MsgrFont.displayBold, size: titleSize)
        }

        static var statusFont: Font {
            MsgrFont.scaled(MsgrFont.bodyRegular, size: statusSize)
        }

        static var durationFont: Font {
            MsgrFont.scaled(MsgrFont.monoMedium, size: statusSize)
        }

        /// The face the header status sets the call's state in: only the running duration is mono (MSGR-11.249-IOS);
        /// "Calling…", "Incoming … call", "Connecting…" and "Call ended" are prose in the body face.
        static func stateFont(for phase: CallPhase) -> Font {
            phase == .connected ? durationFont : statusFont
        }

        static var captionFont: Font {
            MsgrFont.scaled(MsgrFont.bodySemiBold, size: captionSize)
        }

        static var initialsFont: Font {
            MsgrFont.scaled(MsgrFont.bodySemiBold, size: initialsSize)
        }
    }
}
