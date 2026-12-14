import CoreGraphics

/// One blur area of Blur faces (MSGR-31.8-IOS): an entry of the review's ONE `CameraEditList`, never a second list.
///
/// - `rect` is a unit rectangle of the ROTATED picture (origin top-left) — the stroke and free-crop space — so an area
///   keeps covering the same part of the picture when the picture turns, and a crop never moves it.
/// - `origin` says where it came from: the on-device detector found it (`detected`) or the user dragged it (`drawn`).
public struct CameraBlurArea: Hashable, Sendable {
    public enum Origin: Hashable, Sendable {
        case detected
        case drawn
    }

    public let rect: CGRect
    public let origin: Origin

    public init(rect: CGRect, origin: Origin) {
        self.rect = rect
        self.origin = origin
    }

    /// The area clamped inside the picture; nil when it is smaller than `CameraEditList.minimumBlurFraction` on either
    /// side.
    var sanitized: CameraBlurArea? {
        let minX = min(max(rect.minX, 0), 1)
        let minY = min(max(rect.minY, 0), 1)
        let maxX = min(max(rect.maxX, 0), 1)
        let maxY = min(max(rect.maxY, 0), 1)
        let minimum = CameraEditList.minimumBlurFraction
        guard maxX - minX >= minimum, maxY - minY >= minimum else { return nil }
        return CameraBlurArea(rect: CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY), origin: origin)
    }

    /// A detected face's area: `grown` clamped inside the picture, with any side under the minimum grown to it around
    /// the visible part's centre and shifted (never shrunk) to stay inside — a small face is blurred, never dropped.
    /// Nil only for a degenerate box: not finite, empty, or entirely outside the picture.
    static func detected(grown: CGRect) -> CameraBlurArea? {
        guard grown.minX.isFinite, grown.minY.isFinite, grown.maxX.isFinite, grown.maxY.isFinite,
              grown.width > 0, grown.height > 0,
              let xAxis = detectedSpan(grown.minX, grown.maxX),
              let yAxis = detectedSpan(grown.minY, grown.maxY)
        else { return nil }
        let rect = CGRect(x: xAxis.start, y: yAxis.start, width: xAxis.length, height: yAxis.length)
        return CameraBlurArea(rect: rect, origin: .detected)
    }

    /// One axis of `detected(grown:)`: the span `low…high` clamped to 0…1, at least the minimum long.
    private static func detectedSpan(_ low: CGFloat, _ high: CGFloat) -> (start: CGFloat, length: CGFloat)? {
        let start = max(low, 0)
        let end = min(high, 1)
        guard end > start else { return nil }
        let minimum = CameraEditList.minimumBlurFraction
        guard end - start < minimum else { return (start, end - start) }
        return (min(max((start + end) / 2 - minimum / 2, 0), 1 - minimum), minimum)
    }

    /// The area on the picture turned 90° clockwise: (x, y, w, h) → (1 − maxY, x, h, w), the free crop's turn.
    var turnedClockwise: CameraBlurArea {
        CameraBlurArea(
            rect: CGRect(x: 1 - rect.maxY, y: rect.minX, width: rect.height, height: rect.width), origin: origin
        )
    }

    /// The area in whole pixels of a `width` × `height` picture: every pixel the unit rectangle touches (so it covers
    /// the box it was made from), never empty and never outside the picture.
    func pixelRect(width: Int, height: Int) -> CGRect {
        let left = min(max(Int((rect.minX * CGFloat(width)).rounded(.down)), 0), width - 1)
        let top = min(max(Int((rect.minY * CGFloat(height)).rounded(.down)), 0), height - 1)
        let right = min(max(Int((rect.maxX * CGFloat(width)).rounded(.up)), left + 1), width)
        let bottom = min(max(Int((rect.maxY * CGFloat(height)).rounded(.up)), top + 1), height)
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }
}

/// MSGR-31.8-IOS: Blur faces' entries in THE edit list, and the pure geometry that maps a drag or a tap on the review's
/// preview (the turned, cropped picture drawn in `fitted`) to and from the rotated picture's unit space.
public extension CameraEditList {
    /// A blur area is never smaller than this share of the picture on either side: a drawn one under it is dropped, a
    /// detected face's is grown to it (a small face is still a face to blur).
    static let minimumBlurFraction: CGFloat = 0.05
    /// The blur's Gaussian sigma as a share of the area's shorter side: strong enough that nothing inside is
    /// recognisable (the flattener never lets it fall below a few pixels).
    static let blurRadiusFraction: CGFloat = 0.25
    /// How far a detected face's box grows on each side, as a share of the box, so the blur also covers hair and ears.
    static let detectedFacePadding: CGFloat = 0.15

    /// Adds a blur area (clamped inside the picture). One smaller than the minimum is dropped.
    mutating func addBlurArea(_ area: CameraBlurArea) {
        guard let area = area.sanitized else { return }
        blurs.append(area)
    }

    /// Removes the area at `index`; nothing when there is none.
    mutating func removeBlurArea(at index: Int) {
        guard blurs.indices.contains(index) else { return }
        blurs.remove(at: index)
    }

    /// Adds one `detected` area per face box. Each box is a unit rectangle of the upright picture (the capture with its
    /// orientation applied, top-left origin), grown by `detectedFacePadding` and turned with the picture's CURRENT
    /// quarter turns, so a rotate that happened while the detector ran is honoured. A box whose grown side is under
    /// `minimumBlurFraction` is grown to it, never dropped; only a degenerate box (not finite, empty or outside the
    /// picture) is skipped. Returns how many areas were added.
    @discardableResult
    mutating func addDetectedFaces(_ boxes: [CGRect]) -> Int {
        var added = 0
        for box in boxes {
            guard box.width > 0, box.height > 0 else { continue }
            let grown = box.insetBy(
                dx: -box.width * Self.detectedFacePadding, dy: -box.height * Self.detectedFacePadding
            )
            guard var area = CameraBlurArea.detected(grown: grown) else { continue }
            for _ in 0 ..< quarterTurns {
                area = area.turnedClockwise
            }
            blurs.append(area)
            added += 1
        }
        return added
    }

    /// The area a drag from `start` to `end` (points over `fitted`, where the turned and cropped picture of a
    /// `pixelSize` capture is drawn) spans, in the rotated picture's unit space. Nil for a drag under the minimum.
    func blurArea(from start: CGPoint, to end: CGPoint, fitted: CGRect, pixelSize: CGSize) -> CameraBlurArea? {
        let first = unitPoint(fromView: start, fitted: fitted, pixelSize: pixelSize)
        let second = unitPoint(fromView: end, fitted: fitted, pixelSize: pixelSize)
        return CameraBlurArea(
            rect: CGRect(
                x: min(first.x, second.x), y: min(first.y, second.y),
                width: abs(first.x - second.x), height: abs(first.y - second.y)
            ),
            origin: .drawn
        ).sanitized
    }

    /// A drawn area centred on the visible picture (the crop), for VoiceOver's "Add blur area", which cannot drag.
    func centredBlurArea(pixelSize: CGSize) -> CameraBlurArea? {
        let crop = unitCropRect(for: rotatedSize(for: pixelSize))
        let width = crop.width * 0.4
        let height = crop.height * 0.4
        return CameraBlurArea(
            rect: CGRect(x: crop.midX - width / 2, y: crop.midY - height / 2, width: width, height: height),
            origin: .drawn
        ).sanitized
    }

    /// The index of the topmost (last added) area `point` (over `fitted`) lands in; nil on none.
    func blurAreaIndex(at point: CGPoint, fitted: CGRect, pixelSize: CGSize) -> Int? {
        let unit = unitPoint(fromView: point, fitted: fitted, pixelSize: pixelSize)
        return blurs.lastIndex { $0.rect.contains(unit) }
    }

    /// Where `area` is drawn in the view over `fitted` (the inverse of `blurArea(from:to:…)`); may reach past `fitted`
    /// where a crop cuts the area.
    func viewRect(of area: CameraBlurArea, fitted: CGRect, pixelSize: CGSize) -> CGRect {
        let rect = area.rect
        let near = viewPoint(fromUnit: CGPoint(x: rect.minX, y: rect.minY), fitted: fitted, pixelSize: pixelSize)
        let far = viewPoint(fromUnit: CGPoint(x: rect.maxX, y: rect.maxY), fitted: fitted, pixelSize: pixelSize)
        return CGRect(x: near.x, y: near.y, width: far.x - near.x, height: far.y - near.y)
    }

    /// Each area in whole pixels of the ROTATED picture of a `pixelSize` capture (origin top-left): exactly what the
    /// flattener blurs, never outside the picture.
    func resolvedBlurPixelRects(for pixelSize: CGSize) -> [CGRect] {
        let size = rotatedSize(for: pixelSize)
        let width = max(Int(size.width.rounded()), 1)
        let height = max(Int(size.height.rounded()), 1)
        return blurs.map { $0.pixelRect(width: width, height: height) }
    }
}
