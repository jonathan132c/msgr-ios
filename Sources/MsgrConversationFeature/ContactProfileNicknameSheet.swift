import MsgrCore
import MsgrDesign
import SwiftUI

/// The contact profile's Nickname row (MSGR-18.5-IOS): the pencil glyph, "Nickname: <nickname>" (or "Add nickname"),
/// the secondary line "Only you see this" and a chevron; one button, at least 44 pt tall, `contact-profile-nickname`.
struct ContactProfileNicknameRow: View {
    let title: String
    let showsDivider: Bool
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: ContactProfileStyle.rowGap) {
                Image(systemName: "pencil")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ContactProfileStyle.nicknameIconSize, height: ContactProfileStyle.nicknameIconSize)
                    .foregroundStyle(ContactProfileStyle.nicknameIcon)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: ContactProfileStyle.nicknameLineGap) {
                    Text(title)
                        .font(ContactProfileStyle.bodyFont)
                        .foregroundStyle(ContactProfileStyle.rowLabel)
                        .lineLimit(1)
                        .accessibilityIdentifier("contact-profile-nickname-title")
                    Text(ContactProfilePresenter.nicknameRowDetail)
                        .font(ContactProfileStyle.captionFont)
                        .foregroundStyle(ContactProfileStyle.rowValue)
                }
                Spacer(minLength: ContactProfileStyle.rowGap)
                Image(systemName: "chevron.right")
                    .resizable()
                    .scaledToFit()
                    .frame(width: ContactProfileStyle.chevronSize, height: ContactProfileStyle.chevronSize)
                    .foregroundStyle(ContactProfileStyle.chevron)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, ContactProfileStyle.rowPadding)
            .padding(.vertical, ContactProfileStyle.nicknameLineGap)
            .frame(maxWidth: .infinity, minHeight: max(ContactProfileStyle.rowHeight, ContactProfileStyle.minHitTarget))
            .overlay(alignment: .bottom) {
                if showsDivider {
                    Rectangle()
                        .fill(ContactProfileStyle.rowDivider)
                        .frame(height: ContactProfileStyle.rowDividerHeight)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle())
        .accessibilityLabel(title)
        .accessibilityValue(ContactProfilePresenter.nicknameRowDetail)
        .accessibilityIdentifier("contact-profile-nickname")
    }
}

/// The nickname sheet (MSGR-18.5-IOS, the Nickname artboard as the ticket describes it): the title "Nickname for
/// <name>", the explanation, the NICKNAME label, the pre-filled field (accent border while focused) with its live
/// "<n>/32" counter — input past 32 characters is refused — the "Preview in your chat list" card drawing the initials
/// tile and the name exactly as the chat list row would, Save nickname (disabled while the trimmed field is empty or
/// unchanged), Cancel, and Remove nickname in the warning colour while one is set. Every value comes from
/// `ContactProfileStyle`; every control is at least 44 pt with a `contact-profile-nickname-*` identifier. Registered as
/// the sensitive `.conversation` screen itself, because a sheet is not inside the profile's secure container.
struct ContactProfileNicknameSheet: View {
    @Bindable var model: ContactProfileModel
    @FocusState private var fieldFocused: Bool
    /// What the field shows; the model's `nicknameDraft` (capped) is its truth.
    @State private var text = ""

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ContactProfileStyle.sheetGap) {
                Text(model.nicknameSheetTitle)
                    .font(ContactProfileStyle.sheetTitleFont)
                    .foregroundStyle(ContactProfileStyle.sheetTitle)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("contact-profile-nickname-sheet-title")
                Text(model.nicknameSheetCopy)
                    .font(ContactProfileStyle.bodyFont)
                    .foregroundStyle(ContactProfileStyle.sheetCopy)
                    .accessibilityIdentifier("contact-profile-nickname-copy")
                field
                preview
                if model.nicknameFailed {
                    Text(ContactProfilePresenter.nicknameFailedText)
                        .font(ContactProfileStyle.captionFont)
                        .foregroundStyle(ContactProfileStyle.failure)
                        .accessibilityIdentifier("contact-profile-nickname-failed")
                }
                buttons
            }
            .padding(ContactProfileStyle.sheetPadding)
        }
        .background(ContactProfileStyle.sheetBackground.ignoresSafeArea())
        .accessibilityIdentifier("contact-profile-nickname-sheet")
        .onAppear { fieldFocused = true }
        // A sheet is presented outside the profile's secure container, so it registers itself (GroupInfoSheets.swift).
        .msgrSensitiveScreen(.conversation)
    }

    private var field: some View {
        VStack(alignment: .leading, spacing: ContactProfileStyle.nicknameLineGap) {
            HStack {
                Text(ContactProfilePresenter.nicknameFieldLabel)
                    .font(ContactProfileStyle.fieldLabelFont)
                    .foregroundStyle(ContactProfileStyle.fieldLabel)
                Spacer(minLength: 0)
                Text(model.nicknameCounter)
                    .font(ContactProfileStyle.captionFont)
                    .foregroundStyle(ContactProfileStyle.counter)
                    .accessibilityIdentifier("contact-profile-nickname-counter")
            }
            TextField(ContactProfilePresenter.nicknameFieldLabel, text: $text)
                .font(ContactProfileStyle.bodyFont)
                .foregroundStyle(ContactProfileStyle.fieldText)
                .focused($fieldFocused)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { _ = model.saveNickname() }
                .onAppear { text = model.nicknameDraft }
                .onChange(of: text) { _, typed in
                    // Input past the cap is refused: the field is set back to the capped text, which differs from
                    // what it shows, so it redraws (a binding that merely ignored the 33rd character would not).
                    model.updateNicknameDraft(typed)
                    if model.nicknameDraft != typed {
                        text = model.nicknameDraft
                    }
                }
                .padding(.horizontal, ContactProfileStyle.rowPadding)
                .frame(minHeight: max(ContactProfileStyle.fieldHeight, ContactProfileStyle.minHitTarget))
                .background(ContactProfileStyle.fieldFill, in: ContactProfileView.cardShape)
                .overlay(
                    ContactProfileView.cardShape.stroke(
                        ContactProfileStyle.fieldBorder(isFocused: fieldFocused),
                        lineWidth: ContactProfileStyle.fieldBorderWidth(isFocused: fieldFocused)
                    )
                )
                .accessibilityLabel(ContactProfilePresenter.nicknameFieldLabel)
                .accessibilityIdentifier("contact-profile-nickname-field")
        }
    }

    private var preview: some View {
        let tint = ConversationStyle.tint(index: model.conversation.header.tintIndex)
        return VStack(alignment: .leading, spacing: ContactProfileStyle.nicknameLineGap) {
            Text(ContactProfilePresenter.nicknamePreviewTitle)
                .font(ContactProfileStyle.captionFont)
                .foregroundStyle(ContactProfileStyle.previewTitle)
            HStack(spacing: ContactProfileStyle.rowGap) {
                Text(model.nicknamePreviewInitials)
                    .font(ContactProfileStyle.previewAvatarFont)
                    .lineLimit(1)
                    .foregroundStyle(tint.foreground)
                    .frame(width: ContactProfileStyle.previewAvatarSize, height: ContactProfileStyle.previewAvatarSize)
                    .background(
                        tint.background,
                        in: RoundedRectangle(cornerRadius: ContactProfileStyle.previewAvatarRadius, style: .continuous)
                    )
                    .accessibilityHidden(true)
                Text(model.nicknamePreviewName)
                    .font(ContactProfileStyle.previewNameFont)
                    .foregroundStyle(ContactProfileStyle.previewName)
                    .lineLimit(1)
                    .accessibilityIdentifier("contact-profile-nickname-preview-name")
                Spacer(minLength: 0)
            }
            .padding(ContactProfileStyle.rowPadding)
            .background(ContactProfileStyle.previewFill, in: ContactProfileView.cardShape)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("contact-profile-nickname-preview")
    }

    private var buttons: some View {
        let colors = ContactProfileStyle.primaryColors(isEnabled: model.canSaveNickname)
        return VStack(spacing: ContactProfileStyle.nicknameLineGap) {
            Button { _ = model.saveNickname() } label: {
                Text(ContactProfilePresenter.saveNickname)
                    .font(ContactProfileStyle.strongFont)
                    .foregroundStyle(colors.foreground)
                    .frame(maxWidth: .infinity, minHeight: ContactProfileStyle.buttonHeight)
                    .msgrPressFill(colors.fill, in: ContactProfileView.cardShape)
                    .contentShape(ContactProfileView.cardShape)
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .disabled(!model.canSaveNickname)
            .accessibilityIdentifier("contact-profile-nickname-save")
            sheetButton(
                ContactProfilePresenter.cancelNickname,
                color: ContactProfileStyle.cancelForeground,
                identifier: "contact-profile-nickname-cancel"
            ) { model.cancelNickname() }
            if model.canRemoveNickname {
                sheetButton(
                    ContactProfilePresenter.removeNickname,
                    color: ContactProfileStyle.removeForeground,
                    identifier: "contact-profile-nickname-remove",
                    disabled: model.isWritingNickname
                ) { _ = model.removeNickname() }
            }
        }
    }

    private func sheetButton(
        _ title: String,
        color: Color,
        identifier: String,
        disabled: Bool = false,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(ContactProfileStyle.strongFont)
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, minHeight: ContactProfileStyle.minHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle())
        .disabled(disabled)
        .accessibilityIdentifier(identifier)
    }
}
