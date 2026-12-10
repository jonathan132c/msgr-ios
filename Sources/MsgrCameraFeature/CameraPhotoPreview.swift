import CoreGraphics
import SwiftUI

enum CameraPhotoPreview {
    case loading
    case image(CGImage)
    case failed

    var isLoading: Bool {
        if case .loading = self {
            return true
        }
        return false
    }

    var isFailed: Bool {
        if case .failed = self {
            return true
        }
        return false
    }

    var isReady: Bool {
        if case .image = self {
            return true
        }
        return false
    }
}

struct CameraPhotoPreviewStatus: View {
    let phase: CameraPhotoPreview
    var loadingTitle = CameraPresenter.preparingPhoto

    var body: some View {
        VStack(spacing: CameraStyle.statusGap) {
            switch phase {
            case .loading:
                ProgressView()
                    .tint(CameraStyle.ink)
                    .accessibilityHidden(true)
                Text(loadingTitle)
            case .failed:
                Text(CameraPresenter.photoPreviewFailed)
            case .image:
                EmptyView()
            }
        }
        .font(CameraStyle.statusFont)
        .foregroundStyle(CameraStyle.ink)
        .multilineTextAlignment(.center)
        .padding(.horizontal, CameraStyle.edgeInset)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("camera-photo-preview-status")
    }
}

/// Blurs the review itself and draws the loading status above it.
struct CameraPhotoLoadingCover: ViewModifier {
    let isLoading: Bool
    let title: String
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let showsBlur = isLoading && !reduceTransparency
        content
            .compositingGroup()
            .blur(radius: showsBlur ? 1.5 : 0)
            .overlay {
                if isLoading {
                    ZStack {
                        if showsBlur {
                            CameraStyle.background.opacity(0.14)
                                .accessibilityHidden(true)
                        }
                        CameraPhotoPreviewStatus(phase: .loading, loadingTitle: title)
                            .padding(.vertical, CameraStyle.edgeInset)
                            .background(
                                CameraStyle.background.opacity(reduceTransparency ? 1 : 0.85),
                                in: RoundedRectangle(cornerRadius: CameraStyle.chipCornerRadius)
                            )
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                }
            }
    }
}
