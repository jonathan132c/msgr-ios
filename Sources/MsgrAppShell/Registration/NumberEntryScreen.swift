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
                TextField("Phone number", text: $text, prompt: Text("+1 (555) 010-1234"))
                    .modifier(PhoneFieldTraits())
                    .modifier(RegistrationFieldStyle())
                    // iOS does not expose a TextField's title to VoiceOver once a prompt is set; label it explicitly.
                    .accessibilityLabel("Phone number")
                    .accessibilityIdentifier("registration-number-field")
                    .onChange(of: text) { _, newValue in
                        let formatted = PhoneNumberFormatter.format(newValue)
                        if formatted != newValue {
                            text = formatted
                        }
                    }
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
        Menu {
            ForEach(CallingCode.all) { code in
                Button("\(code.displayName) \(code.prefix)") {
                    text = PhoneNumberFormatter.format(code.prefix + nationalDigits)
                }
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

/// Keyboard traits for the number field. `.numbersAndPunctuation` (not `.phonePad`, which lacks "(" ")" and space)
/// so a UI test can type the formatted number literally.
private struct PhoneFieldTraits: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
            content
                .textContentType(.telephoneNumber)
                .keyboardType(.numbersAndPunctuation)
                .autocorrectionDisabled()
        #else
            content
        #endif
    }
}
