import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

/// A screen title (`h1`): `MsgrFont.displayBold` at `MsgrMetric.titleSize`, Dynamic Type scaled, header trait.
///
/// On iOS it renders through a `UILabel` (`adjustsFontForContentSizeCategory`, so it tracks Dynamic Type
/// without a re-render), which makes the face actually on screen observable: the app-hosted
/// `BundledFontTests` reads `font.familyName` off the rendered Chats title's label. Elsewhere (macOS
/// `swift build`) it falls back to a SwiftUI `Text`. Shared by every screen (the chat list and the shell's
/// placeholder tabs), so the title is one component with one source of truth for its face.
public struct MsgrScreenTitle: View {
    let text: String
    let identifier: String

    /// `identifier` is the title's accessibility identifier (`title-<screen>` by convention).
    public init(text: String, identifier: String) {
        self.text = text
        self.identifier = identifier
    }

    public var body: some View {
        #if canImport(UIKit)
            TitleLabel(text: text, identifier: identifier)
                .fixedSize(horizontal: false, vertical: true)
        #else
            Text(text)
                .font(MsgrFont.scaled(MsgrFont.displayBold, size: MsgrMetric.titleSize))
                .foregroundStyle(MsgrColor.text)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(identifier)
        #endif
    }
}

#if canImport(UIKit)
    private struct TitleLabel: UIViewRepresentable {
        let text: String
        let identifier: String

        func makeUIView(context _: Context) -> UILabel {
            let label = UILabel()
            label.font = MsgrFont.scaledUIFont(MsgrFont.displayBold, size: MsgrMetric.titleSize)
            label.adjustsFontForContentSizeCategory = true
            // MSGR-25.4-IOS: re-resolved per trait collection, so the title follows a live appearance change.
            label.textColor = MsgrColor.dynamicUIColor(MsgrColor.text)
            label.numberOfLines = 1
            label.accessibilityTraits = .header
            label.setContentHuggingPriority(.required, for: .vertical)
            return label
        }

        func updateUIView(_ label: UILabel, context _: Context) {
            label.text = text
            label.accessibilityIdentifier = identifier
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView label: UILabel, context _: Context) -> CGSize? {
            let width = proposal.width ?? .greatestFiniteMagnitude
            let fitted = label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
            return CGSize(width: proposal.width ?? fitted.width, height: fitted.height)
        }
    }
#endif
