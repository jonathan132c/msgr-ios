import MsgrDesign
import SwiftUI

/// The contact profile (MSGR-18.2-IOS), the Contact info artboard top to bottom: the back control; the large
/// rounded-square avatar (the shared picture, else the initials on the accent-dim fill); the displayed name with the
/// accent verified check while the safety number is verified; Message, Voice and Video; the Profile name and Username
/// card (each row hidden while unknown); the Disappearing messages, Verify safety number and Mute notifications card;
/// and the full-width destructive Block / Unblock <first name>. Every value comes from `ContactProfileStyle` and
/// `ContactProfilePresenter`; every row and button is at least 44 pt with an accessibility label and a stable
/// `contact-profile-*` identifier. Verify and Disappearing messages push the existing screens. Registered as the
/// sensitive `.conversation` screen, like the Verify and Group info screens it sits beside.
public struct ContactProfileView: View {
    @Bindable private var model: ContactProfileModel
    private let onBack: @MainActor () -> Void
    /// The pushed Verify screen's model, built once per push.
    @State private var safetyNumber: SafetyNumberModel?
    /// The pushed Timer screen's model, built once per push.
    @State private var timer: TimerModel?

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(model: ContactProfileModel, onBack: @escaping @MainActor () -> Void) {
        self.model = model
        self.onBack = onBack
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: ContactProfileStyle.screenGap) {
                    hero
                    actions
                    identityCard
                    settingsCard
                    notices
                    blockButton
                }
                .padding(.horizontal, ContactProfileStyle.screenPadding)
                .padding(.bottom, ContactProfileStyle.bottomPadding)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("contact-profile")
        .background(ContactProfileStyle.screenBackground.ignoresSafeArea())
        .msgrSensitiveScreen(.conversation)
        .onAppear { model.screenAppeared() }
        .onDisappear { model.screenDisappeared() }
        .confirmationDialog(
            ContactProfilePresenter.blockConfirmTitle(name: model.name),
            isPresented: $model.isConfirmingBlock,
            titleVisibility: .visible
        ) {
            Button(ContactProfilePresenter.blockButtonTitle(name: model.name, isBlocked: false), role: .destructive) {
                model.confirmBlock()
            }
            .accessibilityIdentifier("contact-profile-block-confirm")
            Button("Cancel", role: .cancel) { model.cancelBlock() }
        } message: {
            Text(ContactProfilePresenter.blockConfirmMessage)
        }
        .navigationDestination(isPresented: isShowing($safetyNumber)) {
            if let safetyNumber {
                SafetyNumberView(model: safetyNumber, backLabel: ContactProfilePresenter.pushedScreenBackLabel) {
                    self.safetyNumber = nil
                }
                .contactProfilePushed()
            }
        }
        .navigationDestination(isPresented: isShowing($timer)) {
            if let timer {
                TimerScreenView(model: timer) { self.timer = nil }
                    .contactProfilePushed()
            }
        }
    }

    /// A push is up while its model is held; however it is dismissed, the model is dropped.
    private func isShowing(_ held: Binding<(some AnyObject)?>) -> Binding<Bool> {
        Binding(get: { held.wrappedValue != nil }, set: {
            if !$0 {
                held.wrappedValue = nil
            }
        })
    }

    private var header: some View {
        HStack {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ContactProfileStyle.backIconSize, height: ContactProfileStyle.backIconSize)
                    .foregroundStyle(ContactProfileStyle.headerForeground)
                    .frame(width: ContactProfileStyle.minHitTarget, height: ContactProfileStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ContactProfilePresenter.backLabel)
            .accessibilityIdentifier("contact-profile-back")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, ContactProfileStyle.headerInset)
        .frame(minHeight: ContactProfileStyle.headerHeight)
    }

    private var hero: some View {
        let header = model.conversation.header
        return VStack(spacing: ContactProfileStyle.heroGap) {
            MsgrAvatarView(
                picture: header.peerAvatar,
                size: ContactProfileStyle.avatarSize,
                cornerRadius: ContactProfileStyle.avatarCornerRadius,
                identifierPrefix: "contact-profile",
                pictureLabel: header.pictureLabel,
                placeholderLabel: header.placeholderLabel
            ) {
                Text(header.initials)
                    .font(ContactProfileStyle.avatarFont)
                    .lineLimit(1)
                    .foregroundStyle(ContactProfileStyle.initialsTint.foreground)
                    .frame(width: ContactProfileStyle.avatarSize, height: ContactProfileStyle.avatarSize)
                    .background(
                        ContactProfileStyle.initialsTint.background,
                        in: RoundedRectangle(cornerRadius: ContactProfileStyle.avatarCornerRadius, style: .continuous)
                    )
            }
            HStack(spacing: ContactProfileStyle.titleGap) {
                Text(model.name)
                    .font(ContactProfileStyle.nameFont)
                    .tracking(ContactProfileStyle.nameTracking)
                    .foregroundStyle(ContactProfileStyle.name)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("contact-profile-name")
                if model.isVerified {
                    Image(systemName: "checkmark")
                        .resizable()
                        .scaledToFit()
                        .frame(
                            width: ContactProfileStyle.verifiedIconSize,
                            height: ContactProfileStyle.verifiedIconSize
                        )
                        .foregroundStyle(ContactProfileStyle.verified)
                        .accessibilityLabel(ContactProfilePresenter.verifiedCheckLabel)
                        .accessibilityIdentifier("contact-profile-verified")
                }
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// The actions, the two cards and the block button (kept out of the struct body for its length limit).
extension ContactProfileView {
    private var actions: some View {
        HStack(spacing: ContactProfileStyle.actionGap) {
            ContactProfileAction(
                symbol: "message",
                label: ContactProfilePresenter.message,
                identifier: "contact-profile-message",
                action: onBack
            )
            ContactProfileAction(
                symbol: "phone",
                label: ContactProfilePresenter.voice,
                identifier: "contact-profile-voice",
                action: { model.startVoiceCall() }
            )
            .disabled(!model.canCall)
            ContactProfileAction(
                symbol: "video",
                label: ContactProfilePresenter.video,
                identifier: "contact-profile-video",
                action: { model.startVideoCall() }
            )
            .disabled(!model.canCall)
        }
    }

    @ViewBuilder
    private var identityCard: some View {
        let profileName = model.profileName
        let username = model.username
        if profileName != nil || username != nil {
            VStack(spacing: 0) {
                if let profileName {
                    ContactProfileRow(
                        title: ContactProfilePresenter.profileNameTitle,
                        value: profileName,
                        identifier: "contact-profile-profile-name",
                        showsDivider: username != nil
                    )
                }
                if let username {
                    ContactProfileRow(
                        title: ContactProfilePresenter.usernameTitle,
                        value: username,
                        identifier: "contact-profile-username",
                        showsDivider: false,
                        valueFont: ContactProfileStyle.usernameFont
                    )
                }
            }
            .background(ContactProfileStyle.cardFill, in: ContactProfileView.cardShape)
        }
    }

    private var settingsCard: some View {
        VStack(spacing: 0) {
            timerRow
            verifyRow
            muteRow
        }
        .background(ContactProfileStyle.cardFill, in: ContactProfileView.cardShape)
    }

    /// Disappearing messages: the existing Timer screen, offered where the header's timer button is; elsewhere a
    /// disabled row (muted title, no chevron, dimmed for VoiceOver).
    private var timerRow: ContactProfileRow {
        var row = ContactProfileRow(
            title: ContactProfilePresenter.disappearingTitle,
            value: model.timerValue,
            identifier: "contact-profile-timer",
            showsDivider: true
        )
        row.showsChevron = true
        row.isDisabled = !model.canChangeTimer
        let model = model
        row.action = {
            guard model.canChangeTimer else { return }
            timer = model.makeTimerModel()
        }
        return row
    }

    /// Verify safety number: the existing Verify screen.
    private var verifyRow: ContactProfileRow {
        var row = ContactProfileRow(
            title: ContactProfilePresenter.verifyTitle,
            value: model.verifyValue,
            identifier: "contact-profile-verify",
            showsDivider: true
        )
        row.valueColor = ContactProfileStyle.verifyValueColor(isVerified: model.isVerified)
        row.showsChevron = true
        let model = model
        row.action = { safetyNumber = model.makeSafetyNumberModel() }
        return row
    }

    /// Mute notifications: writes the negation of the stored flag.
    private var muteRow: ContactProfileRow {
        var row = ContactProfileRow(
            title: ContactProfilePresenter.muteTitle,
            value: model.muteValue,
            identifier: "contact-profile-mute",
            showsDivider: false
        )
        let model = model
        row.action = { _ = model.toggleMute() }
        return row
    }

    @ViewBuilder
    private var notices: some View {
        if let note = model.muteNote {
            Text(note)
                .font(ContactProfileStyle.captionFont)
                .foregroundStyle(ContactProfileStyle.rowValue)
                .accessibilityIdentifier("contact-profile-mute-note")
        }
        if model.muteFailed {
            Text(ContactProfilePresenter.muteFailedText)
                .font(ContactProfileStyle.captionFont)
                .foregroundStyle(ContactProfileStyle.failure)
                .accessibilityIdentifier("contact-profile-mute-failed")
        }
        if let notice = model.notice {
            Text(notice)
                .font(ContactProfileStyle.captionFont)
                .foregroundStyle(ContactProfileStyle.failure)
                .accessibilityIdentifier("contact-profile-notice")
        }
    }

    private var blockButton: some View {
        Button { model.blockButtonTapped() } label: {
            Text(model.blockButtonTitle)
                .font(ContactProfileStyle.strongFont)
                .foregroundStyle(ContactProfileStyle.blockForeground)
                .frame(maxWidth: .infinity, minHeight: ContactProfileStyle.blockHeight)
                .background(ContactProfileStyle.blockFill, in: ContactProfileView.cardShape)
                .contentShape(ContactProfileView.cardShape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.blockButtonTitle)
        .accessibilityIdentifier("contact-profile-block")
    }

    static var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: ContactProfileStyle.cardCornerRadius, style: .continuous)
    }
}
