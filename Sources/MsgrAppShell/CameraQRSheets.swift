import MsgrCameraFeature
import MsgrConversationFeature
import MsgrCore
import MsgrDesign
import MsgrSettingsFeature
import SwiftUI

/// Every visual value the camera's QR sheets draw with (MSGR-31.12-IOS), mapped to MsgrDesign tokens only. No
/// artboard draws the group preview or the safety number result, so they reuse the app's standard screen values (the
/// screen title, body type, accent-fade button) — a design-system swap is a change here.
enum CameraQRSheetStyle {
    static let background = MsgrColor.background
    static let text = MsgrColor.text
    static let secondary = MsgrColor.muted
    /// A primary button: the ONE accent fade (MSGR-27.7-IOS), never the flat accent.
    static let buttonFill = MsgrColor.accentFade
    static let buttonInk = MsgrColor.onAccent
    static let padding = MsgrMetric.screenPadding
    static let minHitTarget = MsgrMetric.minHitTarget
    static let headerHeight = MsgrMetric.headerHeight
    static let buttonCornerRadius = MsgrMetric.groupCardCornerRadius
    /// The gap between a busy button's title and its spinner (MSGR-11.218-IOS): the camera chip's own gap.
    static let busyGap = MsgrMetric.cameraQRChipGap

    static var bodyFont: Font {
        MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.bodySize)
    }

    static var buttonFont: Font {
        MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.bodySize)
    }
}

/// The screen a tapped QR chip opens, over the camera (MSGR-31.12-IOS). The link confirmation and the contact profile
/// are the existing MSGR-7.3-IOS / MSGR-18.2-IOS screens; the profile's Message (and Back) open the conversation.
/// MSGR-11.218-IOS: a username link first asks "Add …?"; `onConfirmContact` is its Add, `isOpening` its lookup.
struct CameraQRDestinationView: View {
    let destination: CameraQRDestination
    let isOpening: Bool
    let onDone: @MainActor () -> Void
    let onConfirmContact: @MainActor (Username) -> Void
    let onOpenConversation: @MainActor (String) -> Void

    var body: some View {
        switch destination {
        case let .linkDevice(model):
            LinkedDevicesView(model: model, onBack: onDone)
        case let .confirmContact(username, label):
            CameraQRConfirmContactView(
                title: "\(label)?",
                username: username,
                isAdding: isOpening,
                onAdd: { onConfirmContact(username) },
                onClose: onDone
            )
        case let .contact(model, conversationID):
            NavigationStack {
                ContactProfileView(model: model) { onOpenConversation(conversationID) }
            }
        case let .groupInvite(model):
            GroupInvitePreviewView(model: model, onClose: onDone)
        case let .result(result):
            CameraQRResultView(result: result, onClose: onDone)
        }
    }
}

/// The group preview (MSGR-31.12-IOS): the group's name, then Join — or the expired line and no Join at all.
struct GroupInvitePreviewView: View {
    let model: GroupInvitePreviewModel
    let onClose: @MainActor () -> Void

    var body: some View {
        CameraQRSheetLayout(title: model.name, titleIdentifier: "group-invite-name", onClose: onClose) {
            if let message = model.message {
                Text(message)
                    .font(CameraQRSheetStyle.bodyFont)
                    .foregroundStyle(CameraQRSheetStyle.secondary)
                    .accessibilityIdentifier(model.state == .expired ? "group-invite-expired" : "group-invite-message")
            }
            if model.showsJoin {
                CameraQRSheetButton(title: GroupInvitePreviewModel.joinTitle, identifier: "group-invite-join") {
                    Task { await model.join() }
                }
            }
        }
        // A container: its own identifier must not replace the name's and Join's.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("group-invite-preview")
    }
}

/// "Add <name>?" before a username link looks anything up (MSGR-11.218-IOS, like MSGR-7.3-IOS's "Link this device?").
/// Close leaves nothing behind; only Add runs the lookup that opens (creating when needed) the direct conversation.
/// While that lookup runs, Add is disabled and shows a spinner.
struct CameraQRConfirmContactView: View {
    let title: String
    let username: Username
    let isAdding: Bool
    let onAdd: @MainActor () -> Void
    let onClose: @MainActor () -> Void

    var body: some View {
        CameraQRSheetLayout(title: title, titleIdentifier: "camera-qr-confirm-title", onClose: onClose) {
            Text("Looks up @\(username.value) and opens your chat. Nothing is sent until you send a message.")
                .font(CameraQRSheetStyle.bodyFont)
                .foregroundStyle(CameraQRSheetStyle.secondary)
                .accessibilityIdentifier("camera-qr-confirm-message")
            CameraQRSheetButton(title: "Add", identifier: "camera-qr-confirm-add", isBusy: isAdding, action: onAdd)
        }
    }
}

/// A result screen: the safety number comparison, or why a username link opened nothing.
struct CameraQRResultView: View {
    let result: CameraQRResult
    let onClose: @MainActor () -> Void

    var body: some View {
        CameraQRSheetLayout(title: result.title, titleIdentifier: result.identifier, onClose: onClose) {
            if let message = result.message {
                Text(message)
                    .font(CameraQRSheetStyle.bodyFont)
                    .foregroundStyle(CameraQRSheetStyle.secondary)
                    .accessibilityIdentifier("\(result.identifier)-message")
            }
        }
    }
}

/// The QR sheets' shared frame: Close, the screen title, then the content.
private struct CameraQRSheetLayout<Content: View>: View {
    let title: String
    let titleIdentifier: String
    let onClose: @MainActor () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: CameraQRSheetStyle.padding) {
            HStack {
                Spacer(minLength: 0)
                Button(action: onClose) {
                    Text("Close")
                        .font(CameraQRSheetStyle.buttonFont)
                        .foregroundStyle(CameraQRSheetStyle.text)
                        .frame(minWidth: CameraQRSheetStyle.minHitTarget, minHeight: CameraQRSheetStyle.minHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MsgrPressStyle())
                .accessibilityIdentifier("camera-qr-sheet-close")
            }
            .frame(minHeight: CameraQRSheetStyle.headerHeight)
            MsgrScreenTitle(text: title, identifier: titleIdentifier)
            content()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, CameraQRSheetStyle.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(CameraQRSheetStyle.background.ignoresSafeArea())
    }
}

/// The accent-fade, full-width, ≥ 44 pt action button; while `isBusy` (MSGR-11.218-IOS) it is disabled and shows a
/// spinner in its ink after the title.
private struct CameraQRSheetButton: View {
    let title: String
    let identifier: String
    var isBusy = false
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: CameraQRSheetStyle.busyGap) {
                Text(title)
                if isBusy {
                    ProgressView()
                        .tint(CameraQRSheetStyle.buttonInk)
                }
            }
            .font(CameraQRSheetStyle.buttonFont)
            .foregroundStyle(CameraQRSheetStyle.buttonInk)
            .frame(maxWidth: .infinity, minHeight: CameraQRSheetStyle.minHitTarget)
            .msgrPressFill(
                CameraQRSheetStyle.buttonFill,
                in: RoundedRectangle(cornerRadius: CameraQRSheetStyle.buttonCornerRadius, style: .continuous)
            )
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(isBusy)
        .accessibilityIdentifier(identifier)
        .accessibilityValue(isBusy ? CameraPresenter.qrOpening : "")
    }
}
