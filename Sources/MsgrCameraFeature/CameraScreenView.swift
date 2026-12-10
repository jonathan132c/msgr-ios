import MsgrDesign
import SwiftUI

/// The full-screen camera (MSGR-31.2-IOS, design/msgr/Camera.dc.html), the chat list's Camera button's sheet: the
/// viewfinder above the fixed 188 pt control area (28 pt bottom corners), the top row, the status line and the zoom
/// pills — an always-dark stage in both appearances. It is the sensitive `.camera` screen; a capture's review is the
/// `review` slot (MSGR-31.14-IOS's `sendReview(seams:)` in the shell, the `.cameraReview` placeholder by default).
/// Denied access shows an in-screen message with
/// Open Settings and builds no viewfinder.
///
/// On a regular-width device in landscape (the tablet) it is a large centred sheet with the control area on its right
/// edge (`CameraStyle.layout`). Lifecycle (`open()` / `close()`) runs outside the sensitive host.
public struct CameraScreenView: View {
    private let model: CameraModel
    private let preview: CameraPreviewSurface?
    private let onClose: @MainActor () -> Void
    private let onOpenSettings: @MainActor () -> Void
    private let review: @MainActor (CameraModel, @escaping @MainActor () -> Void) -> AnyView
    private let onQRChip: @MainActor (CameraQRChip) -> Void
    private let onQRCopy: @MainActor (String) -> Void
    private let qrOpening: Bool
    private let pickerOverride: (@MainActor () -> Void)?
    private let photoLibraryOnly: Bool
    #if os(iOS)
        @State private var showsPhotoPicker = false
        @State private var pendingPickerPhoto: (UUID, CameraLibraryPhoto)?
        @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    /// `review` builds the review screen for a capture (`CameraReviewView` by default); its close action closes the
    /// sheet. MSGR-31.12-IOS: `onQRChip` is a msgr code chip's tap, `onQRCopy` a `.text` chip's Copy (both the shell's;
    /// by default they do nothing). MSGR-11.218-IOS: `qrOpening` is the shell's "still answering the chip's tap"
    /// (the chip is drawn disabled with a spinner meanwhile). MSGR-31.10-IOS: `pickerOverride`, when set, is what the
    /// photo picker button does instead of opening the system picker into this camera's review (the Stories entry
    /// hands it to the story composer's own picker); nil keeps the picker.
    public init(
        model: CameraModel,
        preview: CameraPreviewSurface?,
        onClose: @escaping @MainActor () -> Void,
        onOpenSettings: @escaping @MainActor () -> Void,
        onQRChip: @escaping @MainActor (CameraQRChip) -> Void = { _ in },
        onQRCopy: @escaping @MainActor (String) -> Void = { _ in },
        qrOpening: Bool = false,
        pickerOverride: (@MainActor () -> Void)? = nil,
        photoLibraryOnly: Bool = false,
        review: @escaping @MainActor (CameraModel, @escaping @MainActor () -> Void) -> AnyView
            = CameraScreenView.placeholderReview
    ) {
        self.model = model
        self.preview = preview
        self.onClose = onClose
        self.onOpenSettings = onOpenSettings
        self.onQRChip = onQRChip
        self.onQRCopy = onQRCopy
        self.qrOpening = qrOpening
        self.pickerOverride = pickerOverride
        self.photoLibraryOnly = photoLibraryOnly
        self.review = review
    }

    /// MSGR-31.2-IOS's placeholder review: the capture with Back (discard) and Close.
    public static func placeholderReview(
        _ model: CameraModel,
        _ close: @escaping @MainActor () -> Void
    ) -> AnyView {
        AnyView(CameraReviewView(
            capture: model.review, importFailed: model.photoImport == .failed,
            onBack: { model.backFromReview() }, onClose: close
        ))
    }

    /// MSGR-31.14-IOS's review-and-send screen for the `review` slot: Back ("Retake") returns to the camera through
    /// `backFromReview()`, Discard and Send close the sheet. One `CameraSendModel` per capture. MSGR-31.10-IOS:
    /// `destination` (no default) is where the camera was opened from — the chat list, a conversation or the Stories
    /// tab — and decides the review's recipients; the camera itself is the same for all three.
    public static func sendReview(
        seams: CameraSendSeams,
        destination: CameraSendDestination
    ) -> @MainActor (CameraModel, @escaping @MainActor () -> Void) -> AnyView {
        { model, close in
            AnyView(CameraSendReviewHost(camera: model, seams: seams, destination: destination, close: close))
        }
    }

    public var body: some View {
        cameraOrReview
            .environment(\.colorScheme, .dark)
            // The environment above darkens only SwiftUI's content; the status bar and the presentation behind the
            // secure container take the presentation's trait collection, set dark here in either system appearance, as
            // the call screen and the story viewer do.
            .preferredColorScheme(.dark)
            .task { await model.open(usingCamera: !photoLibraryOnly) }
            .onDisappear {
                Task { await model.close() }
            }
            // MSGR-11.218-IOS: the chip (and its spinner) outlives its linger while the shell is answering its tap.
            .onChange(of: qrOpening, initial: true) { _, opening in model.holdQRChip(opening) }
    }

    @ViewBuilder
    private var cameraOrReview: some View {
        if let identity = model.reviewIdentity {
            review(model, onClose)
                .id(identity)
            #if os(iOS)
                .task(id: pendingPickerPhoto?.0) { loadPickerPhoto() }
            #endif
        } else {
            camera.msgrSensitiveScreen(.camera)
        }
    }

    @ViewBuilder
    private var camera: some View {
        #if os(iOS)
            if photoLibraryOnly {
                CameraLibraryScreen(isPresented: true, onSelection: receivePickerPhoto)
            } else {
                stage
                    .allowsHitTesting(!showsPhotoPicker)
                    .accessibilityHidden(showsPhotoPicker)
                    .overlay {
                        if pickerOverride == nil {
                            // Mount the grid before the library button is tapped.
                            CameraLibraryScreen(isPresented: showsPhotoPicker, onSelection: receivePickerPhoto)
                                .opacity(showsPhotoPicker ? 1 : 0)
                                .allowsHitTesting(showsPhotoPicker)
                                .accessibilityHidden(!showsPhotoPicker)
                        }
                    }
            }
        #else
            stage
        #endif
    }

    private var stage: some View {
        GeometryReader { proxy in
            let layout = CameraStyle.layout(regularWidth: isRegularWidth, size: proxy.size)
            ZStack {
                CameraStyle.background
                switch layout {
                case .bottomControls:
                    phone(size: proxy.size)
                case let .trailingControls(sheetSize):
                    tablet(sheetSize: sheetSize)
                        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                }
                if model.isScreenFlashing {
                    CameraStyle.screenFlash.allowsHitTesting(false)
                }
            }
        }
        .ignoresSafeArea()
        .cameraDismissSwipe(onClose)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera-screen")
    }

    /// The phone layout, positioned as the artboard is (every offset measured from the screen's edges).
    private func phone(size: CGSize) -> some View {
        ZStack(alignment: .top) {
            viewfinderArea(
                shape: UnevenRoundedRectangle(
                    bottomLeadingRadius: CameraStyle.viewfinderCornerRadius,
                    bottomTrailingRadius: CameraStyle.viewfinderCornerRadius
                )
            )
            .frame(width: size.width, height: max(size.height - CameraStyle.controlAreaHeight, 0))
            .frame(maxHeight: .infinity, alignment: .top)
            overlays(width: size.width)
            if model.permission == .authorized {
                CameraZoomPills(model: model)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    // The chip's drawn bottom edge sits `zoomBottom` above the screen's (its hit row is taller).
                    .padding(.bottom, CameraStyle.zoomBottom - CameraStyle.zoomChipVerticalInset)
            }
            qrChip(maxWidth: size.width)
                .padding(.bottom, CameraStyle.qrChipBottom)
            CameraControlArea(model: model, vertical: false, onPickPhoto: pickPhoto)
                .frame(width: size.width, height: CameraStyle.controlAreaHeight)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .frame(width: size.width, height: size.height)
    }

    /// The tablet layout: the same pieces in a centred sheet, the control area a 188 pt column on its right edge.
    private func tablet(sheetSize: CGSize) -> some View {
        HStack(spacing: 0) {
            ZStack(alignment: .top) {
                viewfinderArea(
                    shape: UnevenRoundedRectangle(
                        bottomTrailingRadius: CameraStyle.viewfinderCornerRadius,
                        topTrailingRadius: CameraStyle.viewfinderCornerRadius
                    )
                )
                overlays(width: sheetSize.width - CameraStyle.controlAreaHeight)
                if model.permission == .authorized {
                    CameraZoomPills(model: model)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, CameraStyle.edgeInset)
                }
                qrChip(maxWidth: sheetSize.width - CameraStyle.controlAreaHeight)
                    .padding(.bottom, CameraStyle.qrChipTabletBottom)
            }
            CameraControlArea(model: model, vertical: true, onPickPhoto: pickPhoto)
                .frame(width: CameraStyle.controlAreaHeight)
        }
        .frame(width: sheetSize.width, height: sheetSize.height)
        .background(CameraStyle.background)
        .clipShape(RoundedRectangle(cornerRadius: CameraStyle.viewfinderCornerRadius))
        .accessibilityIdentifier("camera-tablet-sheet")
    }

    /// MSGR-31.12-IOS: the chip for the last decoded QR code, centred above the zoom pills (no wider than the stage
    /// minus its edge insets), while access is granted. Nothing is drawn without a code.
    @ViewBuilder
    private func qrChip(maxWidth: CGFloat) -> some View {
        if model.permission == .authorized, let chip = model.qrChip {
            CameraQRChipView(chip: chip, isOpening: qrOpening, onOpen: onQRChip, onCopy: onQRCopy)
                .frame(maxWidth: max(maxWidth - 2 * CameraStyle.edgeInset, 0))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }

    /// The viewfinder while access is granted; the denied message otherwise (never a black viewfinder).
    @ViewBuilder
    private func viewfinderArea(shape: UnevenRoundedRectangle) -> some View {
        switch model.permission {
        case .authorized:
            CameraViewfinder(model: model, preview: preview).clipShape(shape)
        case .denied:
            CameraDeniedMessage(onOpenSettings: onOpenSettings)
        case .notDetermined:
            CameraStyle.background
        }
    }

    /// The top row (54 pt from the top, 12 pt from the sides) and the status chip (110 pt from the top, centred).
    private func overlays(width: CGFloat) -> some View {
        ZStack(alignment: .top) {
            CameraTopRow(model: model, onClose: onClose)
                .padding(.horizontal, CameraStyle.edgeInset)
                .padding(.top, CameraStyle.topOffset)
            CameraStatusLine(model: model)
                .padding(.top, CameraStyle.statusTop)
        }
        .frame(width: width)
    }

    private func pickPhoto() {
        if let pickerOverride {
            pickerOverride()
        } else {
            #if os(iOS)
                showsPhotoPicker = true
            #endif
        }
    }

    #if os(iOS)
        private func receivePickerPhoto(_ selection: CameraLibraryPhoto?) {
            guard showsPhotoPicker || photoLibraryOnly else { return }
            if let selection, let id = model.preparePhotoImport() {
                pendingPickerPhoto = (id, selection)
            } else if photoLibraryOnly {
                onClose()
            }
            showsPhotoPicker = false
        }

        private func loadPickerPhoto() {
            guard let (id, selection) = pendingPickerPhoto else { return }
            pendingPickerPhoto = nil
            model.loadPhotoImport(id: id) { try await selection.loadImage() }
        }
    #endif

    private var isRegularWidth: Bool {
        #if os(iOS)
            horizontalSizeClass == .regular
        #else
            false
        #endif
    }
}

/// Holds one capture's `CameraSendModel` across the camera screen's re-renders.
struct CameraSendReviewHost: View {
    @State private var model: CameraSendModel
    private let camera: CameraModel

    init(
        camera: CameraModel,
        seams: CameraSendSeams,
        destination: CameraSendDestination,
        close: @escaping @MainActor () -> Void
    ) {
        self.camera = camera
        _model = State(initialValue: CameraSendModel(
            destination: destination, capture: camera.review, seams: seams, store: camera.store,
            onBack: { camera.backFromReview() }, onClose: close, onSend: { camera.handOffReview() }
        ))
    }

    var body: some View {
        CameraSendReviewView(model: model, importPhase: camera.photoImport, importedImage: camera.photoImportPreview)
            .onChange(of: camera.review?.fileURL, initial: true) { _, _ in
                model.capture = camera.review
            }
    }
}

/// Camera access denied or restricted: an in-screen message and Open Settings (the app's Settings page) in place of
/// the viewfinder (the artboard draws no denied state; it reuses the stage's ink and type).
struct CameraDeniedMessage: View {
    let onOpenSettings: @MainActor () -> Void

    var body: some View {
        VStack(spacing: CameraStyle.statusGap) {
            Spacer(minLength: 0)
            Text(CameraPresenter.deniedTitle)
                .font(CameraStyle.deniedTitleFont)
                .accessibilityIdentifier("camera-denied-title")
            Text(CameraPresenter.deniedMessage)
                .font(CameraStyle.deniedBodyFont)
                .foregroundStyle(CameraStyle.hint)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("camera-denied-message")
            Button(action: onOpenSettings) {
                Text(CameraPresenter.openSettings)
                    .font(CameraStyle.deniedTitleFont)
                    .foregroundStyle(CameraStyle.pillInk(selected: true))
                    .padding(.horizontal, CameraStyle.statusPadding)
                    .frame(minHeight: CameraStyle.pillHeight)
                    .cameraPressFill(CameraStyle.pillFill(selected: true), in: Capsule())
                    .frame(minWidth: CameraStyle.minHitTarget, minHeight: CameraStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .accessibilityIdentifier("camera-open-settings")
            .padding(.top, CameraStyle.modeTop)
            Spacer(minLength: 0)
        }
        .foregroundStyle(CameraStyle.ink)
        .padding(.horizontal, CameraStyle.captureRowInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
