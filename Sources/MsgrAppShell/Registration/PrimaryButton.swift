import MsgrDesign
import MsgrRegistration
import SwiftUI

/// The registration screens' primary action: full width, at least `MsgrMetric.minHitTarget` tall, `MsgrColor.onAccent`
/// on the shared `MsgrColor.accentFade` (MSGR-27.7-IOS). Disabled it switches to `MsgrColor.muted` on
/// `MsgrColor.surface2` and ignores taps. While `isBusy` (its request is in flight) a progress indicator shows beside
/// the title.
struct PrimaryButton: View {
    static let interactionShape = Capsule()
    /// The enabled fill: the ONE accent fade a sent bubble also draws (MSGR-27.13-IOS AC1 compares the two).
    static let enabledFill = MsgrColor.accentFade

    let title: String
    let identifier: String
    let isEnabled: Bool
    var isBusy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: MsgrMetric.screenPadding / 2) {
                if isBusy {
                    ProgressView()
                        .tint(MsgrColor.muted)
                        .accessibilityIdentifier("\(identifier)-progress")
                }
                Text(title)
                    .font(MsgrFont.scaled(MsgrFont.bodySemiBold, size: MsgrMetric.bodySize))
                    .foregroundStyle(isEnabled ? MsgrColor.onAccent : MsgrColor.muted)
            }
            #if DEBUG
            .msgrRecordPressFrame("label")
            #endif
            .frame(maxWidth: .infinity, minHeight: MsgrMetric.minHitTarget)
            .msgrPressFill(
                isEnabled ? AnyShapeStyle(Self.enabledFill) : AnyShapeStyle(MsgrColor.surface2),
                in: Self.interactionShape,
                traceID: identifier
            )
            .modifier(PrimaryButtonInteraction(outline: Self.interactionShape))
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(!isEnabled)
        .accessibilityIdentifier(identifier)
    }
}

private struct PrimaryButtonInteraction<Outline: Shape>: ViewModifier {
    let outline: Outline
    #if DEBUG
        @Environment(\.msgrButtonPressed) private var pressed

        private struct Evaluation: Equatable {
            let pressed: Bool
            let path: Path
        }
    #endif

    func body(content: Content) -> some View {
        content.contentShape(.interaction, outline)
        #if DEBUG
            .background {
                if UITestPressProbe.tracesInteractionPath {
                    GeometryReader { geometry in
                        let rect = geometry.frame(in: .local)
                        let hit = Evaluation(pressed: pressed, path: outline.path(in: rect))
                        Color.clear.onChange(of: hit, initial: true) { _, hit in
                            UITestPressProbe.shared.recordInteractionPath(hit.path, pressed: hit.pressed)
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
        #endif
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
        .buttonStyle(MsgrPressStyle())
        .disabled(!isEnabled)
        .accessibilityIdentifier(identifier)
    }
}

/// The scaffold every registration screen shares: title, explanation, content, an optional failure line, then the
/// actions, on the background. A failure that appears is announced to VoiceOver, which would not otherwise notice it:
/// both one that appears while the screen is up (a rejected code) and one the screen is built with (a rejected PIN —
/// `RegistrationRootView` swaps in `RegisteringScreen` while the attempt runs, so the PIN screen comes back new).
struct RegistrationScreenLayout<Content: View, Actions: View>: View {
    let title: String
    let identifier: String
    let message: String
    let failure: String?
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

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
        .onAppear {
            if let announcement = RegistrationAnnouncement.onAppear(failure: failure) {
                AccessibilityNotification.Announcement(announcement).post()
            }
        }
        .onChange(of: failure) { previous, current in
            if let announcement = RegistrationAnnouncement.failure(previous: previous, current: current) {
                AccessibilityNotification.Announcement(announcement).post()
            }
        }
    }
}

/// What VoiceOver is told when a registration screen's failure line changes.
enum RegistrationAnnouncement {
    /// The failure to announce: only one that newly appears or changes, never a cleared one. The machine clears
    /// `failure` at the start of every attempt, so the same rejection on a second try is announced again.
    static func failure(previous: String?, current: String?) -> String? {
        guard let current, current != previous else { return nil }
        return current
    }

    /// The failure to announce when a screen appears: the one it was built with, if any. `onChange` never fires for
    /// it, because the value did not change while that view was alive (the wrong-PIN path rebuilds the PIN screen).
    static func onAppear(failure: String?) -> String? {
        failure
    }
}

extension RegistrationState {
    /// A request is in flight while its screen stays up (number → code, code → verify), so the screen shows progress.
    var isAwaitingServer: Bool {
        self == .requestingCode || self == .verifying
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
