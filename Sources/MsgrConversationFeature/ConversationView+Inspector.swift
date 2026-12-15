import MsgrDesign
import SwiftUI

/// Draws the iPad's Chat info as the 360 pt inspector beside the conversation (MSGR-32.5-IOS, design/msgr/
/// iPadGroupInfo.dc.html): `HStack { conversation | ConversationInspectorView }`, so the header, list and composer keep
/// everything the inspector leaves and stay usable.
///
/// It acts only while `chrome.showsInspector` — the shell's Chat info switch is on and its placement is `.inspector`
/// (chosen from the window's width alone, `SidebarStyle.inspectorFits`). Otherwise it adds nothing (MSGR-17.12-IOS):
/// the compact screen's body is the conversation's `content` itself — no `HStack`, no lifecycle modifier — byte for
/// byte what it was before MSGR-32.5-IOS, and a column with the switch off holds `content` alone in the same
/// `ConversationInspectorRow` that holds it beside the open inspector, so a toggle never rebuilds the conversation.
/// (The always-on `HStack` wrapper was one of the suspects of the conversation that opened blank on iPhone; see
/// `ConversationOpenRegressionTests` for the root cause.)
///
/// Invariants:
/// - The inspector's model (`GroupInfoModel` in a group, `ContactProfileModel` otherwise) is built ONCE per open and
///   dropped when the switch turns off, never per render; a header snapshot that lands after the open (a chat that
///   first reads as 1:1) rebuilds it for the right kind. The models live in `ConversationInspectorPanel`, which exists
///   only while the inspector is shown, so closing it drops them with no hook on the off branch.
/// - Close is the switch: it writes false, the shell reflows (the sidebar and the 340 pt list come back) and this
///   host removes the inspector.
/// - Nothing here reads the device or the orientation; the width alone decided the placement.
struct ConversationInspectorHost: ViewModifier {
    let model: ConversationModel
    let chrome: ConversationChrome
    /// The conversation's own Back, for a group that was disbanded from the inspector's full Group info screen.
    let onBack: @MainActor () -> Void
    /// See all: pushes the existing full Group info screen (a fresh model) onto the conversation's stack.
    let onSeeAll: @MainActor () -> Void

    func body(content: Content) -> some View {
        ConversationInspectorLayout(content: content, chrome: chrome) {
            ConversationInspectorPanel(model: model, chrome: chrome, onBack: onBack, onSeeAll: onSeeAll)
        }
    }
}

/// The host's whole layout rule (MSGR-17.12-IOS). The compact `.screen` can never show the inspector, so there it
/// returns `content` itself — not wrapped in anything, the tree before MSGR-32.5-IOS. The iPad's `.column`
/// (`hostsInspector`) lays out `ConversationInspectorRow { content; if showsInspector { inspector } }`: no `HStack`,
/// and `content` keeps ONE structural position whether or not the inspector shows, so opening or closing Chat info
/// only inserts or removes the panel beside it — the conversation is never rebuilt (its scroll position and its
/// `onAppear` work survive the toggle). `hostsInspector` comes from the chrome's layout, which does not change while a
/// screen lives. Generic so a test can reflect the chosen branch with a probe content.
struct ConversationInspectorLayout<Content: View, Inspector: View>: View {
    let content: Content
    let hostsInspector: Bool
    let showsInspector: Bool
    @ViewBuilder let inspector: () -> Inspector

    init(
        content: Content, hostsInspector: Bool, showsInspector: Bool, @ViewBuilder inspector: @escaping () -> Inspector
    ) {
        self.content = content
        self.hostsInspector = hostsInspector
        self.showsInspector = showsInspector
        self.inspector = inspector
    }

    /// The host's rule: only the column can show the inspector, and the switch decides whether it does.
    init(content: Content, chrome: ConversationChrome, @ViewBuilder inspector: @escaping () -> Inspector) {
        self.init(
            content: content, hostsInspector: chrome.layout == .column, showsInspector: chrome.showsInspector,
            inspector: inspector
        )
    }

    var body: some View {
        if hostsInspector {
            ConversationInspectorRow {
                content
                if showsInspector {
                    inspector()
                }
            }
        } else {
            content
        }
    }
}

/// The column's row: the first subview (the conversation) takes every point the optional second one (the inspector,
/// at its own ideal width) leaves, the inspector sits at the trailing edge, no spacing. With one subview it is the
/// conversation at the full proposal.
struct ConversationInspectorRow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let main = subviews.first else { return .zero }
        guard subviews.count > 1 else { return main.sizeThatFits(proposal) }
        let side = subviews[1].sizeThatFits(ProposedViewSize(width: nil, height: proposal.height))
        let mainSize = main.sizeThatFits(
            ProposedViewSize(width: proposal.width.map { max(0, $0 - side.width) }, height: proposal.height)
        )
        return CGSize(width: mainSize.width + side.width, height: max(mainSize.height, side.height))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        guard let main = subviews.first else { return }
        guard subviews.count > 1 else {
            main.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
            return
        }
        let side = subviews[1].sizeThatFits(ProposedViewSize(width: nil, height: bounds.height))
        let mainWidth = max(0, bounds.width - side.width)
        main.place(at: bounds.origin, proposal: ProposedViewSize(width: mainWidth, height: bounds.height))
        subviews[1].place(
            at: CGPoint(x: bounds.minX + mainWidth, y: bounds.minY),
            proposal: ProposedViewSize(width: side.width, height: bounds.height)
        )
    }
}

/// The open inspector: the 360 pt panel and the model of its body, built when it appears and dropped when it leaves.
private struct ConversationInspectorPanel: View {
    let model: ConversationModel
    let chrome: ConversationChrome
    let onBack: @MainActor () -> Void
    let onSeeAll: @MainActor () -> Void

    @State private var group: GroupInfoModel?
    @State private var contact: ContactProfileModel?

    var body: some View {
        ConversationInspectorView(isGroup: model.isGroup, onClose: close) {
            inspectorBody
        }
        .onAppear(perform: syncModels)
        .onChange(of: model.isGroup) { _, _ in syncModels() }
    }

    @ViewBuilder
    private var inspectorBody: some View {
        if let group {
            GroupInfoInspectorView(model: group, onClose: close, onDisband: onBack, onSeeAll: onSeeAll)
        } else if let contact {
            ContactProfileView(model: contact, presentation: .inspector, onBack: close)
        }
    }

    /// Chat info off: the switch is the one source of truth, so the inspector goes with it.
    private func close() {
        chrome.chatInfo?.wrappedValue = false
    }

    /// Builds the open inspector's model once, for the kind of chat the header says it is.
    private func syncModels() {
        if model.isGroup {
            contact = nil
            if group == nil {
                group = model.makeGroupInfoModel()
            }
        } else {
            group = nil
            if contact == nil {
                contact = model.makeContactProfileModel()
            }
        }
    }
}
