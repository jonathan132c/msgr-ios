import MsgrCore
import MsgrDesign
import SwiftUI

/// The Username screen (MSGR-4.9-IOS), laid out as design/msgr/Username.dc.html top to bottom: a 52 pt header (a 44 pt
/// Back to privacy chevron and the 26 pt "Username" title), the intro, the Your username field with the read-only
/// `.NN` suffix and the two-digit explanation, then — for a confirmed username — the accent card (QR code, link, Share
/// link and Copy), the Nobody warning (only while Who can see my number is Nobody), and the footer's Reset link and QR
/// code (disabled until MSGR-2.4-SERVER) and Delete username. Every color, face and size comes from `UsernameStyle`.
///
/// The whole screen is registered as the sensitive `.usernameQR` screen, so it is hidden from screenshots and
/// recordings while Block screenshots is on; the dialogs and the share sheet are attached outside that container.
public struct UsernameView: View {
    @Bindable private var model: UsernameModel
    private let onBack: @MainActor () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(model: UsernameModel, onBack: @escaping @MainActor () -> Void) {
        self.model = model
        self.onBack = onBack
    }

    public var body: some View {
        screen
            .msgrSensitiveScreen(.usernameQR)
            .confirmationDialog("Delete username?", isPresented: $model.isConfirmingDelete, titleVisibility: .visible) {
                Button("Delete username", role: .destructive) {
                    Task { await model.deleteUsername() }
                }
                .accessibilityIdentifier("msgr-alert-delete-username")
                Button("Cancel", role: .cancel) {}
                    .accessibilityIdentifier("msgr-alert-cancel")
            } message: {
                Text("People who have your link or QR code will no longer be able to start a chat with you.")
            }
        #if os(iOS)
            .sheet(isPresented: $model.isSharing) {
                if let link = model.shareLink {
                    MsgrURLShareSheet(url: link)
                }
            }
        #endif
    }

    private var screen: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: UsernameStyle.screenGap) {
                        intro
                        field
                        if model.pending != nil {
                            confirmButton
                        }
                        if let link = model.shareLink {
                            card(link: link)
                        }
                        if model.showsNobodyWarning {
                            warning
                        }
                        Spacer(minLength: 0)
                        if model.confirmed != nil {
                            footer
                        }
                    }
                    .padding(.horizontal, UsernameStyle.screenPadding)
                    .padding(.bottom, UsernameStyle.screenPadding)
                    // Short content keeps the footer at the bottom as the artboard does; long content scrolls.
                    .frame(minHeight: proxy.size.height, alignment: .top)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(UsernameStyle.screenBackground.ignoresSafeArea())
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: UsernameStyle.headerGap) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .resizable()
                    .scaledToFit()
                    .frame(width: UsernameStyle.backIconSize, height: UsernameStyle.backIconSize)
                    .foregroundStyle(UsernameStyle.headerForeground)
                    .frame(width: UsernameStyle.minHitTarget, height: UsernameStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .accessibilityLabel("Back to privacy")
            .accessibilityIdentifier("username-back")
            Text("Username")
                .font(UsernameStyle.font(UsernameStyle.titleFace, UsernameStyle.titleSize))
                .tracking(UsernameStyle.titleTracking)
                .foregroundStyle(UsernameStyle.headerForeground)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("title-username")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, UsernameStyle.headerInset)
        .frame(minHeight: UsernameStyle.headerHeight)
    }

    // MARK: Field

    private var intro: some View {
        Text(
            "Share this instead of your phone number. It is only used to start a chat and never shows as your name "
                + "in chat lists."
        )
        .font(UsernameStyle.font(UsernameStyle.bodyFace, UsernameStyle.bodySize))
        .foregroundStyle(UsernameStyle.introForeground)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("username-intro")
    }

    private var field: some View {
        VStack(alignment: .leading, spacing: UsernameStyle.fieldLabelGap) {
            Text("Your username")
                .textCase(.uppercase)
                .font(UsernameStyle.font(UsernameStyle.labelFace, UsernameStyle.labelSize))
                .tracking(UsernameStyle.labelTracking)
                .foregroundStyle(UsernameStyle.labelForeground)
                .accessibilityHidden(true)
            HStack(spacing: 0) {
                TextField(
                    "Your username",
                    text: $model.nicknameEntry,
                    prompt: Text("nickname").foregroundStyle(UsernameStyle.fieldPlaceholder)
                )
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.asciiCapable)
                .submitLabel(.go)
                .textContentType(.none)
                #endif
                .autocorrectionDisabled()
                .font(UsernameStyle.font(UsernameStyle.fieldFace, UsernameStyle.fieldTextSize))
                .foregroundStyle(UsernameStyle.fieldForeground)
                .onSubmit { Task { await model.submitNickname() } }
                .accessibilityIdentifier("username-field")
                if !model.suffix.isEmpty {
                    Text(model.suffix)
                        .font(UsernameStyle.font(UsernameStyle.fieldFace, UsernameStyle.fieldTextSize))
                        .foregroundStyle(UsernameStyle.suffixForeground)
                        .accessibilityLabel("Number \(model.suffix)")
                        .accessibilityIdentifier("username-suffix")
                }
            }
            .padding(.horizontal, UsernameStyle.fieldPadding)
            .frame(minHeight: UsernameStyle.fieldHeight)
            .background(
                UsernameStyle.fieldBackground,
                in: RoundedRectangle(cornerRadius: UsernameStyle.fieldCornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: UsernameStyle.fieldCornerRadius, style: .continuous)
                    .strokeBorder(UsernameStyle.fieldBorder, lineWidth: UsernameStyle.hairline)
            )
            Text("The two digits are assigned for you so names can't be squatted or guessed.")
                .font(UsernameStyle.font(UsernameStyle.bodyFace, UsernameStyle.captionSize))
                .foregroundStyle(UsernameStyle.captionForeground)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("username-explanation")
            if let failure = model.failure {
                Text(failure.message)
                    .font(UsernameStyle.font(UsernameStyle.bodyFace, UsernameStyle.captionSize))
                    .foregroundStyle(UsernameStyle.errorForeground)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("username-field-error")
            }
        }
    }

    private var confirmButton: some View {
        Button {
            Task { await model.confirmPending() }
        } label: {
            Text("Confirm username")
                .font(UsernameStyle.font(UsernameStyle.footerButtonFace, UsernameStyle.bodySize))
                .foregroundStyle(model.isWorking ? UsernameStyle.disabledText : UsernameStyle.confirmText)
                .frame(maxWidth: .infinity, minHeight: UsernameStyle.footerButtonHeight)
                .msgrPressFill(
                    UsernameStyle.confirmBackground(isWorking: model.isWorking),
                    in: RoundedRectangle(cornerRadius: UsernameStyle.footerButtonCornerRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(model.isWorking)
        .accessibilityIdentifier("username-confirm")
    }
}

// MARK: - Card, warning and footer

private extension UsernameView {
    func card(link: URL) -> some View {
        VStack(spacing: UsernameStyle.cardGap) {
            UsernameQRTile(link: link.absoluteString)
            Text(link.absoluteString)
                .font(UsernameStyle.font(UsernameStyle.linkFace, UsernameStyle.linkSize))
                .foregroundStyle(UsernameStyle.cardForeground)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(link.absoluteString)
                .accessibilityIdentifier("username-link")
            HStack(spacing: UsernameStyle.cardButtonGap) {
                Button(action: model.share) {
                    cardButtonLabel("Share link", foreground: UsernameStyle.shareText)
                        .msgrPressFill(
                            UsernameStyle.shareFill,
                            in: RoundedRectangle(cornerRadius: UsernameStyle.cardButtonCornerRadius, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(
                            cornerRadius: UsernameStyle.cardButtonCornerRadius, style: .continuous
                        ))
                }
                .buttonStyle(MsgrPressStyle(paintsLabel: false))
                .accessibilityIdentifier("username-share")
                Button(action: model.copyLink) {
                    cardButtonLabel("Copy", foreground: UsernameStyle.copyText)
                        .msgrPressFill(in: RoundedRectangle(
                            cornerRadius: UsernameStyle.cardButtonCornerRadius, style: .continuous
                        ))
                        .overlay(
                            RoundedRectangle(cornerRadius: UsernameStyle.cardButtonCornerRadius, style: .continuous)
                                .strokeBorder(UsernameStyle.copyBorder, lineWidth: UsernameStyle.hairline)
                        )
                }
                .buttonStyle(MsgrPressStyle(paintsLabel: false))
                .accessibilityIdentifier("username-copy")
            }
        }
        .padding(UsernameStyle.cardPadding)
        .frame(maxWidth: .infinity)
        .background(
            UsernameStyle.cardBackground,
            in: RoundedRectangle(cornerRadius: UsernameStyle.cardCornerRadius, style: .continuous)
        )
    }

    func cardButtonLabel(_ title: String, foreground: Color) -> some View {
        Text(title)
            .font(UsernameStyle.font(UsernameStyle.cardButtonFace, UsernameStyle.bodySize))
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: UsernameStyle.minHitTarget)
            .contentShape(Rectangle())
    }

    var warning: some View {
        HStack(alignment: .top, spacing: UsernameStyle.warningGap) {
            Image(systemName: "exclamationmark.triangle")
                .resizable()
                .scaledToFit()
                .frame(width: UsernameStyle.warningIconSize, height: UsernameStyle.warningIconSize)
                .accessibilityHidden(true)
            Text(
                "If you delete your username while \"Find me by number\" is set to Nobody, new people will have no "
                    + "way to reach you."
            )
            .font(UsernameStyle.font(UsernameStyle.bodyFace, UsernameStyle.warningTextSize))
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(UsernameStyle.warningForeground)
        .padding(UsernameStyle.warningPadding)
        .background(
            UsernameStyle.warningBackground,
            in: RoundedRectangle(cornerRadius: UsernameStyle.warningCornerRadius, style: .continuous)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("username-warning")
    }

    var footer: some View {
        VStack(spacing: UsernameStyle.footerGap) {
            Button {} label: {
                Text("Reset link and QR code")
                    .font(UsernameStyle.font(UsernameStyle.footerButtonFace, UsernameStyle.bodySize))
                    .foregroundStyle(UsernameStyle.disabledText)
                    .frame(maxWidth: .infinity, minHeight: UsernameStyle.footerButtonHeight)
                    .msgrPressFill(
                        UsernameStyle.resetFill,
                        in: RoundedRectangle(cornerRadius: UsernameStyle.footerButtonCornerRadius, style: .continuous)
                    )
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            // Rotating the link needs MSGR-2.4-SERVER's link secret; until an iOS consumer lands it does nothing.
            .disabled(true)
            .accessibilityIdentifier("username-reset")
            Text("Coming with username links")
                .font(UsernameStyle.font(UsernameStyle.bodyFace, UsernameStyle.captionSize))
                .foregroundStyle(UsernameStyle.captionForeground)
                .accessibilityIdentifier("username-reset-footnote")
            Button {
                model.isConfirmingDelete = true
            } label: {
                Text("Delete username")
                    .font(UsernameStyle.font(UsernameStyle.footerButtonFace, UsernameStyle.bodySize))
                    .foregroundStyle(UsernameStyle.deleteText)
                    .frame(maxWidth: .infinity, minHeight: UsernameStyle.footerButtonHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .disabled(model.isWorking)
            .accessibilityIdentifier("username-delete")
        }
    }
}

/// The QR tile: the `onAccent` symbol (`UsernameQRCode`, error correction M) inset on the `text`-colored square, as the
/// artboard draws it. Rendered from `link` only, so it is recomputed only when the link changes.
private struct UsernameQRTile: View {
    let link: String

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: UsernameStyle.qrCornerRadius, style: .continuous)
                .fill(UsernameStyle.qrTile)
            if let symbol = UsernameQRCode.image(for: link) {
                Image(decorative: symbol, scale: 1)
                    .renderingMode(.template)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(UsernameStyle.qrModules)
                    .padding(UsernameStyle.qrInset)
            }
        }
        .frame(width: UsernameStyle.qrSize, height: UsernameStyle.qrSize)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("QR code for your username link")
        .accessibilityAddTraits(.isImage)
        .accessibilityIdentifier("username-qr")
    }
}
