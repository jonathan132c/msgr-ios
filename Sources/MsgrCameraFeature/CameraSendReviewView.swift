import MsgrCore
import MsgrDesign
import SwiftUI

/// Shows the camera capture and its tools above the recipient sheet. Conversation entries use an inline Send button.
/// The edit toolbar offers Crop and rotate and Draw for a photo, and MSGR-31.18-IOS's Add text for a photo and a clip.
public struct CameraSendReviewView: View {
    @Bindable private var model: CameraSendModel
    private let importPhase: CameraPhotoImport
    private let importedImage: CGImage?
    @ScaledMetric(relativeTo: .body) private var scaledSheetHeight: CGFloat = CameraSendStyle.sheetHeight
    /// The photo decoded once per capture (off the main actor), never per `body` evaluation.
    @State private var capturedPhoto = CameraPhotoPreview.loading
    private var photo: CameraPhotoPreview {
        importedImage.map(CameraPhotoPreview.image) ?? capturedPhoto
    }

    /// MSGR-31.10-IOS: the measured height of the sheetless review's Send button with its bottom inset.
    @State private var sendAreaHeight: CGFloat = 0
    private var canSendCapture: Bool {
        importPhase != .loading && model.capture != nil && (model.capture?.kind != .photo || photo.isReady)
    }

    public init(model: CameraSendModel, importFailed: Bool = false) {
        self.init(model: model, importPhase: importFailed ? .failed : .idle, importedImage: nil)
    }

    init(model: CameraSendModel, importPhase: CameraPhotoImport, importedImage: CGImage?) {
        self.model = model
        self.importPhase = importPhase
        self.importedImage = importedImage
    }

    public var body: some View {
        GeometryReader { proxy in
            // A conversation entry uses the measured Send button area in place of the recipient sheet.
            let showsSheet = model.destination.showsSendToSheet
            let sheetHeight = showsSheet
                ? min(scaledSheetHeight, proxy.size.height * CameraSendStyle.sheetMaxFraction) : sendAreaHeight
            ZStack(alignment: .top) {
                CameraStyle.background
                capture
                    .frame(width: proxy.size.width, height: max(proxy.size.height - sheetHeight, 0))
                    .clipShape(UnevenRoundedRectangle(
                        bottomLeadingRadius: CameraSendStyle.captureCornerRadius,
                        bottomTrailingRadius: CameraSendStyle.captureCornerRadius
                    ))
                    .contentShape(Rectangle())
                    // Swipes ask to discard unless a tool or a text item owns the gesture (MSGR-31.18-IOS).
                    .cameraDismissSwipe {
                        if model.allowsDismissSwipe {
                            model.requestClose()
                        }
                    }
                VStack(spacing: CameraSendStyle.editPanelTop) {
                    topRow
                    if model.isActive(.cropRotate) {
                        CameraEditPanel(model: model)
                    } else if model.isActive(.draw) {
                        CameraDrawPanel(model: model)
                    }
                    if model.isActive(.addText) {
                        CameraEditTextPanel(model: model)
                    }
                }
                .padding(.horizontal, CameraStyle.edgeInset)
                .padding(.top, CameraStyle.topOffset)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    optionsRow
                        .padding(.horizontal, CameraStyle.edgeInset)
                        .padding(.bottom, CameraSendStyle.optionsGap)
                    if showsSheet {
                        CameraSendSheet(model: model, photoReady: canSendCapture)
                            .frame(height: sheetHeight)
                    } else {
                        CameraSendButton(model: model, photoReady: canSendCapture)
                            .padding(.horizontal, CameraSendStyle.sheetSidePadding)
                            .padding(.bottom, CameraSendStyle.sheetBottomPadding)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sendAreaHeight = $0 }
                    }
                }
            }
        }
        .modifier(CameraPhotoLoadingCover(
            isLoading: importPhase == .loading ||
                (photo.isLoading && importPhase != .failed && model.capture?.kind == .photo),
            title: importPhase == .loading ? CameraPresenter.removingPhotoMetadata : CameraPresenter.preparingPhoto
        ))
        .ignoresSafeArea(.container)
        .confirmationDialog(
            CameraSendPresenter.discardTitle(kind: model.capture?.kind.media ?? .photo),
            isPresented: $model.isDiscardDialogPresented,
            titleVisibility: .visible
        ) {
            Button(CameraSendPresenter.discard, role: .destructive) {
                Task { await model.discard() }
            }
            Button(CameraSendPresenter.keepEditing, role: .cancel) { model.keepEditing() }
        }
        .task { await model.start() }
        .task(id: model.capture?.fileURL) {
            guard importedImage == nil, let capture = model.capture, capture.kind == .photo else { return }
            let image = await CameraReviewImage.decodeOffMain(capture.data)
            guard !Task.isCancelled else { return }
            capturedPhoto = image.map(CameraPhotoPreview.image) ?? .failed
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera-review")
        .msgrSensitiveScreen(.cameraReview)
    }

    @ViewBuilder
    private var capture: some View {
        if let capture = model.capture, case .video = capture.kind {
            // MSGR-31.18-IOS: the clip plays under its text items (burned in only at Send).
            CameraReviewVideo(model: model, url: capture.fileURL)
        } else if case let .image(image) = photo {
            CameraEditedPhoto(model: model, image: image)
        } else if importPhase == .failed || photo.isFailed {
            CameraPhotoPreviewStatus(phase: .failed)
        } else {
            Color.clear
        }
    }

    private var topRow: some View {
        HStack(spacing: CameraStyle.topGap) {
            Button { model.back() } label: {
                CameraIcon(systemName: "chevron.left", size: CameraStyle.closeIconSize)
                    .frame(width: CameraStyle.buttonSize, height: CameraStyle.buttonSize)
                    .cameraChip(RoundedRectangle(cornerRadius: CameraStyle.chipCornerRadius))
            }
            .accessibilityLabel(CameraSendPresenter.backLabel)
            .accessibilityIdentifier("camera-review-back")
            Spacer(minLength: 0)
            // MSGR-31.16-IOS: the edit toolbar (MSGR-31.18-IOS: a clip's holds only Add text).
            if model.showsEditTools {
                // A photo's tools wait for its decode; a clip's Add text needs none.
                CameraEditToolbar(model: model).disabled(model.capture?.kind == .photo && !photo.isReady)
            }
            Button { model.requestClose() } label: {
                CameraIcon(systemName: "xmark", size: CameraStyle.closeIconSize)
                    .frame(width: CameraStyle.buttonSize, height: CameraStyle.buttonSize)
                    .cameraChip(RoundedRectangle(cornerRadius: CameraStyle.chipCornerRadius))
            }
            .accessibilityLabel(CameraSendPresenter.closeLabel)
            .accessibilityIdentifier("camera-review-close")
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .foregroundStyle(CameraStyle.ink)
    }

    /// The options row above the sheet: the message field, then View once (MSGR-31.15-IOS) and HD (MSGR-31.6-IOS).
    private var optionsRow: some View {
        HStack(spacing: CameraSendStyle.optionsRowGap) {
            messageField
            viewOnceButton
            hdButton
        }
    }

    /// HD (`camera-send-hd`): a 44 pt capsule reading "HD", white with dark ink while on; exposed as a toggle labelled
    /// "High quality on" / "High quality off".
    private var hdButton: some View {
        let on = model.hd
        return Button { model.toggleHD() } label: {
            Text(CameraSendPresenter.hdGlyph)
                .font(CameraSendStyle.hdFont)
                .foregroundStyle(CameraSendStyle.hdInk(on: on))
                .padding(.horizontal, CameraSendStyle.hdPadding)
                .frame(minWidth: CameraSendStyle.hdMinWidth)
                .frame(height: CameraSendStyle.hdHeight)
                .background(
                    CameraSendStyle.hdFill(on: on),
                    in: RoundedRectangle(cornerRadius: CameraSendStyle.hdCornerRadius)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .fixedSize()
        .accessibilityLabel(CameraSendPresenter.hdLabel(on: on))
        .accessibilityAddTraits(on ? [.isToggle, .isSelected] : [.isToggle])
        .accessibilityIdentifier("camera-send-hd")
    }

    /// View once (`camera-send-once`): a 44 pt circle reading "1", white with dark ink while on; exposed as a toggle
    /// labelled "View once on" / "View once off".
    private var viewOnceButton: some View {
        let on = model.viewOnce
        return Button { model.toggleViewOnce() } label: {
            Text(CameraSendPresenter.viewOnceGlyph)
                .font(CameraSendStyle.onceFont)
                .foregroundStyle(CameraSendStyle.onceInk(on: on))
                .frame(width: CameraSendStyle.onceSize, height: CameraSendStyle.onceSize)
                .background(
                    CameraSendStyle.onceFill(on: on),
                    in: RoundedRectangle(cornerRadius: CameraSendStyle.onceCornerRadius)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityLabel(CameraSendPresenter.viewOnceLabel(on: on))
        .accessibilityAddTraits(on ? [.isToggle, .isSelected] : [.isToggle])
        .accessibilityIdentifier("camera-send-once")
    }

    /// "Add a message…": the optional caption every picked chat (and My story) receives.
    private var messageField: some View {
        TextField(
            CameraSendPresenter.messageLabel,
            text: $model.caption,
            prompt: Text(CameraSendPresenter.messagePlaceholder).foregroundStyle(CameraSendStyle.fieldInk)
        )
        .font(CameraSendStyle.fieldFont)
        .foregroundStyle(CameraSendStyle.fieldInk)
        .padding(.horizontal, CameraSendStyle.fieldPadding)
        .frame(minHeight: CameraSendStyle.fieldHeight)
        .background(CameraSendStyle.fieldFill, in: RoundedRectangle(cornerRadius: CameraSendStyle.fieldCornerRadius))
        .accessibilityIdentifier("camera-send-caption")
    }
}

/// The Send to sheet: title and note, the local search, My story and the chats as checkboxes, and Send.
struct CameraSendSheet: View {
    @Bindable var model: CameraSendModel
    var photoReady = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(CameraSendPresenter.sheetTitle)
                    .font(CameraSendStyle.titleFont)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("camera-send-title")
                Spacer(minLength: CameraSendStyle.searchGap)
                Text(CameraSendPresenter.note(viewOnce: model.viewOnce))
                    .font(CameraSendStyle.noteFont)
                    .foregroundStyle(CameraSendStyle.muted)
                    .multilineTextAlignment(.trailing)
                    .accessibilityIdentifier("camera-send-note")
            }
            search.padding(.top, CameraSendStyle.searchTop)
            ScrollView {
                LazyVStack(spacing: 0) {
                    if model.showsMyStory {
                        CameraSendRow(
                            name: CameraSendPresenter.myStoryTitle,
                            subtitle: CameraSendPresenter.myStoryRowSubtitle(viewOnce: model.viewOnce),
                            initials: CameraSendPresenter.myStoryInitials,
                            tint: CameraSendStyle.myStoryTint,
                            checked: model.myStoryChecked,
                            identifier: "camera-send-row-my-story",
                            available: model.isMyStoryAvailable,
                            action: model.toggleMyStory
                        )
                    }
                    if model.recipientsFailed {
                        recipientsErrorRow
                    }
                    ForEach(Array(model.visibleRecipients.enumerated()), id: \.element.id) { index, recipient in
                        CameraSendRow(
                            name: recipient.title,
                            subtitle: CameraSendPresenter.subtitle(for: recipient),
                            initials: AvatarMonogram.initials(for: recipient.title),
                            tint: CameraSendStyle.tint(for: recipient.id),
                            checked: model.isSelected(recipient),
                            identifier: "camera-send-row-\(index)",
                            action: { model.toggle(recipient) }
                        )
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .padding(.top, CameraSendStyle.listTop)
            CameraSendButton(model: model, photoReady: photoReady)
        }
        .foregroundStyle(CameraSendStyle.text)
        .padding(.top, CameraSendStyle.sheetTopPadding)
        .padding(.horizontal, CameraSendStyle.sheetSidePadding)
        .padding(.bottom, CameraSendStyle.sheetBottomPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            CameraSendStyle.sheetFill,
            in: UnevenRoundedRectangle(
                topLeadingRadius: CameraSendStyle.sheetCornerRadius,
                topTrailingRadius: CameraSendStyle.sheetCornerRadius
            )
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera-send-sheet")
    }

    private var search: some View {
        HStack(spacing: CameraSendStyle.searchGap) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: CameraSendStyle.searchIconSize))
                .foregroundStyle(CameraSendStyle.muted)
                .accessibilityHidden(true)
            TextField(
                CameraSendPresenter.searchPlaceholder,
                text: $model.query,
                prompt: Text(CameraSendPresenter.searchPlaceholder).foregroundStyle(CameraSendStyle.muted)
            )
            .font(CameraSendStyle.searchFont)
            .autocorrectionDisabled()
            .accessibilityIdentifier("camera-send-search")
        }
        .padding(.horizontal, CameraSendStyle.searchPadding)
        .frame(minHeight: CameraSendStyle.searchHeight)
        .background(CameraSendStyle.searchFill, in: RoundedRectangle(cornerRadius: CameraSendStyle.searchCornerRadius))
    }

    /// MSGR-11.223-IOS: shown only while the recipients read failed — a muted "Couldn't load your chats." and a ≥ 44 pt
    /// Retry that reads them again, so a failure never looks like having no chats (My story stays usable).
    private var recipientsErrorRow: some View {
        HStack(spacing: CameraSendStyle.rowGap) {
            Text(CameraSendPresenter.recipientsUnavailable)
                .font(CameraSendStyle.rowSubtitleFont)
                .foregroundStyle(CameraSendStyle.muted)
                .accessibilityIdentifier("camera-send-recipients-error")
            Spacer(minLength: 0)
            Button {
                Task { await model.retryRecipients() }
            } label: {
                Text(CameraSendPresenter.recipientsRetry)
                    .font(CameraSendStyle.rowNameFont)
                    .foregroundStyle(CameraSendStyle.retryInk)
                    .frame(minWidth: CameraSendStyle.retryMinSize, minHeight: CameraSendStyle.retryMinSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .disabled(model.isLoadingRecipients)
            .accessibilityLabel(CameraSendPresenter.recipientsRetry)
            .accessibilityIdentifier("camera-send-recipients-retry")
        }
        .padding(.horizontal, CameraSendStyle.rowPadding)
        .frame(minHeight: CameraSendStyle.rowHeight)
    }
}

/// One recipient row: avatar tile, name and subtitle, and a 22 pt checkbox — exposed to VoiceOver as ONE checkbox (a
/// toggle) labelled with the name only, selected while checked. An unavailable row (My story while View once is on,
/// MSGR-31.15-IOS) is drawn at `CameraSendStyle.rowOpacity` and disabled, so it cannot be picked.
struct CameraSendRow: View {
    let name: String
    let subtitle: String
    let initials: String
    let tint: MsgrAvatarTint
    let checked: Bool
    let identifier: String
    var available = true
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: CameraSendStyle.rowGap) {
                Text(initials)
                    .font(CameraSendStyle.avatarFont)
                    .foregroundStyle(tint.foreground)
                    .frame(width: CameraSendStyle.avatarSize, height: CameraSendStyle.avatarSize)
                    .background(tint.background, in: RoundedRectangle(cornerRadius: CameraSendStyle.avatarCornerRadius))
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).font(CameraSendStyle.rowNameFont).foregroundStyle(CameraSendStyle.text)
                    Text(subtitle).font(CameraSendStyle.rowSubtitleFont).foregroundStyle(CameraSendStyle.muted)
                }
                Spacer(minLength: 0)
                checkbox
            }
            .padding(.horizontal, CameraSendStyle.rowPadding)
            .frame(minHeight: CameraSendStyle.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle())
        .opacity(CameraSendStyle.rowOpacity(available: available))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(available ? "" : subtitle)
        .accessibilityAddTraits(checked ? [.isToggle, .isSelected] : [.isToggle])
        .accessibilityIdentifier(identifier)
        // After the element is formed, so the one element VoiceOver and XCUITest see reads as not enabled.
        .disabled(!available)
    }

    @ViewBuilder
    private var checkbox: some View {
        let shape = Circle()
        if checked {
            Image(systemName: "checkmark")
                .font(.system(size: CameraSendStyle.checkSize, weight: .heavy))
                .foregroundStyle(CameraSendStyle.checkInk)
                .frame(width: CameraSendStyle.checkboxSize, height: CameraSendStyle.checkboxSize)
                .background(CameraSendStyle.checkboxFill, in: shape)
        } else {
            shape
                .strokeBorder(CameraSendStyle.checkboxRing, lineWidth: CameraSendStyle.checkboxBorderWidth)
                .frame(width: CameraSendStyle.checkboxSize, height: CameraSendStyle.checkboxSize)
        }
    }
}
