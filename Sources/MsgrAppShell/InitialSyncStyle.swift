import MsgrDesign
import SwiftUI

/// Every visual value of the linked device's initial-sync overlay (MSGR-32.13-IOS), mapped only to MsgrDesign tokens.
/// No artboard exists for it, so each value reuses a token the link screen already names: the page fill is
/// `background`, the title is the shared h1, the progress line `muted` in the link screen's body face, and the spacing
/// and horizontal padding are the link screen's.
enum InitialSyncStyle {
    static let background = MsgrColor.background
    static let spacing = MsgrMetric.deviceLinkTextGap
    static let horizontalPadding = MsgrMetric.deviceLinkPageHorizontal
    static let maxWidth = MsgrMetric.deviceLinkTextMaxWidth
    static let progressFont = MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.rowNameSize)
    static let progressInk = MsgrColor.muted
    static let spinnerTint = MsgrColor.accent
}
