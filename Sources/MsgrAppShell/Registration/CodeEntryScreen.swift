import MsgrCore
import MsgrDesign
import MsgrRegistration
import SwiftUI

/// The code screen: six digits (`oneTimeCode`, so iOS offers the SMS code), Verify, and Resend — disabled with a
/// countdown until the server's `resendAvailableAt`. The code lives only in this view's state and the machine call.
struct CodeEntryScreen: View {
    let machine: RegistrationMachine
    @State private var code = ""

    var body: some View {
        RegistrationScreenLayout(
            title: "Enter code",
            identifier: "registration-code",
            message: "Type the 6-digit code we sent by SMS.",
            failure: machine.failure?.message
        ) {
            TextField("Verification code", text: $code, prompt: Text("000000"))
                .modifier(CodeFieldTraits())
                .modifier(RegistrationFieldStyle())
                // iOS does not expose a TextField's title to VoiceOver once a prompt is set; label it explicitly.
                .accessibilityLabel("Verification code")
                .accessibilityIdentifier("registration-code-field")
                .onChange(of: code) { _, newValue in
                    let digits = String(newValue.filter { $0.isASCII && $0.isNumber }.prefix(VerificationCode.length))
                    if digits != newValue {
                        code = digits
                    }
                }
            resend
        } actions: {
            VStack(spacing: 0) {
                PrimaryButton(
                    title: "Verify",
                    identifier: "registration-verify",
                    isEnabled: canVerify,
                    isBusy: machine.state.isAwaitingServer
                ) {
                    guard let verification = VerificationCode(code) else { return }
                    code = ""
                    Task { await machine.enterCode(verification) }
                }
                TextActionButton(
                    title: "Use another number",
                    identifier: "registration-start-over",
                    isEnabled: machine.state != .verifying
                ) {
                    machine.startOver()
                }
            }
        }
        .onDisappear { code = "" }
    }

    private var canVerify: Bool {
        if case .awaitingCode = machine.state {
            return VerificationCode(code) != nil
        }
        return false
    }

    private var resendAvailableAt: Date? {
        if case let .awaitingCode(availableAt) = machine.state {
            availableAt
        } else {
            nil
        }
    }

    private var resend: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let remaining = resendAvailableAt.map { Int($0.timeIntervalSince(context.date).rounded(.up)) } ?? 0
            TextActionButton(
                title: remaining > 0 ? "Resend code in \(Self.clock(remaining))" : "Resend code",
                identifier: "registration-resend",
                isEnabled: remaining <= 0 && !machine.isResending && resendAllowedByState
            ) {
                Task { await machine.resendCode() }
            }
        }
    }

    private var resendAllowedByState: Bool {
        if case .awaitingCode = machine.state {
            true
        } else {
            false
        }
    }

    /// "m:ss".
    static func clock(_ seconds: Int) -> String {
        let minutes = seconds / 60
        let rest = seconds % 60
        return "\(minutes):" + (rest < 10 ? "0" : "") + "\(rest)"
    }
}

private struct CodeFieldTraits: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
            content
                .textContentType(.oneTimeCode)
                .keyboardType(.numberPad)
        #else
            content
        #endif
    }
}
