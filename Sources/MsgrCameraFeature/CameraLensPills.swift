/// One zoom pill above the control area (design/msgr/Camera.dc.html `zooms`: `.5`, `1×`, `2`).
public struct CameraZoomPill: Equatable, Hashable, Sendable {
    /// The lens the pill selects.
    public let lens: CameraLens
    /// The zoom in the pills' terms (0.5, 1, 2).
    public let zoomFactor: Double
    /// The text drawn in the pill.
    public let title: String
    /// What VoiceOver reads: "Zoom 1×" and the same for each lens (the ticket's accessibility list).
    public let accessibilityLabel: String
    /// The pill's stable UI-test identifier (`camera-zoom-0.5`, `camera-zoom-1`, `camera-zoom-2`).
    public let identifier: String
}

/// MSGR-31.2-IOS: maps the lenses `AVCaptureDevice.DiscoverySession` found to the zoom pills, so the row shows only
/// the lenses the device has — a phone with only the wide and telephoto lenses has no `.5` pill (AC7). The wide lens is
/// the 1× pill every camera has, and it is the pill the camera opens on.
public enum CameraLensPills {
    /// The pill a lens maps to.
    public static func pill(for lens: CameraLens) -> CameraZoomPill {
        switch lens {
        case .ultraWide:
            CameraZoomPill(
                lens: lens, zoomFactor: 0.5, title: ".5", accessibilityLabel: "Zoom .5×", identifier: "camera-zoom-0.5"
            )
        case .wide:
            CameraZoomPill(
                lens: lens, zoomFactor: 1, title: "1×", accessibilityLabel: "Zoom 1×", identifier: "camera-zoom-1"
            )
        case .telephoto:
            CameraZoomPill(
                lens: lens, zoomFactor: 2, title: "2", accessibilityLabel: "Zoom 2×", identifier: "camera-zoom-2"
            )
        }
    }

    /// The pills for `lenses`, smallest zoom first, each lens once; the 1× pill is always present (it is the wide
    /// lens every camera position has, and the zoom the camera opens on).
    public static func pills(for lenses: [CameraLens]) -> [CameraZoomPill] {
        let present = Set(lenses).union([.wide])
        return CameraLens.allCases.filter(present.contains).map(pill(for:))
    }

    /// The pill shown checked at `zoomFactor`: the largest pill at or below it (so a pinch between 1× and 2 keeps 1×
    /// checked until it reaches 2), else the smallest.
    public static func selected(in pills: [CameraZoomPill], zoomFactor: Double) -> CameraZoomPill? {
        pills.last { $0.zoomFactor <= zoomFactor + 0.001 } ?? pills.first
    }

    /// The range a pinch zooms smoothly over: from the smallest pill to the largest, and at least up to
    /// `maximumDigitalZoom` so a camera with no telephoto still zooms.
    public static func zoomRange(for pills: [CameraZoomPill], maximumDigitalZoom: Double = 2) -> ClosedRange<Double> {
        let lower = pills.map(\.zoomFactor).min() ?? 1
        let upper = max(pills.map(\.zoomFactor).max() ?? 1, maximumDigitalZoom)
        return lower ... upper
    }
}
