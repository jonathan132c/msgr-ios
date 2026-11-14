import MsgrDesign
import SwiftUI

/// Layout observations come from the rendered card, not a second sizing copy. Used by app-hosted geometry proofs.
struct InAppBannerLayoutKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, newest in newest })
    }
}

extension View {
    func inAppBannerFrame(_ name: String) -> some View {
        background {
            GeometryReader { geometry in
                MsgrColor.transparent.preference(
                    key: InAppBannerLayoutKey.self, value: [name: geometry.frame(in: .global)]
                )
            }
        }
    }
}
