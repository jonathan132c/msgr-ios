import MsgrCore
import MsgrDesign
import SwiftUI

/// The shell maps every visual value through the design layer, without redefining existing tokens.
enum InAppBannerStyle {
    typealias Metric = InAppBannerMetric
    static let surface = MsgrColor.surface
    static let border = MsgrColor.border
    static let text = MsgrColor.text
    static let muted = MsgrColor.muted
    static let accent = MsgrColor.accent
    /// The artboard's grab handle is the same `#4A565B` handle token the folder reorder rows use.
    static let handle = MsgrColor.reorderHandle
    static let shadow = MsgrColor.inAppBannerShadow
    static let target = MsgrMetric.minHitTarget
    static var titleFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: Metric.titleSize)
    }

    static var bodyFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: Metric.bodySize)
    }

    static var timeFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: Metric.timeSize)
    }

    /// Capped: the initials sit in the fixed 40 pt avatar tile.
    static var avatarFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: Metric.bodySize, maximumSize: Metric.avatarInitialsMaxSize)
    }

    /// Capped: the close glyph sits in a fixed 14 pt frame inside the 36 pt artwork.
    static var glyphFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: Metric.bodySize, maximumSize: Metric.closeGlyphMaxSize)
    }

    static let entry = Animation.timingCurve(
        Metric.entryControlX1, Metric.entryControlY1, Metric.entryControlX2, Metric.entryControlY2,
        duration: Metric.entrySeconds
    )

    static func tint(_ conversationID: String) -> MsgrAvatarTint {
        MsgrColor.avatarTints[AvatarMonogram.tintIndex(for: conversationID, count: MsgrColor.avatarTints.count)]
    }
}

/// DEBUG's existing Reduce Motion launch seam affects only this banner and the existing typing indicator.
@MainActor
enum InAppBannerMotion {
    #if DEBUG
        static var uiTestReducesMotion = false
    #endif

    static func isReduced(system: Bool) -> Bool {
        #if DEBUG
            system || uiTestReducesMotion
        #else
            system
        #endif
    }
}
