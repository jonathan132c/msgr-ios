import MsgrDesign
import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

/// The Chats tab. Placeholder: the screen title over the background; the chat list lands with the
/// conversation tickets.
public struct ChatsView: View {
    public init() {}

    public var body: some View {
        PlaceholderScreen(title: "Chats", identifier: "chats")
    }
}

/// The Calls tab. Placeholder until MSGR-8.3-IOS lands calling.
public struct CallsView: View {
    public init() {}

    public var body: some View {
        PlaceholderScreen(title: "Calls", identifier: "calls")
    }
}

/// The Stories tab. Placeholder until the MSGR-10.4-XREPO spike decides stories.
public struct StoriesView: View {
    public init() {}

    public var body: some View {
        PlaceholderScreen(title: "Stories", identifier: "stories")
    }
}

/// The Settings tab. Placeholder: the settings list lands with the privacy and account tickets.
public struct SettingsView: View {
    public init() {}

    public var body: some View {
        PlaceholderScreen(title: "Settings", identifier: "settings")
    }
}

/// A tab's placeholder: its title in the display face at the artboard's header position, on the background.
struct PlaceholderScreen: View {
    let title: String
    let identifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScreenTitle(text: title, identifier: "title-\(identifier)")
                .frame(minHeight: MsgrMetric.headerHeight, alignment: .leading)
                .padding(.horizontal, MsgrMetric.screenPadding)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MsgrColor.background.ignoresSafeArea())
    }
}

/// A screen title (`h1`): `MsgrFont.displayBold` at `MsgrMetric.titleSize`, Dynamic Type scaled, header trait.
///
/// On iOS it renders through a `UILabel` (`adjustsFontForContentSizeCategory`, so it tracks Dynamic Type
/// without a re-render), which makes the face actually on screen observable: the app-hosted
/// `BundledFontTests` reads `font.familyName` off the rendered Chats title's label. Elsewhere (macOS
/// `swift build`) it falls back to a SwiftUI `Text`.
struct ScreenTitle: View {
    let text: String
    let identifier: String

    var body: some View {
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
            label.textColor = UIColor(MsgrColor.text)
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
