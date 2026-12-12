import MsgrDesign
import SwiftUI

/// Where the in-app banner card sits in its container (MSGR-32.10-IOS): a pure rule, so the geometry is pinned without
/// a view. Compact (the phone, an iPad in Split View or Slide Over) is the phone card: the container's width minus the
/// side insets, 54 pt from the top. Regular (an iPad, the unfolded Duo) is the card of
/// design/msgr/TabletInAppNotification.dc.html: 440 pt wide, centred, 28 pt from the top — never wider than the
/// container less its side insets.
enum InAppBannerPlacement {
    private typealias Metric = InAppBannerStyle.Metric

    /// The card's width and its top offset (in the container's coordinate space) for a container of `container`.
    static func frame(in container: CGSize, regular: Bool) -> (width: CGFloat, top: CGFloat) {
        let available = container.width - 2 * Metric.sideInset
        guard regular else { return (available, Metric.top) }
        return (min(Metric.regularWidth, available), Metric.regularTop)
    }
}

/// The banner's overlay (MSGR-32.10-IOS): the one `InAppBannerView` laid out against the window, not the host's safe
/// area. Which placement is chosen by `@Environment(\.horizontalSizeClass)` ONLY — never the device idiom (the layout
/// idiom gate) — so an iPad in a compact Split View keeps the phone card. Compact is the phone code unchanged; regular
/// is the tablet artboard's card, centred by the outer maximum-width frame (a `GeometryReader` places its child
/// top-leading).
struct InAppBannerOverlay: View {
    let model: InAppBannerModel
    /// The card's measured frames, forwarded to `InAppBannerView`; app-hosted and hosted geometry tests read it.
    var onLayout: (@MainActor ([String: CGRect]) -> Void)?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private typealias Metric = InAppBannerStyle.Metric

    var body: some View {
        GeometryReader { geometry in
            let minY = geometry.frame(in: .global).minY
            let regular = horizontalSizeClass == .regular
            let placement = InAppBannerPlacement.frame(in: geometry.size, regular: regular)
            if regular {
                InAppBannerView(model: model, onLayout: onLayout)
                    .frame(maxWidth: placement.width)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, Metric.sideInset)
                    .offset(y: placement.top - minY)
            } else {
                InAppBannerView(model: model, onLayout: onLayout)
                    .padding(.horizontal, Metric.sideInset)
                    .offset(y: placement.top - minY)
            }
        }
    }
}
