import CoreGraphics
import Foundation
import ImageIO
import MsgrDesign
import SwiftUI

/// MSGR-31.2-IOS's placeholder review: the capture filling the dark stage with Back (discard, back to the camera) and
/// Close — a photo, or (MSGR-31.4-IOS) a recorded clip's row with its length. It is the sensitive `.cameraReview`
/// screen (the unsent capture). The shell replaces it with MSGR-31.14-IOS's review-and-send screen
/// (`CameraScreenView.sendReview(seams:)`) through `CameraScreenView`'s `review` slot; it stays only as the slot's
/// default for a host without send seams.
public struct CameraReviewView: View {
    private let capture: CameraCapture?
    private let importFailed: Bool
    private let onBack: @MainActor () -> Void
    private let onClose: @MainActor () -> Void
    /// The capture decoded once per capture (off the main actor), never per `body` evaluation.
    @State private var image: CGImage?
    @State private var decodeFailed = false

    public init(
        capture: CameraCapture?,
        importFailed: Bool = false,
        onBack: @escaping @MainActor () -> Void,
        onClose: @escaping @MainActor () -> Void
    ) {
        self.capture = capture
        self.importFailed = importFailed
        self.onBack = onBack
        self.onClose = onClose
    }

    public var body: some View {
        ZStack(alignment: .top) {
            CameraStyle.background
            if case let .video(seconds)? = capture?.kind {
                // MSGR-31.4-IOS: the recorded clip, named with its length (MSGR-31.6-IOS plays it).
                VStack(spacing: CameraStyle.statusGap) {
                    CameraIcon(systemName: "video", size: CameraStyle.flipIconSize)
                    Text(CameraPresenter.reviewVideoValue(seconds: seconds))
                        .font(CameraStyle.timerFont)
                }
                .foregroundStyle(CameraStyle.ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(CameraPresenter.reviewVideoLabel)
                .accessibilityValue(CameraPresenter.reviewVideoValue(seconds: seconds))
                .accessibilityIdentifier("camera-review-video")
            } else if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityElement()
                    .accessibilityLabel(CameraPresenter.reviewImageLabel)
                    .accessibilityAddTraits(.isImage)
                    .accessibilityValue("\(image.width)×\(image.height)")
                    .accessibilityIdentifier("camera-review-image")
            } else {
                CameraPhotoPreviewStatus(phase: importFailed || decodeFailed ? .failed : .loading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        // A swipe down closes the sheet here too, as on the viewfinder (MSGR-11.216-IOS: review had no swipe).
        .cameraDismissSwipe(onClose)
        .task(id: capture?.fileURL) {
            guard let capture, capture.kind == .photo else { return }
            let decoded = await CameraReviewImage.decodeOffMain(capture.data)
            guard !Task.isCancelled else { return }
            image = decoded
            decodeFailed = decoded == nil
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("camera-review")
        .msgrSensitiveScreen(.cameraReview)
    }
}

/// Decodes the capture for display with ImageIO only (no UIKit, so it draws on macOS too); nothing is written. The
/// bitmap is a thumbnail no longer than `maxPixelSize` on its long edge (a screen's worth, never the full 12 MP), with
/// the EXIF orientation applied.
enum CameraReviewImage {
    /// The decoded bitmap's longest edge, in pixels: a full-screen photo on the largest phone, never more.
    static let maxPixelSize = 2048

    static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Decodes `data` once, off the main actor.
    static func decodeOffMain(_ data: Data) async -> CGImage? {
        await Task.detached { Decoded(image: decode(data)) }.value.image
    }

    /// Carries the immutable decoded bitmap back to the main actor.
    private struct Decoded: @unchecked Sendable {
        let image: CGImage?
    }
}
