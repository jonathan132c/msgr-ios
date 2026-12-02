import MsgrDesign
import MsgrSecurity
import SwiftUI

/// The app-lock screen (MSGR-4.8-IOS): the opaque shield (background + wordmark) and an Unlock button. It asks for
/// device-owner authentication once when it appears; a failed or cancelled evaluation leaves it up, and Unlock asks
/// again. `ShellView` shows it INSTEAD of the tabs, so the conversation list is not in the view hierarchy while locked.
struct AppLockView: View {
    let controller: AppLockController

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        MsgrShieldView()
            .overlay(alignment: .bottom) {
                Button {
                    Task { await controller.unlock() }
                } label: {
                    Text("Unlock")
                        .font(MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.bodySize))
                        .foregroundStyle(MsgrColor.onAccent)
                        .frame(maxWidth: .infinity, minHeight: MsgrMetric.minHitTarget)
                        .msgrPressFill(MsgrColor.accentFade, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(MsgrPressStyle(paintsLabel: false))
                .disabled(controller.isAuthenticating)
                .accessibilityIdentifier("app-lock-unlock")
                .padding(.horizontal, MsgrMetric.screenPadding)
                .padding(.bottom, MsgrMetric.screenPadding)
            }
            // A container element of its own: an identifier set on a plain composite view is pushed down onto every
            // child, which would rename the Unlock button's `app-lock-unlock` to `app-lock`.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("app-lock")
            .task {
                await controller.unlock()
            }
    }
}
