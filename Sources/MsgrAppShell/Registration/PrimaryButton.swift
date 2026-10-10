import MsgrDesign
import MsgrRegistration
import SwiftUI

/// The registration screens' primary action: full width, at least `MsgrMetric.minHitTarget` tall, `MsgrColor.onAccent`
/// on `MsgrColor.accent`. Disabled it switches to `MsgrColor.muted` on `MsgrColor.surface2` and ignores taps.
struct PrimaryButton: View {
    let title: String
    let identifier: String
    let isEnabled: Bool
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.bodySize))
                .foregroundStyle(isEnabled ? MsgrColor.onAccent : MsgrColor.muted)
                .frame(maxWidth: .infinity, minHeight: MsgrMetric.minHitTarget)
                .background(isEnabled ? MsgrColor.accent : MsgrColor.surface2, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityIdentifier(identifier)
    }
}

/// A secondary text action (resend, start over), at least `MsgrMetric.minHitTarget` tall.
struct TextActionButton: View {
    let title: String
    let identifier: String
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(MsgrFont.scaled(MsgrFont.bodyMedium, size: MsgrMetric.bodySize))
                .foregroundStyle(isEnabled ? MsgrColor.accent : MsgrColor.muted)
                .frame(minHeight: MsgrMetric.minHitTarget)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityIdentifier(identifier)
    }
}

/// The scaffold every registration screen shares: title, explanation, content, an optional failure line, then the
/// actions, on the background.
struct RegistrationScreenLayout<Content: View, Actions: View>: View {
    let title: String
    let identifier: String
    let message: String
    let failure: String?
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: MsgrMetric.screenPadding) {
            MsgrScreenTitle(text: title, identifier: "title-\(identifier)")
                .frame(minHeight: MsgrMetric.headerHeight, alignment: .leading)
            Text(message)
                .font(MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.bodySize))
                .foregroundStyle(MsgrColor.muted)
            content
            if let failure {
                Text(failure)
                    .font(MsgrFont.scaled(MsgrFont.bodyMedium, size: MsgrMetric.bodySize))
                    .foregroundStyle(MsgrColor.warn)
                    .accessibilityIdentifier("registration-failure")
            }
            Spacer(minLength: 0)
            actions
        }
        .padding(.horizontal, MsgrMetric.screenPadding)
        .padding(.bottom, MsgrMetric.screenPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MsgrColor.background.ignoresSafeArea())
    }
}

/// The field styling the registration inputs share.
struct RegistrationFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(MsgrFont.scaled(MsgrFont.monoMedium, size: MsgrMetric.bodySize))
            .foregroundStyle(MsgrColor.text)
            .padding(.horizontal, MsgrMetric.screenPadding)
            .frame(minHeight: MsgrMetric.minHitTarget)
            .background(MsgrColor.surface, in: Capsule())
            .overlay(Capsule().stroke(MsgrColor.border))
    }
}

extension RegistrationFailure {
    /// What a screen says. Static per case: never interpolates the number, the code or the PIN.
    var message: String {
        switch self {
        case .incorrectCode: "That code is not right. Check the SMS and try again."
        case .incorrectPin: "That PIN is not right."
        case .sessionExpired: "That registration expired. Enter your number again."
        case .rateLimited: "Too many attempts. Wait, then try again."
        case .network: "Could not reach msgr. Check your connection."
        case .server: "Something went wrong on the server. Try again."
        case .couldNotGenerateKeys: "Could not create this device's keys. Try again."
        case .couldNotSaveCredential: "Could not save this device's credential. Register again."
        }
    }
}
