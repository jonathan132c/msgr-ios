import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

/// The msgr palette; these hex values are the source of truth. Dark values come from the design/msgr/*.dc.html
/// artboards; MSGR-25.4-IOS light values keep ≥ 4.5:1 for text and controls on their drawn surfaces. Call and story
/// stages, scrims, shadows and wire-carried text-story colors are appearance-independent. MSGR-27.7-IOS: filled
/// surfaces use `accentFade`; text, icons, links, rings, the active tab, focus rings and ≤ 4 pt bars the flat `accent`.
public enum MsgrColor {
    public static let background = Color(lightHex: 0xF6F7F4, darkHex: 0x0F1315)
    public static let surface = Color(lightHex: 0xFFFFFF, darkHex: 0x171C1F)
    public static let surface2 = Color(lightHex: 0xEBEEE9, darkHex: 0x1F262A)
    public static let raised = Color(lightHex: 0xE9ECE6, darkHex: 0x1F262A) // DesignSystem.dc.html `--raised`
    public static let border = Color(lightHex: 0xD5DBD6, darkHex: 0x2A3338)
    public static let text = Color(lightHex: 0x0F1315, darkHex: 0xEEF1EC)
    public static let muted = Color(lightHex: 0x5C6767, darkHex: 0x9BA7A6)
    /// The flat accent (DesignSystem.dc.html `--accent`: dark `#7DBDF8`, light `#185A98`).
    public static let accent = Color(lightHex: 0x185A98, darkHex: 0x7DBDF8)
    /// The fade's start tone, top-leading (`--accent-1`: dark `#A3D1FA`, light `#8CC4F7`).
    public static let accent1 = Color(lightHex: 0x8CC4F7, darkHex: 0xA3D1FA)
    /// The fade's end tone, bottom-trailing (`--accent-2`: dark `#509BE6`, light `#4C99E6`).
    public static let accent2 = Color(lightHex: 0x4C99E6, darkHex: 0x509BE6)
    /// Selected rows and soft chips (`--accent-soft`: dark `#14263A`, light `#E1EFFC`).
    public static let accentSoft = Color(lightHex: 0xE1EFFC, darkHex: 0x14263A)
    /// Link hover (`--accent-hover`: dark `#C4E4FF`, light `#154F86`).
    public static let accentHover = Color(lightHex: 0x154F86, darkHex: 0xC4E4FF)
    /// Text and icons on the accent fade: dark navy in both themes (`--on-accent`: dark `#061A2E`, light `#04213D`).
    public static let onAccent = Color(lightHex: 0x04213D, darkHex: 0x061A2E)
    /// The neutral fade's tones (MSGR-27.12-IOS, DesignSystem.dc.html `--neutral-1/2`): roles in Tokens+Neutral.swift.
    public static let neutral1 = Color(lightHex: 0xFBFCF9, darkHex: 0x283036)
    public static let neutral2 = Color(lightHex: 0xE3E7DF, darkHex: 0x191F22)
    /// The warn family (MSGR-27.8-IOS, Main.dc.html `--warn*`): roles and `warnFade` in Tokens+Warn.swift.
    public static let warn = Color(lightHex: 0xC81E28, darkHex: 0xFF6B6B)
    public static let warn1 = Color(lightHex: 0xDE2D35, darkHex: 0xDE2D35)
    public static let warn2 = Color(lightHex: 0xB01820, darkHex: 0xB01820)
    public static let warnSoft = Color(lightHex: 0xFDE3E4, darkHex: 0x3A1A1C)
    public static let warnTint = Color(lightHex: 0xFDECEC, darkHex: 0x2A1517)
    /// Meta text on the fade, e.g. the sent bubble's status line (`--on-accent-muted`, `#0E2A47` in both themes).
    public static let onAccentMuted = Color(lightHex: 0x0E2A47, darkHex: 0x0E2A47)
    /// MSGR-27.1-IOS: the held fill of a ghost control in a sent bubble: light `raised`, dark the flat `accent` (dark
    /// `raised` under `onAccent` is ~1.15:1); `onAccent` / `onAccentMuted` stay ≥ 4.5:1, distinct from both fade ends.
    public static let accentPressFill = Color(lightHex: 0xE9ECE6, darkHex: 0x7DBDF8)
    /// The quoted-reply block inside an outgoing bubble (and its link-preview card): a white veil over the fade, 20 %
    /// light / 16 % dark. MSGR-27.7-IOS: the text on the fade is now dark navy, so the block LIGHTENS the fade (the
    /// former `onAccent` tint darkened it under white light-mode text); `onAccent` quote text and the `onAccentMuted`
    /// link-preview host keep at least 4.5:1 on it at both ends of the fade (TokensAppearanceTests).
    public static let quoteOnAccent = Color(
        light: Color(hex: 0xFFFFFF).opacity(0.2),
        dark: Color(hex: 0xFFFFFF).opacity(0.16)
    )
    /// Unplayed voice waveform bars (design/msgr/Conversation.dc.html, dark `#4A565B`), with `accent` for played bars.
    /// The MSGR-25.4-IOS light palette requires at least 4.5:1 contrast on `surface2`.
    public static let waveformRest = Color(lightHex: 0x5C6767, darkHex: 0x4A565B)
    /// No fill: an unselected Timer row and an empty radio (design/msgr/Timer.dc.html, `transparent`).
    public static let transparent = Color.clear
    /// The Timer screen's selected radio row fill (design/msgr/Timer.dc.html): `accentSoft` since MSGR-27.7-IOS.
    public static let timerSelectedFill = accentSoft
    /// Inactive timer, story, and member-selection rings (design/msgr/Timer.dc.html, dark `#4A565B`).
    /// The MSGR-25.4-IOS light palette requires at least 4.5:1 contrast on `surface` and `background`.
    public static let timerInactiveRing = Color(lightHex: 0x465152, darkHex: 0x4A565B)
    /// The call screen's backdrop (design/msgr/Call.dc.html, `#0A0D0E`), darker than `background`. Always dark: the
    /// call screen is a dark stage in both appearances.
    public static let callBackground = Color(hex: 0x0A0D0E)
    /// A call tile's caption chip ("Camera off", the peer name): `callBackground` at 70 % (Call.dc.html,
    /// `rgba(10,13,14,0.7)`). Always dark, like `callBackground`.
    public static let callCaption = Color(hex: 0x0A0D0E).opacity(0.7)
    /// Text and icons on `warnFade`: white in both themes (MSGR-27.8-IOS, Main.dc.html `--on-warn`).
    public static let onWarn = Color(lightHex: 0xFFFFFF, darkHex: 0xFFFFFF)
    /// Folder and banner handles on `surface` (design/msgr/Folders.dc.html, dark `#4A565B`).
    /// The MSGR-25.4-IOS light palette requires at least 4.5:1 contrast on `surface`.
    public static let reorderHandle = Color(lightHex: 0x5C6767, darkHex: 0x4A565B)
    /// The dimmed backdrop behind a bottom sheet: Delete folder's (design/msgr/Folders.dc.html, `rgba(5,7,8,0.7)`).
    public static let scrim = Color(hex: 0x050708).opacity(0.7)
    /// The lighter dim behind the folder chip's options menu (design/msgr/FolderMenu.dc.html, `rgba(5,7,8,0.6)`).
    public static let menuScrim = Color(hex: 0x050708).opacity(0.6)
    /// The menu card's drop shadow (FolderMenu.dc.html, `box-shadow: 0 16px 40px rgba(0,0,0,0.6)`).
    public static let menuShadow = Color(hex: 0x000000).opacity(0.6)
    /// The in-app banner card's drop shadow (InAppNotification.dc.html phone, `rgba(0,0,0,0.45)`).
    public static let inAppBannerShadow = Color(hex: 0x000000).opacity(0.45)
    /// The highlight ring around a folder chip while its menu is open: `accent` at 45 % (FolderMenu.dc.html, 4 pt).
    public static let chipRing = Color(
        light: Color(hex: 0x185A98).opacity(0.45),
        dark: Color(hex: 0x7DBDF8).opacity(0.45)
    )

    /// The chat list's avatar tint pairs (design/msgr/Main.dc.html, the conversation rows' 48 pt avatars), in the
    /// artboard's order: lime on moss, text on `surface2`, `warn` on rust, sky on navy, lilac on plum. A conversation
    /// picks one by a stable hash of its id, so the same chat keeps its tint across launches. MSGR-25.4-IOS: the light
    /// variants invert each pair (a pale fill under a deep foreground).
    public static let avatarTints: [MsgrAvatarTint] = [
        MsgrAvatarTint(background: Color(lightHex: 0xDDEBC8, darkHex: 0x2B3A1C), foreground: accent),
        MsgrAvatarTint(background: surface2, foreground: text),
        MsgrAvatarTint(background: Color(lightHex: 0xF6E2D3, darkHex: 0x3A2A1C), foreground: warn),
        MsgrAvatarTint(
            background: Color(lightHex: 0xD5E8F4, darkHex: 0x1C2F3A),
            foreground: Color(lightHex: 0x1F5F8B, darkHex: 0x9BD3F5)
        ),
        MsgrAvatarTint(
            background: Color(lightHex: 0xE9DCF5, darkHex: 0x2E1F3A),
            foreground: Color(lightHex: 0x6B3FA0, darkHex: 0xD8B4F5)
        ),
    ]

    /// The story viewer is always dark (design/msgr/StoryViewer.dc.html, `background: #000; color: #fff`).
    public static let storyStage = Color(hex: 0x000000)
    public static let storyChrome = Color(hex: 0xFFFFFF)
    /// Text-story backgrounds keyed by their wire id (MsgrCore `StoryRules.backgrounds`; StoryCompose.dc.html).
    public static let storyBackgrounds: [String: Color] = [
        "#3E6B14": Color(hex: 0x3E6B14), "#1F5F8B": Color(hex: 0x1F5F8B), "#6B3FA0": Color(hex: 0x6B3FA0),
        "#B4532A": Color(hex: 0xB4532A), "#1C2226": Color(hex: 0x1C2226), "#A8325E": Color(hex: 0xA8325E),
    ]
}

/// Font family names and the PostScript names of the bundled faces. The OFL files ship in the app target
/// (App/Fonts/, registered under UIAppFonts in project.yml) at exactly the weights the design uses
/// (design/msgr/Main.dc.html: Bricolage 500/700, Hanken 400/500/600, JetBrains Mono 500). Outside the app
/// bundle (macOS `swift test`, previews) the faces are absent and lookups fall back to the system face.
public enum MsgrFont {
    public static let display = "Bricolage Grotesque"
    public static let body = "Hanken Grotesk"
    public static let mono = "JetBrains Mono"

    public static let displayMedium = "BricolageGrotesque-Medium"
    public static let displayBold = "BricolageGrotesque-Bold"
    public static let bodyRegular = "HankenGrotesk-Regular"
    public static let bodyMedium = "HankenGrotesk-Medium"
    public static let bodySemiBold = "HankenGrotesk-SemiBold"
    public static let monoMedium = "JetBrainsMono-Medium"

    /// A font for `name` (a PostScript name above, or a family name) at the design's point `size`, scaled for
    /// the user's Dynamic Type setting through `UIFontMetrics` on iOS. Views using it should read
    /// `@Environment(\.dynamicTypeSize)` so they re-render when the setting changes.
    /// MSGR-11.42-IOS: `maximumSize` caps the Dynamic Type growth (in points) for text inside a fixed frame that
    /// cannot grow with it; nil scales without bound.
    public static func scaled(_ name: String, size: CGFloat, maximumSize: CGFloat? = nil) -> Font {
        #if canImport(UIKit)
            Font(scaledUIFont(name, size: size, maximumSize: maximumSize))
        #else
            Font.custom(name, size: size)
        #endif
    }

    #if canImport(UIKit)
        /// The UIKit face behind `scaled(_:size:)`: the named face when it is registered (else the system face),
        /// passed through `UIFontMetrics.default` so it tracks Dynamic Type, never above `maximumSize` when given.
        /// `traits` defaults to the current trait collection; tests pass an explicit content size category.
        public static func scaledUIFont(
            _ name: String,
            size: CGFloat,
            maximumSize: CGFloat? = nil,
            compatibleWith traits: UITraitCollection? = nil
        ) -> UIFont {
            let base = UIFont(name: name, size: size)
                ?? familyFont(name, size: size)
                ?? UIFont.systemFont(ofSize: size)
            guard let maximumSize else {
                return UIFontMetrics.default.scaledFont(for: base, compatibleWith: traits)
            }
            return UIFontMetrics.default.scaledFont(for: base, maximumPointSize: maximumSize, compatibleWith: traits)
        }

        private static func familyFont(_ family: String, size: CGFloat) -> UIFont? {
            let descriptor = UIFontDescriptor(fontAttributes: [.family: family])
            let font = UIFont(descriptor: descriptor, size: size)
            return font.familyName == family ? font : nil
        }
    #endif
}

/// Point sizes and layout metrics from the design (design/msgr/Main.dc.html), centralized here like the palette
/// so a screen never spells a magic number that a design-system token should own later.
public enum MsgrMetric {
    /// The screen title (`h1`, Bricolage 700).
    public static let titleSize: CGFloat = 32
    /// The bottom bar's tab labels (Hanken; 600 when selected).
    public static let tabLabelSize: CGFloat = 12
    /// Body copy.
    public static let bodySize: CGFloat = 15
    /// MSGR-5.22-IOS: a message containing one or two emoji uses twice the regular body size.
    public static let emojiMessageScale: CGFloat = 2
    /// The minimum height and width of anything tappable.
    public static let minHitTarget: CGFloat = 44
    /// Horizontal inset of screen content.
    public static let screenPadding: CGFloat = 20
    /// Height of the title row.
    public static let headerHeight: CGFloat = 48

    // MARK: Chat list (design/msgr/Main.dc.html)

    /// Height of a conversation row.
    public static let rowHeight: CGFloat = 68
    /// Side of a conversation row's avatar.
    public static let avatarSize: CGFloat = 48
    /// The avatar's corner radius: half its side, a circle (the ticket's "48 pt circular initials avatar").
    public static let avatarCornerRadius: CGFloat = avatarSize / 2
    /// Gap between a row's avatar and its text, and between the request row's icon and its text.
    public static let rowSpacing: CGFloat = 12
    /// A conversation's name (Hanken 600).
    public static let rowNameSize: CGFloat = 16
    /// Secondary copy: row times, the unread badge, the request subtitle.
    public static let captionSize: CGFloat = 13
    /// Height (and minimum width) of the unread badge pill.
    public static let badgeSize: CGFloat = 22
    /// Height of the search field.
    public static let searchFieldHeight: CGFloat = 44
    /// Corner radius of the search field.
    public static let searchCornerRadius: CGFloat = 16
    /// Height of a folder chip (its hit area is still `minHitTarget`).
    public static let chipHeight: CGFloat = 36
    /// Corner radius of a folder chip: a capsule.
    public static let chipCornerRadius: CGFloat = 18
    /// Gap between chips.
    public static let chipSpacing: CGFloat = 8
    /// Side of the header's Camera and More options buttons.
    public static let headerButtonSize: CGFloat = 44
    /// Corner radius of the header buttons.
    public static let headerButtonCornerRadius: CGFloat = 14
    /// Side of a header or row icon.
    public static let iconSize: CGFloat = 22
    /// Height of the message-request row.
    public static let requestRowHeight: CGFloat = 56
    /// Corner radius of the message-request row.
    public static let requestRowCornerRadius: CGFloat = 16
    /// Side of the message-request row's icon tile.
    public static let requestIconSize: CGFloat = 40
    /// Corner radius of the message-request row's icon tile.
    public static let requestIconCornerRadius: CGFloat = 13
    /// Side of the New message floating button.
    public static let fabSize: CGFloat = 56
    /// Corner radius of the New message floating button.
    public static let fabCornerRadius: CGFloat = 20
    /// Gap between the New message button and the tab bar.
    public static let fabBottomInset: CGFloat = 16
    /// Gap above the search field and above the chip row.
    public static let sectionSpacing: CGFloat = 14
    /// Gap below the chip row.
    public static let chipRowBottomSpacing: CGFloat = 10
    /// Horizontal padding inside a chip.
    public static let chipHorizontalPadding: CGFloat = 16
    /// Horizontal padding inside the search field.
    public static let searchHorizontalPadding: CGFloat = 14
    /// Gap between the search field's magnifier and its text.
    public static let searchIconSpacing: CGFloat = 10
    /// Side of the search field's magnifier.
    public static let searchIconSize: CGFloat = 20
    /// Gap between the header's buttons.
    public static let headerButtonSpacing: CGFloat = 4
    /// Outer horizontal margin of the message-request row.
    public static let requestRowInset: CGFloat = 12
    /// Inner horizontal padding of the message-request row.
    public static let requestRowPadding: CGFloat = 8
    /// Gap below the message-request row.
    public static let requestRowBottomSpacing: CGFloat = 4
    /// Side of small glyphs: the request row's chevron, the New folder plus.
    public static let smallIconSize: CGFloat = 18
    /// Side of the floating button's pencil.
    public static let fabIconSize: CGFloat = 24
    /// Gap between a row's name line and its preview line.
    public static let rowTextSpacing: CGFloat = 3
    /// Horizontal padding inside the unread badge.
    public static let badgePadding: CGFloat = 6
    /// Gap between the message-request row's two lines.
    public static let requestTextSpacing: CGFloat = 2
    /// Height of the message-request row's chevron.
    public static let chevronSize: CGFloat = 12
    /// Width of a 1 px border (chips, the New folder button).
    public static let hairline: CGFloat = 1
    /// Dash and gap length of the New folder button's dashed border.
    public static let dashLength: CGFloat = 3

    // MARK: Conversation (design/msgr/Conversation.dc.html)

    /// Height of the conversation header.
    public static let conversationHeaderHeight: CGFloat = 56
    /// Horizontal inset of the conversation header.
    public static let conversationHeaderInset: CGFloat = 8
    /// Gap between the header's back button, avatar, name block and call buttons.
    public static let conversationHeaderGap: CGFloat = 8
    /// Side of the header's initials avatar: the ticket's 36 pt (the artboard draws 40).
    public static let conversationAvatarSize: CGFloat = 36
    /// Corner radius of the header's avatar tile.
    public static let conversationAvatarCornerRadius: CGFloat = 13
    /// The header avatar's initials (Hanken 600).
    public static let conversationAvatarTextSize: CGFloat = 14
    /// Gap between the header name and its Verified mark.
    public static let conversationTitleGap: CGFloat = 6
    /// Gap between the header name line and its subtitle.
    public static let conversationTitleLineGap: CGFloat = 1
    /// Side of the header's Verified check.
    public static let verifiedIconSize: CGFloat = 16
    /// Side of the timer glyph in the header subtitle and system rows.
    public static let subtitleIconSize: CGFloat = 14
    /// Gap between the timer glyph and its text (header subtitle).
    public static let subtitleIconGap: CGFloat = 4
    /// Gap between the timer glyph and its text (system rows).
    public static let systemRowIconGap: CGFloat = 6
    /// The widest a message bubble grows.
    public static let bubbleMaxWidth: CGFloat = 280
    /// A bubble's rounded corners.
    public static let bubbleCornerRadius: CGFloat = 20
    /// A bubble's tail corner (top leading incoming, top trailing outgoing).
    public static let bubbleTailRadius: CGFloat = 6
    /// Vertical padding inside an incoming bubble.
    public static let incomingBubbleVerticalPadding: CGFloat = 10
    /// Horizontal padding inside an incoming bubble.
    public static let incomingBubbleHorizontalPadding: CGFloat = 14
    /// Gap between an incoming bubble's body and its time.
    public static let incomingBubbleSpacing: CGFloat = 4
    /// Padding inside an outgoing bubble (top, leading and trailing).
    public static let outgoingBubblePadding: CGFloat = 8
    /// Bottom padding inside an outgoing bubble.
    public static let outgoingBubbleBottomPadding: CGFloat = 10
    /// Horizontal inset of an outgoing bubble's body and status line.
    public static let outgoingTextInset: CGFloat = 6
    /// Gap between an outgoing bubble's quote, body and status line.
    public static let outgoingBubbleSpacing: CGFloat = 6
    /// Corner radius of a quoted-reply block.
    public static let quoteCornerRadius: CGFloat = 14
    /// Vertical padding inside a quoted-reply block.
    public static let quoteVerticalPadding: CGFloat = 8
    /// Horizontal padding inside a quoted-reply block.
    public static let quoteHorizontalPadding: CGFloat = 10
    /// Gap between a quote's author and its text.
    public static let quoteSpacing: CGFloat = 2
    /// Gap between a message-list row and deliberate structure next to it: a system row, the one-line notices and the
    /// typing line under the bubbles. Two adjacent bubbles use `bubbleGap` instead (MSGR-4.14-IOS).
    public static let messageSpacing: CGFloat = 10
    /// Gap between two adjacent chat bubbles (incoming or outgoing, any content kind) in the message list: about 3 pt,
    /// as MSGR-4.14-IOS asks ("like 3px"). Deliberate structure keeps `messageSpacing`.
    public static let bubbleGap: CGFloat = 3
    /// Horizontal padding of the message list.
    public static let messageListHorizontalPadding: CGFloat = 16
    /// Top padding of the message list.
    public static let messageListTopPadding: CGFloat = 16
    /// Bottom padding of the message list.
    public static let messageListBottomPadding: CGFloat = 12
    /// A bubble's time or status line.
    public static let statusSize: CGFloat = 12
    /// Corner radius of the composer's buttons and message field.
    public static let composerCornerRadius: CGFloat = 15
    /// Top padding of the composer row.
    public static let composerTopPadding: CGFloat = 8
    /// Horizontal padding of the composer row.
    public static let composerHorizontalPadding: CGFloat = 12
    /// Bottom padding of the composer row.
    public static let composerBottomPadding: CGFloat = 24
    /// Gap between the composer's controls.
    public static let composerGap: CGFloat = 8
    /// Horizontal padding inside the message field.
    public static let composerFieldPadding: CGFloat = 14
    /// The default system menu title size, the baseline for quick reactions in ConversationReactionSizeUITests.
    public static let quickReactionBaseEmojiSize: CGFloat = 17
    /// MSGR-5.24-IOS specifies 1.5× magnification for the long-press menu's quick reactions.
    public static let quickReactionEmojiScale: CGFloat = 1.5
    /// Transparent room around a quick-reaction emoji drawn as an image: an emoji's ink overhangs its line box.
    public static let quickReactionInkInset: CGFloat = 4
    /// How many quick-reaction emoji share one row of the long-press menu since MSGR-5.24-IOS: the system palette
    /// splits the menu's width evenly, and three per row keep each enlarged emoji's cell over the 44 pt touch target.
    public static let quickReactionsPerPalette = 3

    // MARK: Privacy (design/msgr/Privacy.dc.html)

    /// Height of a pushed settings screen's header (back chevron + title).
    public static let navHeaderHeight: CGFloat = 52
    /// Horizontal inset of that header.
    public static let navHeaderInset: CGFloat = 8
    /// Gap between the header's back button and its title.
    public static let navHeaderGap: CGFloat = 4
    /// A pushed settings screen's title (`h1`, Bricolage 700).
    public static let navTitleSize: CGFloat = 26
    /// Letter spacing of that title.
    public static let navTitleTracking: CGFloat = -0.3
    /// Height of a settings section header (`h2`).
    public static let settingsSectionHeaderHeight: CGFloat = 32
    /// A settings section header's text (Hanken 600, uppercase).
    public static let settingsSectionHeaderSize: CGFloat = 13
    /// Letter spacing of a settings section header.
    public static let settingsSectionHeaderTracking: CGFloat = 0.6
    /// Height of a settings row (the artboard's 52; never below `minHitTarget`).
    public static let settingsRowHeight: CGFloat = 52
    /// Gap between a settings row's label and its value.
    public static let settingsRowGap: CGFloat = 12
    /// Gap between a settings row's value and its chevron.
    public static let settingsValueGap: CGFloat = 6
    /// A monospaced settings value (the username; JetBrains Mono 500).
    public static let settingsValueMonoSize: CGFloat = 14
    /// Side of a settings row's trailing chevron.
    public static let settingsChevronSize: CGFloat = 16
    /// Width of a switch's track (and of its hit area).
    public static let switchTrackWidth: CGFloat = 48
    /// Height of a switch's track.
    public static let switchTrackHeight: CGFloat = 28
    /// Inset between a switch's track and its knob.
    public static let switchTrackPadding: CGFloat = 3
    /// Side of a switch's knob.
    public static let switchKnobSize: CGFloat = 22
    /// The msgr wordmark on the app-lock screen and the app-switcher shield (Bricolage 700).
    public static let wordmarkSize: CGFloat = 40
}
