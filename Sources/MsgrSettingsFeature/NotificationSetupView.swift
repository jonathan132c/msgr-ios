import MsgrDesign
import SwiftUI

/// The Notifications screen (MSGR-2.9-IOS): the current permission as the system reports it, what it means, and one
/// button — Turn on notifications (the system prompt, only while undetermined) or Open Settings (when iOS will not ask
/// again). The status is re-read on appear and on every return to the foreground. Every value comes from
/// `PrivacySettingsStyle`.
public struct NotificationSetupView: View {
    @Bindable private var model: NotificationSetupModel
    private let onBack: @MainActor () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(model: NotificationSetupModel, onBack: @escaping @MainActor () -> Void) {
        self.model = model
        self.onBack = onBack
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsScreenHeader(title: "Notifications", identifier: "notifications", onBack: onBack)
            VStack(alignment: .leading, spacing: PrivacySettingsStyle.screenPadding) {
                HStack {
                    Text("New messages")
                        .font(PrivacySettingsStyle.font(PrivacySettingsStyle.labelFace, PrivacySettingsStyle.labelSize))
                        .foregroundStyle(PrivacySettingsStyle.labelForeground)
                    Spacer(minLength: 0)
                    Text(model.statusText)
                        .font(PrivacySettingsStyle.font(PrivacySettingsStyle.valueFace, PrivacySettingsStyle.valueSize))
                        .foregroundStyle(PrivacySettingsStyle.valueForeground)
                }
                .frame(minHeight: PrivacySettingsStyle.rowHeight)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("New messages")
                .accessibilityValue(model.statusText)
                .accessibilityIdentifier("notifications-status")
                if model.offersPreviewSetting {
                    previewToggle
                    if let failure = model.previewFailure {
                        SettingsMessage(text: failure.message)
                            .accessibilityIdentifier("notifications-preview-failure")
                    }
                }
                SettingsMessage(text: model.detail)
                    .accessibilityIdentifier("notifications-detail")
                if let title = model.actionTitle {
                    SettingsPrimaryButton(
                        title: title,
                        isEnabled: !model.isRequesting,
                        identifier: "notifications-action"
                    ) {
                        Task { await model.perform() }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, PrivacySettingsStyle.screenPadding)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(PrivacySettingsStyle.screenBackground.ignoresSafeArea())
        .task { await model.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await model.refresh() }
            }
        }
    }

    /// "Show message text" (MSGR-4.10-IOS): the Privacy screen's switch row (`MsgrSwitchToggleStyle`, at least 44 pt),
    /// the whole row being the toggle.
    private var previewToggle: some View {
        let isOn = Binding(
            get: { model.showsMessageText },
            set: { model.setShowsMessageText($0) }
        )
        return Toggle(isOn: isOn) {
            Text(NotificationSetupModel.previewLabel)
                .font(PrivacySettingsStyle.font(PrivacySettingsStyle.labelFace, PrivacySettingsStyle.labelSize))
                .foregroundStyle(PrivacySettingsStyle.labelForeground)
        }
        .toggleStyle(MsgrSwitchToggleStyle())
        .frame(maxWidth: .infinity, minHeight: PrivacySettingsStyle.rowHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(NotificationSetupModel.previewLabel)
        .accessibilityValue(isOn.wrappedValue ? "1" : "0")
        .accessibilityAddTraits(.isToggle)
        .accessibilityAction { isOn.wrappedValue.toggle() }
        .accessibilityIdentifier("notifications-show-message-text")
    }
}
