import MsgrCore
import MsgrDesign
import SwiftUI

/// The Privacy screen (MSGR-4.8-IOS), laid out as design/msgr/Privacy.dc.html top to bottom: a 52 pt header (a 44 pt
/// Back to chats chevron and the 26 pt "Privacy" title), then four sections — How people reach you, Messages, This
/// device, Account — of 52 pt rows, scrolling on the background. Every color, face and size comes from
/// `PrivacySettingsStyle`; every row's text and state from `PrivacyRowPresenter` through the model. MSGR-20.5-IOS:
/// where the model has an In-app sounds store, its switch and footer follow the Messages section, outside `sections`.
public struct PrivacySettingsView: View {
    @Bindable private var model: PrivacySettingsModel
    private let onBack: @MainActor () -> Void
    private let onOpenUsername: @MainActor () -> Void
    private let onOpenDefaultTimer: @MainActor () -> Void
    private let onOpenLinkedDevices: @MainActor () -> Void
    private let onOpenSecureBackups: @MainActor () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// `onOpenUsername` pushes the Username screen (MSGR-4.9-IOS) when the Username row is tapped;
    /// `onOpenDefaultTimer` pushes the Disappearing messages list (MSGR-5.3-IOS) when Default timer for new chats is —
    /// the app shell composes it, since this module cannot reach the conversation feature's screen;
    /// `onOpenLinkedDevices` pushes the Linked devices screen (MSGR-7.3-IOS); `onOpenSecureBackups` pushes
    /// secure-backup
    /// setup (MSGR-9.3-IOS).
    public init(
        model: PrivacySettingsModel,
        onBack: @escaping @MainActor () -> Void,
        onOpenUsername: @escaping @MainActor () -> Void = {},
        onOpenDefaultTimer: @escaping @MainActor () -> Void = {},
        onOpenLinkedDevices: @escaping @MainActor () -> Void = {},
        onOpenSecureBackups: @escaping @MainActor () -> Void = {}
    ) {
        self.model = model
        self.onBack = onBack
        self.onOpenUsername = onOpenUsername
        self.onOpenDefaultTimer = onOpenDefaultTimer
        self.onOpenLinkedDevices = onOpenLinkedDevices
        self.onOpenSecureBackups = onOpenSecureBackups
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: 0) {
                    if let failure = model.failure, !failure.isPinFailure {
                        Text(failure.message)
                            .font(PrivacySettingsStyle.font(
                                PrivacySettingsStyle.labelFace,
                                PrivacySettingsStyle.labelSize
                            ))
                            .foregroundStyle(PrivacySettingsStyle.failureForeground)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, PrivacySettingsStyle.screenPadding)
                            .accessibilityIdentifier("privacy-failure")
                    }
                    ForEach(model.sections) { section in
                        PrivacySectionHeader(section: section)
                        ForEach(section.rows) { row in
                            rowView(row)
                            if row.kind == .stories {
                                Self.storiesFooter
                            }
                        }
                        if section.id == InAppSoundsRow.followsSection, model.showsInAppSounds {
                            InAppSoundsRowView(row: model.inAppSoundsRow, isOn: inAppSoundsBinding)
                        }
                        if section.id == SettingsRowBuilder.AccountControlRow.followsSection {
                            ForEach(model.accountControlRows) { PrivacyAccountControlRowView(row: $0) }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(PrivacySettingsStyle.screenBackground.ignoresSafeArea())
        .task { await model.refreshLinkedDevices() }
        // MSGR-9.7-IOS: every appearance (also coming back from Secure backups) re-reads GET /backups/info; `.task`
        // cancels the read when the screen disappears, so reads never pile up or land out of order.
        .task { await model.refreshBackupInfo() }
        .confirmationDialog(
            "Who can see my number",
            isPresented: $model.isPickingVisibility,
            titleVisibility: .visible
        ) {
            ForEach(NumberVisibility.allCases, id: \.self) { visibility in
                Button(visibility.displayName) { model.setNumberVisibility(visibility) }
                    .accessibilityIdentifier("msgr-alert-number-visibility-\(visibility.rawValue)")
            }
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("msgr-alert-cancel")
        }
        .confirmationDialog(
            "Who can find me by number",
            isPresented: $model.isPickingFindByNumber,
            titleVisibility: .visible
        ) {
            ForEach(FindByNumber.allCases, id: \.self) { value in
                Button(value.displayName) { Task { await model.setFindByNumber(value) } }
                    .accessibilityIdentifier("msgr-alert-find-by-number-\(value.rawValue)")
            }
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("msgr-alert-cancel")
        } message: {
            Text(
                "People who already have your number can find you on msgr. Your number is never shown on your profile."
            )
        }
        .confirmationDialog(
            "Registration lock PIN",
            isPresented: $model.isChoosingRegistrationLockAction,
            titleVisibility: .visible
        ) {
            Button("Change PIN") { model.beginPinEntry() }
                .accessibilityIdentifier("msgr-alert-change-pin")
            Button("Turn off registration lock", role: .destructive) {
                Task { await model.clearRegistrationLock() }
            }
            .accessibilityIdentifier("msgr-alert-disable-pin")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("msgr-alert-cancel")
        }
        .sheet(
            isPresented: $model.isEditingPin,
            onDismiss: { model.endPinEntry() },
            content: { RegistrationLockPinSheet(model: model) }
        )
    }

    /// The Stories row's footer, drawn by the same `PrivacyRowFooter` as the In-app sounds one (MSGR-11.166-IOS:
    /// its earlier inline copy lacked that footer's wrapping and bottom padding).
    static var storiesFooter: some View {
        PrivacyRowFooter(text: "Share and view stories", accessibilityIdentifier: "privacy-stories-footer")
    }

    private var header: some View {
        HStack(spacing: PrivacySettingsStyle.headerGap) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .resizable()
                    .scaledToFit()
                    .frame(width: PrivacySettingsStyle.backIconSize, height: PrivacySettingsStyle.backIconSize)
                    .foregroundStyle(PrivacySettingsStyle.headerForeground)
                    .frame(width: PrivacySettingsStyle.minHitTarget, height: PrivacySettingsStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .accessibilityLabel("Back to chats")
            .accessibilityIdentifier("privacy-back")
            Text("Privacy")
                .font(PrivacySettingsStyle.font(PrivacySettingsStyle.titleFace, PrivacySettingsStyle.titleSize))
                .tracking(PrivacySettingsStyle.titleTracking)
                .foregroundStyle(PrivacySettingsStyle.headerForeground)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("title-privacy")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PrivacySettingsStyle.headerInset)
        .frame(minHeight: PrivacySettingsStyle.headerHeight)
    }

    @ViewBuilder
    private func rowView(_ row: PrivacyRow) -> some View {
        switch row.content {
        case .toggle:
            PrivacyToggleRow(row: row, isOn: binding(for: row.kind))
        case .value:
            PrivacyValueRow(row: row) { tapped(row.kind) }
        }
    }

    private func tapped(_ kind: PrivacyRowKind) {
        switch kind {
        case .username: onOpenUsername()
        case .defaultTimer: onOpenDefaultTimer()
        case .linkedDevices: onOpenLinkedDevices()
        case .secureBackups: onOpenSecureBackups()
        case .numberVisibility: model.isPickingVisibility = true
        case .findByNumber: model.isPickingFindByNumber = true
        case .registrationLock: model.registrationLockTapped()
        default: break
        }
    }

    private var inAppSoundsBinding: Binding<Bool> {
        let model = model
        return Binding(get: { model.inAppSoundsOn }, set: { model.setInAppSounds($0) })
    }

    private func binding(for kind: PrivacyRowKind) -> Binding<Bool> {
        let model = model
        switch kind {
        case .readReceipts:
            return Binding(get: { model.preferences.readReceipts }, set: { model.setReadReceipts($0) })
        case .typingIndicators:
            return Binding(get: { model.preferences.typingIndicators }, set: { model.setTypingIndicators($0) })
        case .linkPreviews:
            return Binding(get: { model.preferences.linkPreviews }, set: { model.setLinkPreviews($0) })
        case .stories:
            return Binding(get: { model.preferences.stories }, set: { model.setStories($0) })
        case .appLock:
            return Binding(
                get: { model.preferences.appLock },
                set: { isOn in Task { await model.setAppLock(isOn) } }
            )
        case .blockScreenshots:
            return Binding(get: { model.preferences.blockScreenshots }, set: { model.setBlockScreenshots($0) })
        case .relayCalls:
            return Binding(get: { model.preferences.alwaysRelayCalls }, set: { model.setAlwaysRelayCalls($0) })
        default:
            return .constant(false)
        }
    }
}
