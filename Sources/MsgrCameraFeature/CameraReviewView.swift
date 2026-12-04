import CoreGraphics
import Foundation
import ImageIO
import MsgrDesign
import SwiftUI

/// MSGR-31.2-IOS's placeholder review: the capture filling the dark stage with Back (discard, back to the camera) and
/// Close. It is the sensitive `.cameraReview` screen (the unsent photo). MSGR-31.6-IOS replaces it through
/// `CameraScreenView`'s `review` slot, so the camera screen itself needs no rework.
public struct CameraReviewView: View {
    private let capture: CameraCapture
    private let onBack: @MainActor () -> Void
    private let onClose: @MainActor () -> Void

    public init(
        capture: CameraCapture,
        onBack: @escaping @MainActor () -> Void,
        onClose: @escaping @MainActor () -> Void
    ) {
        self.capture = capture
        self.onBack = onBack
        self.onClose = onClose
    }

    public var body: some View {
        ZStack(alignment: .top) {
            CameraStyle.background
            if let image = CameraReviewImage.decode(capture.data) {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityElement()
                    .accessibilityLabel(CameraPresenter.reviewImageLabel)
                    .accessibilityAddTraits(.isImage)
                    .accessibilityValue("\(image.width)×\(image.height)")
                    .accessibilityIdentifier("camera-review-image")
            }
            HStack(spacing: CameraStyle.topGap) {
                Button(action: onBack) {
                    CameraIcon(systemName: "chevron.left", size: CameraStyle.closeIconSize)
                        .frame(width: CameraStyle.buttonSize, height: CameraStyle.buttonSize)
                        .cameraChip(RoundedRectangle(cornerRadius: CameraStyle.chipCornerRadius))
                }
                .accessibilityLabel(CameraPresenter.reviewBackLabel)
                .accessibilityIdentifier("camera-review-back")
                Spacer(minLength: 0)
                Button(action: onClose) {
                    CameraIcon(systemName: "xmark", size: CameraStyle.closeIconSize)
                        .frame(width: CameraStyle.buttonSize, height: CameraStyle.buttonSize)
                        .cameraChip(RoundedRectangle(cornerRadius: CameraStyle.chipCornerRadius))
                }
                .accessibilityLabel(CameraPresenter.reviewCloseLabel)
                .accessibilityIdentifier("camera-review-close")
            }
            .buttonStyle(MsgrPressStyle(paintsLabel: false))
            .foregroundStyle(CameraStyle.ink)
            .padding(.horizontal, CameraStyle.edgeInset)
            .padding(.top, CameraStyle.topOffset)
        }
        .ignoresSafeArea()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera-review")
        .msgrSensitiveScreen(.cameraReview)
    }
}

/// Decodes the capture for display with ImageIO only (no UIKit, so it draws on macOS too); nothing is written.
enum CameraReviewImage {
    static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailWithTransform: true]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }
}
