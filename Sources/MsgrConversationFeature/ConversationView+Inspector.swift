import MsgrDesign
import SwiftUI

/// Draws the iPad's Chat info as the 360 pt inspector beside the conversation (MSGR-32.5-IOS, design/msgr/
/// iPadGroupInfo.dc.html): `HStack { conversation | ConversationInspectorView }`, so the header, list and composer keep
/// everything the inspector leaves and stay usable.
///
/// It acts only while `chrome.showsInspector` — the shell's Chat info switch is on and its placement is `.inspector`
/// (chosen from the window's width alone, `SidebarStyle.inspectorFits`). Otherwise it adds nothing: a view with the
/// switch off, the compact screen and the `.push` placement are byte for byte what they were.
///
/// Invariants:
/// - The inspector's model (`GroupInfoModel` in a group, `ContactProfileModel` otherwise) is built ONCE per open and
///   dropped when the switch turns off, never per render; a header snapshot that lands after the open (a chat that
///   first reads as 1:1) rebuilds it for the right kind.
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

    @State private var group: GroupInfoModel?
    @State private var contact: ContactProfileModel?

    func body(content: Content) -> some View {
        HStack(spacing: 0) {
            content
            if chrome.showsInspector {
                ConversationInspectorView(isGroup: model.isGroup, onClose: close) {
                    inspectorBody
                }
            }
        }
        .onAppear(perform: syncModels)
        .onChange(of: chrome.showsInspector) { _, _ in syncModels() }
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

    /// Builds the open inspector's model once, for the kind of chat the header says it is; drops both when closed.
    private func syncModels() {
        guard chrome.showsInspector else {
            group = nil
            contact = nil
            return
        }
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
