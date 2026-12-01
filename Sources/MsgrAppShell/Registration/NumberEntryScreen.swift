import MsgrCore
import MsgrDesign
import MsgrRegistration
import SwiftUI

/// The number screen: a country-code picker and the number field, formatted as typed (`PhoneNumberFormatter`).
/// Continue stays disabled until the text normalises to a valid `E164`. The number lives only in this view's state
/// and the machine call; it is never logged.
struct NumberEntryScreen: View {
    let machine: RegistrationMachine
    @State private var text = ""

    var body: some View {
        RegistrationScreenLayout(
            title: "Your number",
            identifier: "registration-number",
            message: "Enter your phone number. We will text you a 6-digit code.",
            failure: machine.failure?.message
        ) {
            HStack(spacing: MsgrMetric.screenPadding / 2) {
                countryPicker
                PhoneNumberField(text: $text)
                    .modifier(RegistrationFieldStyle())
            }
        } actions: {
            PrimaryButton(
                title: "Continue",
                identifier: "registration-continue",
                isEnabled: canContinue,
                isBusy: machine.state.isAwaitingServer
            ) {
                guard let number = E164(text) else { return }
                Task { await machine.enterNumber(number) }
            }
        }
    }

    private var canContinue: Bool {
        machine.state == .enteringNumber && E164(text) != nil
    }

    private var countryPicker: some View {
        MsgrPressMenu(traceID: "registration-country") {
            ForEach(CallingCode.all) { code in
                Button("\(code.displayName) \(code.prefix)") {
                    text = PhoneNumberFormatter.format(code.prefix + nationalDigits)
                }
                .accessibilityIdentifier("msgr-menu-country-\(code.region)")
            }
        } label: {
            Text(currentCode?.prefix ?? "+")
                .font(MsgrFont.scaled(MsgrFont.monoMedium, size: MsgrMetric.bodySize))
                .foregroundStyle(MsgrColor.accent)
                .frame(minWidth: MsgrMetric.minHitTarget, minHeight: MsgrMetric.minHitTarget)
        }
        .accessibilityLabel("Country code")
        .accessibilityIdentifier("registration-country")
    }

    private var digits: String {
        text.filter { $0.isASCII && $0.isNumber }
    }

    private var currentCode: CallingCode? {
        CallingCode.longestMatch(digits)
    }

    /// The digits after the current calling code; kept when the user picks another country.
    private var nationalDigits: String {
        guard let currentCode else { return digits }
        return String(digits.dropFirst(currentCode.dialCode.count))
    }
}
