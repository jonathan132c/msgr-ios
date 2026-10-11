import MsgrDesign
import SwiftUI

/// The non-blocking "Finishing setup…" strip shown over the tabs while the initial prekey upload is outstanding
/// (MSGR-4.4-IOS). It ignores touches, so the tabs stay usable underneath.
struct FinishingSetupBanner: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: MsgrMetric.screenPadding / 2) {
            ProgressView()
                .tint(MsgrColor.accent)
            Text("Finishing setup…")
                .font(MsgrFont.scaled(MsgrFont.bodyMedium, size: MsgrMetric.bodySize))
                .foregroundStyle(MsgrColor.text)
        }
        .padding(.horizontal, MsgrMetric.screenPadding)
        .frame(minHeight: MsgrMetric.minHitTarget)
        .background(MsgrColor.surface2, in: Capsule())
        .overlay(Capsule().stroke(MsgrColor.border))
        .padding(.top, MsgrMetric.screenPadding / 2)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("finishing-setup-banner")
    }
}

/// The non-blocking "Signed in elsewhere" strip (MSGR-4.7-IOS): the server closed this device's live connection with
/// 4409 because another connection took over, so live delivery stopped. It ignores touches, like the setup banner.
struct SignedInElsewhereBanner: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Text("Signed in elsewhere")
            .font(MsgrFont.scaled(MsgrFont.bodyMedium, size: MsgrMetric.bodySize))
            .foregroundStyle(MsgrColor.warn)
            .padding(.horizontal, MsgrMetric.screenPadding)
            .frame(minHeight: MsgrMetric.minHitTarget)
            .background(MsgrColor.surface2, in: Capsule())
            .overlay(Capsule().stroke(MsgrColor.border))
            .padding(.top, MsgrMetric.screenPadding / 2)
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("signed-in-elsewhere-banner")
    }
}

/// Shown instead of the tabs when the server refused this device's identity key or credential (409
/// `IDENTITY_KEY_MISMATCH`, 401): the only way forward is registering again. `onReregister` clears the stored
/// registration and routes back to registration.
struct ReregisterRequiredView: View {
    let onReregister: () -> Void

    var body: some View {
        RegistrationScreenLayout(
            title: "Register again",
            identifier: "reregister-required",
            message: "This device's keys no longer match your account, so messages cannot reach it. Register this "
                + "device again to keep using msgr.",
            failure: nil
        ) {
            EmptyView()
        } actions: {
            PrimaryButton(title: "Re-register", identifier: "reregister", isEnabled: true, action: onReregister)
        }
    }
}
