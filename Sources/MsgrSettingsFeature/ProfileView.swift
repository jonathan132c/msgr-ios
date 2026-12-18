import ImageIO
import MsgrCore
import MsgrDesign
import PhotosUI
import SwiftUI

/// The Profile screen (MSGR-2.9-IOS): the avatar (a picked photo or the name's initials), Name, About and Save. It says
/// plainly that only people the user messages can read it, and there is no phone-number field. Every value comes from
/// `PrivacySettingsStyle` and MsgrDesign tokens.
public struct ProfileView: View {
    @Bindable private var model: ProfileModel
    private let onBack: @MainActor () -> Void
    @State private var pickedItem: PhotosPickerItem?
    @State private var showsPhotoPicker = false

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(model: ProfileModel, onBack: @escaping @MainActor () -> Void) {
        self.model = model
        self.onBack = onBack
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsScreenHeader(title: "Profile", identifier: "profile", onBack: onBack)
            ScrollView {
                VStack(alignment: .leading, spacing: PrivacySettingsStyle.screenPadding) {
                    avatarRow
                    ProfileField(placeholder: "Name", text: $model.name, identifier: "profile-name")
                    ProfileField(placeholder: "About", text: $model.about, identifier: "profile-about")
                    SettingsMessage(
                        text: "Your profile is end-to-end encrypted. Only people you message can see it; "
                            + "it never shows your phone number."
                    )
                    if let message = model.message {
                        SettingsMessage(text: message, isFailure: model.messageIsFailure)
                            .accessibilityIdentifier("profile-message")
                    }
                    SettingsPrimaryButton(
                        title: model.phase == .saving ? "Saving…" : "Save",
                        isEnabled: model.canSave,
                        identifier: "profile-save"
                    ) {
                        Task { await model.save() }
                    }
                }
                .padding(.horizontal, PrivacySettingsStyle.screenPadding)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(PrivacySettingsStyle.screenBackground.ignoresSafeArea())
        .task { await model.load() }
        .task { await model.observeScreenshotsAllowed() }
        .onChange(of: pickedItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    model.setAvatar(imageData: data)
                }
                pickedItem = nil
            }
        }
    }

    private var avatarRow: some View {
        let pickTitle = model.avatar == nil ? "Add photo" : "Change photo"
        return HStack(spacing: PrivacySettingsStyle.rowGap) {
            avatar
                .frame(width: MsgrMetric.avatarSize, height: MsgrMetric.avatarSize)
                .clipShape(Circle())
                .accessibilityHidden(true)
                // MSGR-33.7-IOS: outside the clip and the hidden modifier, so the dot is drawn whole and readable.
                .msgrScreenshotWarningDot(
                    model.screenshotsAllowed,
                    avatarSize: MsgrMetric.avatarSize,
                    identifier: "profile-screenshot-dot"
                )
            Button {
                showsPhotoPicker = true
            } label: {
                Text(pickTitle)
                    .font(PrivacySettingsStyle.font(
                        PrivacySettingsStyle.secondaryButtonFace,
                        PrivacySettingsStyle.labelSize
                    ))
                    .foregroundStyle(PrivacySettingsStyle.secondaryButtonText)
                    .frame(minHeight: PrivacySettingsStyle.minHitTarget)
            }
            .buttonStyle(MsgrPressStyle())
            .photosPicker(isPresented: $showsPhotoPicker, selection: $pickedItem, matching: .images)
            .accessibilityIdentifier("profile-photo")
            if model.avatar != nil {
                Button { model.removeAvatar() } label: {
                    Text("Remove")
                        .font(PrivacySettingsStyle.font(
                            PrivacySettingsStyle.secondaryButtonFace,
                            PrivacySettingsStyle.labelSize
                        ))
                        .foregroundStyle(PrivacySettingsStyle.secondaryButtonText)
                        .frame(minHeight: PrivacySettingsStyle.minHitTarget)
                }
                .buttonStyle(MsgrPressStyle())
                .accessibilityIdentifier("profile-photo-remove")
            }
            Spacer(minLength: 0)
        }
        .padding(.top, PrivacySettingsStyle.screenPadding)
    }

    @ViewBuilder
    private var avatar: some View {
        if let image = Self.image(model.avatar) {
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                Circle().fill(PrivacySettingsStyle.fieldBackground)
                Text(model.initials)
                    .font(PrivacySettingsStyle.font(
                        PrivacySettingsStyle.primaryButtonFace,
                        PrivacySettingsStyle.labelSize
                    ))
                    .foregroundStyle(PrivacySettingsStyle.labelForeground)
            }
        }
    }

    /// The stored avatar JPEG as an image, or nil.
    private static func image(_ data: Data?) -> CGImage? {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

/// A profile text field: no autocorrection of names, at least 44 pt, on the field surface.
private struct ProfileField: View {
    let placeholder: String
    @Binding var text: String
    let identifier: String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        TextField(placeholder, text: $text)
            .autocorrectionDisabled()
            .font(PrivacySettingsStyle.font(PrivacySettingsStyle.labelFace, PrivacySettingsStyle.labelSize))
            .foregroundStyle(PrivacySettingsStyle.fieldForeground)
            .padding(.horizontal, PrivacySettingsStyle.screenPadding)
            .frame(minHeight: PrivacySettingsStyle.minHitTarget)
            .background(PrivacySettingsStyle.fieldBackground, in: Capsule())
            .overlay(Capsule().stroke(PrivacySettingsStyle.fieldBorder))
            .accessibilityLabel(placeholder)
            .accessibilityIdentifier(identifier)
    }
}
