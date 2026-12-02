import MsgrChatsFeature
import MsgrDesign
import MsgrSettingsFeature
import SwiftUI

/// What the registered shell shows while `OnboardingGate.blocksTabs` (MSGR-4.19-IOS): an empty screen for the moment
/// the stored row is read, then the onboarding flow.
struct OnboardingRootView: View {
    let gate: OnboardingGate

    var body: some View {
        switch gate.phase {
        case .checking:
            OnboardingStyle.screenBackground
                .ignoresSafeArea()
                .accessibilityIdentifier("onboarding-checking")
                .task { await gate.resolve() }
        case let .onboarding(model):
            OnboardingView(model: model)
        case .finished:
            EmptyView()
        }
    }
}

/// The onboarding flow (MSGR-4.19-IOS): a header (Back on steps 2 and 3, "Step n of 3" and the step's title), the
/// step's content, then Next (username and profile setup; find contacts' own Continue is its primary action) and — on
/// profile setup and find contacts only — Skip. Every color, face and size comes
/// from `OnboardingStyle`; every control is at least 44 pt and carries an `onboarding-*` identifier.
struct OnboardingView: View {
    @Bindable var model: OnboardingModel

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if model.step == .findContacts || model.step == .done, let findContacts = model.findContacts {
                // Find contacts scrolls itself; it is never nested in another vertical scroll view.
                FindContactsView(model: findContacts) { _ in model.contactOpened() }
                finishFailure
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: OnboardingStyle.screenGap) {
                        switch model.step {
                        case .username:
                            usernameStep
                        case .profile:
                            OnboardingProfileStep(model: model.profile)
                                .task { await model.loadProfile() }
                        case .findContacts, .done:
                            findContactsUnavailable
                        }
                        finishFailure
                    }
                    .padding(.horizontal, OnboardingStyle.screenPadding)
                }
            }
            buttons
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(OnboardingStyle.screenBackground.ignoresSafeArea())
    }

    // MARK: Header

    private var title: (text: String, identifier: String) {
        switch model.step {
        case .username: ("Pick a username", "onboarding-step-username")
        case .profile: ("Set up your profile", "onboarding-step-profile")
        case .findContacts, .done: ("Find people you know", "onboarding-step-find-contacts")
        }
    }

    /// The design's chevron row: Back on profile setup and find contacts; an equal-height spacer on the username step
    /// (which has no way back) so the header never jumps between steps.
    private var backRow: some View {
        HStack(spacing: 0) {
            if model.step == .profile || model.step == .findContacts {
                Button(action: model.back) {
                    Image(systemName: "chevron.left")
                        .resizable()
                        .scaledToFit()
                        .frame(width: OnboardingStyle.backIconSize, height: OnboardingStyle.backIconSize)
                        .foregroundStyle(OnboardingStyle.backForeground)
                        .frame(width: OnboardingStyle.minHitTarget, height: OnboardingStyle.minHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MsgrPressStyle())
                .disabled(!model.canGoBack)
                .accessibilityLabel(model.step == .profile ? "Back to username" : "Back to profile")
                .accessibilityIdentifier("onboarding-back")
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: OnboardingStyle.minHitTarget)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: OnboardingStyle.fieldLabelGap) {
            backRow
            Text("Step \(model.stepNumber) of 3")
                .textCase(.uppercase)
                .font(OnboardingStyle.font(OnboardingStyle.progressFace, OnboardingStyle.progressSize))
                .tracking(OnboardingStyle.progressTracking)
                .foregroundStyle(OnboardingStyle.progressForeground)
                .accessibilityIdentifier("onboarding-progress")
            Text(title.text)
                .font(OnboardingStyle.font(OnboardingStyle.titleFace, OnboardingStyle.titleSize))
                .tracking(OnboardingStyle.titleTracking)
                .foregroundStyle(OnboardingStyle.headerForeground)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier(title.identifier)
        }
        .padding(.horizontal, OnboardingStyle.screenPadding)
        .frame(minHeight: OnboardingStyle.headerHeight, alignment: .bottomLeading)
        .padding(.bottom, OnboardingStyle.screenPadding)
    }

    // MARK: Username

    private var usernameStep: some View {
        VStack(alignment: .leading, spacing: OnboardingStyle.fieldLabelGap) {
            caption(
                "Share this instead of your phone number. It is only used to start a chat and never shows as your "
                    + "name in chat lists.",
                color: OnboardingStyle.introForeground,
                size: OnboardingStyle.bodySize
            )
            .accessibilityIdentifier("onboarding-username-intro")
            .padding(.bottom, OnboardingStyle.fieldLabelGap)
            OnboardingFieldLabel(text: "Username", identifier: "onboarding-username-label")
            usernameField
            caption(
                "The two digits are assigned for you so names can't be squatted or guessed.",
                color: OnboardingStyle.captionForeground
            )
            if let failure = model.failure {
                caption(failure.message, color: OnboardingStyle.errorForeground)
                    .accessibilityIdentifier("onboarding-username-error")
            } else if model.isChecking {
                caption("Checking…", color: OnboardingStyle.captionForeground)
                    .accessibilityIdentifier("onboarding-username-checking")
            } else if model.isAvailable {
                caption("Available", color: OnboardingStyle.availableForeground)
                    .accessibilityIdentifier("onboarding-username-available")
            }
        }
        .task(id: model.nicknameEntry) { await model.checkAvailabilityAfterPause() }
    }

    private var usernameField: some View {
        HStack(spacing: 0) {
            TextField(
                "Username",
                text: $model.nicknameEntry,
                prompt: Text("nickname").foregroundStyle(OnboardingStyle.fieldPlaceholder)
            )
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.asciiCapable)
            .submitLabel(.next)
            .textContentType(.none)
            #endif
            .autocorrectionDisabled()
            .disabled(model.confirmed != nil)
            .font(OnboardingStyle.font(OnboardingStyle.usernameFace, OnboardingStyle.usernameTextSize))
            .foregroundStyle(OnboardingStyle.fieldForeground)
            .onSubmit { Task { await model.checkAvailability() } }
            .accessibilityIdentifier("onboarding-username-field")
            if !model.suffix.isEmpty {
                Text(model.suffix)
                    .font(OnboardingStyle.font(OnboardingStyle.usernameFace, OnboardingStyle.usernameTextSize))
                    .foregroundStyle(OnboardingStyle.suffixForeground)
                    .accessibilityLabel("Number \(model.suffix)")
                    .accessibilityIdentifier("onboarding-username-suffix")
            }
        }
        .padding(.horizontal, OnboardingStyle.fieldPadding)
        .frame(minHeight: OnboardingStyle.fieldHeight)
        .background(
            OnboardingStyle.fieldBackground,
            in: RoundedRectangle(cornerRadius: OnboardingStyle.fieldCornerRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: OnboardingStyle.fieldCornerRadius, style: .continuous)
                .strokeBorder(OnboardingStyle.fieldBorder, lineWidth: OnboardingStyle.hairline)
        )
    }

    // MARK: Find contacts

    private var findContactsUnavailable: some View {
        caption(
            "Contacts aren't available here. You can find people by username from New message.",
            color: OnboardingStyle.introForeground,
            size: OnboardingStyle.bodySize
        )
        .accessibilityIdentifier("onboarding-find-contacts-unavailable")
    }

    /// A failed save on profile setup or a failed finish, beneath the step (the username step shows its own).
    @ViewBuilder
    private var finishFailure: some View {
        if let failure = model.failure, model.step != .username {
            caption(failure.message, color: OnboardingStyle.errorForeground)
                .padding(.horizontal, OnboardingStyle.screenPadding)
                .accessibilityIdentifier("onboarding-failure")
        }
    }

    // MARK: Buttons

    private var nextTitle: String {
        model.isWorking ? (model.step == .username ? "Confirming…" : "Saving…") : "Next"
    }

    /// Whether the footer draws the primary button: username and profile setup only. On find contacts the embedded
    /// screen's own Continue is the one primary action (the Contacts ask) and Skip finishes, so a primary "Done" that
    /// did what Skip does would be a third, duplicate CTA.
    private var showsPrimary: Bool {
        model.step == .username || model.step == .profile
    }

    private var buttons: some View {
        VStack(spacing: OnboardingStyle.buttonGap) {
            if showsPrimary {
                primaryButton
            }
            // The username step has no Skip at all (not a disabled one): a username is required.
            if model.step == .profile || model.step == .findContacts {
                Button(action: model.skip) {
                    Text("Skip")
                        .font(OnboardingStyle.font(OnboardingStyle.buttonFace, OnboardingStyle.bodySize))
                        .foregroundStyle(OnboardingStyle.skipText)
                        .frame(maxWidth: .infinity, minHeight: OnboardingStyle.buttonHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MsgrPressStyle())
                .disabled(!model.canSkip)
                .accessibilityIdentifier("onboarding-skip")
            }
        }
        .padding(OnboardingStyle.screenPadding)
    }

    private var primaryButton: some View {
        Button {
            Task { await model.next() }
        } label: {
            Text(nextTitle)
                .font(OnboardingStyle.font(OnboardingStyle.buttonFace, OnboardingStyle.bodySize))
                .foregroundStyle(model.canAdvance ? OnboardingStyle.primaryText : OnboardingStyle.disabledText)
                .frame(maxWidth: .infinity, minHeight: OnboardingStyle.buttonHeight)
                .msgrPressFill(
                    OnboardingStyle.primaryBackground(isEnabled: model.canAdvance),
                    in: RoundedRectangle(cornerRadius: OnboardingStyle.buttonCornerRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(!model.canAdvance)
        .accessibilityIdentifier("onboarding-next")
    }

    private func caption(_ text: String, color: Color, size: CGFloat = OnboardingStyle.captionSize) -> some View {
        Text(text)
            .font(OnboardingStyle.font(OnboardingStyle.bodyFace, size))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Onboarding's profile setup step over the Profile screen's own model: Name and About (an optional photo stays on
/// Settings > Profile). Next saves a change through the same `ProfileEditing` path; Skip saves nothing.
private struct OnboardingProfileStep: View {
    @Bindable var model: ProfileModel

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: OnboardingStyle.screenGap) {
            Text("Your name is end-to-end encrypted. Only people you message can see it.")
                .font(OnboardingStyle.font(OnboardingStyle.bodyFace, OnboardingStyle.bodySize))
                .foregroundStyle(OnboardingStyle.introForeground)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("onboarding-profile-intro")
            field("Name", text: $model.name, identifier: "onboarding-profile-name")
            field("About", text: $model.about, identifier: "onboarding-profile-about")
            if let message = model.message {
                Text(message)
                    .font(OnboardingStyle.font(OnboardingStyle.bodyFace, OnboardingStyle.captionSize))
                    .foregroundStyle(model.messageIsFailure ? OnboardingStyle.errorForeground
                        : OnboardingStyle.captionForeground)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("onboarding-profile-message")
            }
        }
    }

    /// The design's labelled field: the uppercase muted label above it (OnboardProfile.dc.html), so the field's name
    /// stays visible once the placeholder is typed over.
    private func field(_ placeholder: String, text: Binding<String>, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: OnboardingStyle.fieldLabelGap) {
            OnboardingFieldLabel(text: placeholder, identifier: "\(identifier)-label")
            input(placeholder, text: text, identifier: identifier)
        }
    }

    private func input(_ placeholder: String, text: Binding<String>, identifier: String) -> some View {
        TextField(placeholder, text: text, prompt: Text(placeholder).foregroundStyle(OnboardingStyle.fieldPlaceholder))
            .autocorrectionDisabled()
            .font(OnboardingStyle.font(OnboardingStyle.textFace, OnboardingStyle.bodySize))
            .foregroundStyle(OnboardingStyle.fieldForeground)
            .padding(.horizontal, OnboardingStyle.fieldPadding)
            .frame(minHeight: OnboardingStyle.fieldHeight)
            .background(
                OnboardingStyle.fieldBackground,
                in: RoundedRectangle(cornerRadius: OnboardingStyle.fieldCornerRadius, style: .continuous)
            )
            .accessibilityLabel(placeholder)
            .accessibilityIdentifier(identifier)
    }
}

/// A field's visible label (OnboardUsername / OnboardProfile.dc.html): uppercase, muted, the design's label face.
/// Hidden from VoiceOver, which already reads the field's own label.
struct OnboardingFieldLabel: View {
    let text: String
    let identifier: String

    var body: some View {
        Text(text)
            .textCase(.uppercase)
            .font(OnboardingStyle.font(OnboardingStyle.labelFace, OnboardingStyle.labelSize))
            .tracking(OnboardingStyle.labelTracking)
            .foregroundStyle(OnboardingStyle.labelForeground)
            .accessibilityHidden(true)
            .accessibilityIdentifier(identifier)
    }
}
