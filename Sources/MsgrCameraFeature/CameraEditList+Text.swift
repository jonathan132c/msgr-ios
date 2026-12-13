import CoreGraphics
import Foundation
import MsgrDesign

/// One Add text item of the review's edit list (MSGR-31.18-IOS): a line of text over the EDITED picture (after its turn
/// and crop), placed by its centre in unit coordinates (origin top-left, kept inside the picture) and sized by a pinch
/// `scale` over the base size (`CameraTextLayout`). It is drawn in the display font (`MsgrFont.displayBold`) only when
/// Send flattens the photo or burns the clip; until then it lives in memory with the rest of the list.
public struct CameraTextItem: Hashable, Sendable, Identifiable {
    /// The smallest and largest pinch scale.
    public static let minimumScale = MsgrMetric.cameraSendEditTextMinScale
    public static let maximumScale = MsgrMetric.cameraSendEditTextMaxScale

    public let id: Int
    /// The text, trimmed of surrounding whitespace.
    public let text: String
    /// The centre in unit coordinates of the edited picture, each axis clamped to 0…1.
    public private(set) var center: CGPoint
    /// The pinch scale over the base size, clamped to `minimumScale`…`maximumScale`.
    public private(set) var scale: CGFloat

    public init(id: Int, text: String, center: CGPoint = CGPoint(x: 0.5, y: 0.5), scale: CGFloat = 1) {
        self.id = id
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.center = Self.clamped(center)
        self.scale = Self.clamped(scale)
    }

    mutating func move(to center: CGPoint) {
        self.center = Self.clamped(center)
    }

    mutating func resize(to scale: CGFloat) {
        self.scale = Self.clamped(scale)
    }

    // MSGR-11.260-IOS: only the CENTRE is clamped, on purpose. Text near an edge or scaled up can overhang the picture;
    // clamping its extent would need CoreText measurement in this model and would move text in the flatten and the
    // burn.
    // Send keeps the picture's own area only, so the live preview is clipped to the picture (`CameraEditTextOverlay`)
    // and shows exactly what is sent.
    static func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, 0), 1), y: min(max(point.y, 0), 1))
    }

    static func clamped(_ scale: CGFloat) -> CGFloat {
        min(max(scale, minimumScale), maximumScale)
    }
}

/// MSGR-31.18-IOS: Add text's entries in the ONE edit list. A blank text is refused; every change is clamped.
public extension CameraEditList {
    /// Adds `text` at the picture's centre at scale 1 and returns its id; nil (nothing added) for a blank text.
    @discardableResult
    mutating func addText(_ text: String) -> Int? {
        let id = (texts.map(\.id).max() ?? -1) + 1
        let item = CameraTextItem(id: id, text: text)
        guard !item.text.isEmpty else { return nil }
        texts.append(item)
        return id
    }

    /// Moves item `id` so its centre is at `center` (unit coordinates, clamped inside the picture).
    mutating func moveText(id: Int, to center: CGPoint) {
        guard let index = texts.firstIndex(where: { $0.id == id }) else { return }
        texts[index].move(to: center)
    }

    /// Sets item `id`'s pinch scale (clamped).
    mutating func scaleText(id: Int, to scale: CGFloat) {
        guard let index = texts.firstIndex(where: { $0.id == id }) else { return }
        texts[index].resize(to: scale)
    }
}

/// Where and how large a text item is drawn (MSGR-31.18-IOS), pure. The size follows the picture's SHORT side
/// (`MsgrMetric.cameraSendEditTextSize` on a `cameraSendEditTextReferenceWidth`-wide picture), so the review's preview
/// (points over the fitted picture), the 2048 px display decode and the full-resolution flatten all place the same
/// text at the same share of the picture.
public enum CameraTextLayout {
    /// The point size of a `scale` item on a picture of `pictureSize` (pixels or points alike).
    public static func fontSize(scale: CGFloat, pictureSize: CGSize) -> CGFloat {
        let short = min(pictureSize.width, pictureSize.height)
        return short * MsgrMetric.cameraSendEditTextSize / MsgrMetric.cameraSendEditTextReferenceWidth * scale
    }

    /// `item`'s point size on a picture of `pictureSize`.
    public static func fontSize(for item: CameraTextItem, pictureSize: CGSize) -> CGFloat {
        fontSize(scale: item.scale, pictureSize: pictureSize)
    }

    /// `item`'s centre on a picture of `pictureSize`, origin top-left.
    public static func pixelCenter(for item: CameraTextItem, pictureSize: CGSize) -> CGPoint {
        CGPoint(x: item.center.x * pictureSize.width, y: item.center.y * pictureSize.height)
    }

    /// The unit centre a drag of `translation` points moves `center` to, over the picture drawn at `fitted`.
    public static func movedCenter(from center: CGPoint, translation: CGSize, in fitted: CGRect) -> CGPoint {
        guard fitted.width > 0, fitted.height > 0 else { return center }
        return CameraTextItem.clamped(CGPoint(
            x: center.x + translation.width / fitted.width, y: center.y + translation.height / fitted.height
        ))
    }

    /// The scale a pinch of `magnification` makes of `scale` (clamped).
    public static func scaled(from scale: CGFloat, magnification: CGFloat) -> CGFloat {
        CameraTextItem.clamped(scale * magnification)
    }

    /// MSGR-11.260-IOS: the unit centre one VoiceOver Move action makes of `center` — `dx` / `dy` steps (each -1, 0 or
    /// 1) of `cameraSendEditTextNudge` of the picture — clamped inside the picture like a drag.
    public static func nudged(_ center: CGPoint, dx: CGFloat, dy: CGFloat) -> CGPoint {
        CameraTextItem.clamped(CGPoint(
            x: center.x + dx * MsgrMetric.cameraSendEditTextNudge, y: center.y + dy * MsgrMetric.cameraSendEditTextNudge
        ))
    }

    /// MSGR-11.260-IOS: the scale one VoiceOver adjust makes of `scale` — a step of `cameraSendEditTextScaleStep`
    /// larger or smaller, clamped like a pinch.
    public static func stepped(scale: CGFloat, larger: Bool) -> CGFloat {
        let step = MsgrMetric.cameraSendEditTextScaleStep
        return CameraTextItem.clamped(larger ? scale * step : scale / step)
    }
}
