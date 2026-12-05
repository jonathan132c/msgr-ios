import CoreGraphics
import MsgrCore
import MsgrDesign
import SwiftUI

/// The review-and-send screen (MSGR-31.14-IOS, design/msgr/CameraSend.dc.html), replacing MSGR-31.2-IOS's placeholder
/// through `CameraScreenView`'s `review` slot: the capture fills the top of the screen above the 330 pt Send to sheet
/// (26 pt top corners); the top row has Back ("Retake") on the left and the edit toolbar's slot (MSGR-31.8-IOS) with
/// Close on the right; the options row above the sheet holds the "Add a message…" field. A clip plays muted in a loop.
///
/// It is the sensitive `.cameraReview` screen (the unsent capture). Every visual value goes through `CameraSendStyle`
/// (the top row through `CameraStyle`), every string through `CameraSendPresenter`; the sheet's text scales with
/// Dynamic Type, and the sheet grows with it up to `CameraSendStyle.sheetMaxFraction` of the screen.
public struct CameraSendReviewView: View {
    @Bindable private var model: CameraSendModel
    @ScaledMetric(relativeTo: .body) private var scaledSheetHeight: CGFloat = CameraSendStyle.sheetHeight
    /// The photo decoded once per capture (off the main actor), never per `body` evaluation.
    @State private var image: CGImage?

    public init(model: CameraSendModel) {
        self.model = model
    }

    public var body: some View {
        GeometryReader { proxy in
            let sheetHeight = min(scaledSheetHeight, proxy.size.height * CameraSendStyle.sheetMaxFraction)
            ZStack(alignment: .top) {
                CameraStyle.background
                capture
                    .frame(width: proxy.size.width, height: max(proxy.size.height - sheetHeight, 0))
                    .clipShape(UnevenRoundedRectangle(
                        bottomLeadingRadius: CameraSendStyle.captureCornerRadius,
                        bottomTrailingRadius: CameraSendStyle.captureCornerRadius
                    ))
                    .contentShape(Rectangle())
                    // A swipe down on the capture asks to discard, like Close (never on the scrolling sheet).
                    .cameraDismissSwipe { model.requestClose() }
                topRow
                    .padding(.horizontal, CameraStyle.edgeInset)
                    .padding(.top, CameraStyle.topOffset)
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    messageField
                        .padding(.horizontal, CameraStyle.edgeInset)
                        .padding(.bottom, CameraSendStyle.optionsGap)
                    CameraSendSheet(model: model)
                        .frame(height: sheetHeight)
                }
            }
        }
        .ignoresSafeArea(.container)
        .confirmationDialog(
            CameraSendPresenter.discardTitle(kind: model.capture.kind.media),
            isPresented: $model.isDiscardDialogPresented,
            titleVisibility: .visible
        ) {
            Button(CameraSendPresenter.discard, role: .destructive) {
                Task { await model.discard() }
            }
            Button(CameraSendPresenter.keepEditing, role: .cancel) { model.keepEditing() }
        }
        .task { await model.start() }
        .task(id: model.capture.fileURL) {
            guard model.capture.kind == .photo else { return }
            image = await CameraReviewImage.decodeOffMain(model.capture.data)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera-review")
        .msgrSensitiveScreen(.cameraReview)
    }

    @ViewBuilder
    private var capture: some View {
        switch model.capture.kind {
        case .photo:
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityElement()
                    .accessibilityLabel(CameraSendPresenter.captureLabel(kind: .photo))
                    .accessibilityAddTraits(.isImage)
                    .accessibilityValue("\(image.width)×\(image.height)")
                    .accessibilityIdentifier("camera-review-image")
            } else {
                Color.clear
            }
        case .video:
            CameraReviewPlayer(url: model.capture.fileURL)
                .accessibilityElement()
                .accessibilityLabel(CameraSendPresenter.captureLabel(kind: .video))
                .accessibilityValue(CameraReviewPlayback.review.accessibilityValue)
                .accessibilityIdentifier("camera-review-video")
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
            // The edit toolbar's slot (MSGR-31.8-IOS fills it); empty in this piece.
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(CameraSendPresenter.sheetTitle)
                    .font(CameraSendStyle.titleFont)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("camera-send-title")
                Spacer(minLength: CameraSendStyle.searchGap)
                Text(CameraSendPresenter.locationNote)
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
                            subtitle: CameraSendPresenter.myStorySubtitle,
                            initials: CameraSendPresenter.myStoryInitials,
                            tint: CameraSendStyle.myStoryTint,
                            checked: model.myStorySelected,
                            identifier: "camera-send-row-my-story",
                            action: model.toggleMyStory
                        )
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
            sendButton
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

    private var sendButton: some View {
        let enabled = model.canSend
        return Button { model.send() } label: {
            HStack(spacing: CameraSendStyle.buttonGap) {
                Text(model.sendLabel).font(CameraSendStyle.buttonFont)
                Image(systemName: "arrow.right")
                    .font(.system(size: CameraSendStyle.buttonIconSize, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(CameraSendStyle.sendInk(enabled: enabled))
            .frame(maxWidth: .infinity, minHeight: CameraSendStyle.buttonHeight)
            .msgrPressFill(
                CameraSendStyle.sendFill(enabled: enabled),
                in: RoundedRectangle(cornerRadius: CameraSendStyle.buttonCornerRadius)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(!enabled)
        .accessibilityLabel(model.sendLabel)
        .accessibilityIdentifier("camera-send-button")
    }
}

/// One recipient row: avatar tile, name and subtitle, and a 22 pt checkbox — exposed to VoiceOver as ONE checkbox (a
/// toggle) labelled with the name only, selected while checked.
struct CameraSendRow: View {
    let name: String
    let subtitle: String
    let initials: String
    let tint: MsgrAvatarTint
    let checked: Bool
    let identifier: String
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityAddTraits(checked ? [.isToggle, .isSelected] : [.isToggle])
        .accessibilityIdentifier(identifier)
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
