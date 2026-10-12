import MsgrCore
import MsgrDesign
import SwiftUI

/// Sets the registration-lock PIN: the PIN typed twice into `SecureField`s, then Set PIN. The strings live only in the
/// model's `pinEntry` / `pinConfirmation`, which are cleared on submit and when the sheet goes away; the PIN is never
/// stored, saved or logged, and the Privacy row changes only on the server's answer.
struct RegistrationLockPinSheet: View {
    @Bindable var model: PrivacySettingsModel

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: PrivacySettingsStyle.screenPadding) {
            Text("Registration lock PIN")
                .font(PrivacySettingsStyle.font(PrivacySettingsStyle.sheetTitleFace, PrivacySettingsStyle.titleSize))
                .foregroundStyle(PrivacySettingsStyle.headerForeground)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("title-registration-lock")
            Text(
                "Re-registering your number on a new phone will need this PIN. "
                    + "Use at least \(RegistrationLockPin.minLength) digits; msgr never stores it on this phone."
            )
            .font(PrivacySettingsStyle.font(PrivacySettingsStyle.labelFace, PrivacySettingsStyle.labelSize))
            .foregroundStyle(PrivacySettingsStyle.sheetMessageForeground)
            SecureField("PIN", text: $model.pinEntry)
                .modifier(PinFieldStyle())
                .accessibilityIdentifier("registration-lock-pin")
            SecureField("Confirm PIN", text: $model.pinConfirmation)
                .modifier(PinFieldStyle())
                .accessibilityIdentifier("registration-lock-pin-confirm")
            if let failure = model.failure, failure.isPinFailure {
                Text(failure.message)
                    .font(PrivacySettingsStyle.font(PrivacySettingsStyle.labelFace, PrivacySettingsStyle.labelSize))
                    .foregroundStyle(PrivacySettingsStyle.failureForeground)
                    .accessibilityIdentifier("registration-lock-failure")
            }
            Spacer(minLength: 0)
            Button {
                Task { await model.submitPin() }
            } label: {
                Text("Set PIN")
                    .font(PrivacySettingsStyle.font(
                        PrivacySettingsStyle.primaryButtonFace,
                        PrivacySettingsStyle.labelSize
                    ))
                    .foregroundStyle(
                        model.canSubmitPin ? PrivacySettingsStyle.primaryButtonText
                            : PrivacySettingsStyle.disabledButtonText
                    )
                    .frame(maxWidth: .infinity, minHeight: PrivacySettingsStyle.minHitTarget)
                    .background(
                        model.canSubmitPin ? PrivacySettingsStyle.primaryButtonFill
                            : PrivacySettingsStyle.disabledButtonFill,
                        in: Capsule()
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!model.canSubmitPin)
            .accessibilityIdentifier("registration-lock-submit")
            Button {
                model.endPinEntry()
            } label: {
                Text("Cancel")
                    .font(PrivacySettingsStyle.font(
                        PrivacySettingsStyle.secondaryButtonFace,
                        PrivacySettingsStyle.labelSize
                    ))
                    .foregroundStyle(PrivacySettingsStyle.secondaryButtonText)
                    .frame(maxWidth: .infinity, minHeight: PrivacySettingsStyle.minHitTarget)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("registration-lock-cancel")
        }
        .padding(PrivacySettingsStyle.screenPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PrivacySettingsStyle.sheetBackground.ignoresSafeArea())
        .onDisappear { model.endPinEntry() }
    }
}

/// A PIN field: digits only on iOS, no autocorrection or suggestions, hidden from screenshots of the sheet's text.
private struct PinFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
        #if os(iOS)
            .keyboardType(.numberPad)
            .textContentType(.oneTimeCode)
        #endif
            .autocorrectionDisabled()
            .privacySensitive()
            .font(PrivacySettingsStyle.font(PrivacySettingsStyle.fieldFace, PrivacySettingsStyle.labelSize))
            .foregroundStyle(PrivacySettingsStyle.fieldForeground)
            .padding(.horizontal, PrivacySettingsStyle.screenPadding)
            .frame(minHeight: PrivacySettingsStyle.minHitTarget)
            .background(PrivacySettingsStyle.fieldBackground, in: Capsule())
            .overlay(Capsule().stroke(PrivacySettingsStyle.fieldBorder))
    }
}
