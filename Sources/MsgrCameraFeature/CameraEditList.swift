import CoreGraphics

/// A crop of the review's capture (MSGR-31.16-IOS): the whole picture, one of the preset ratios, or a free rectangle.
/// A preset is centred and as large as the (rotated) picture allows, its long side along the picture's long side — a
/// portrait photo cropped to 4:3 is 3 wide by 4 tall. A free crop is a rectangle in unit coordinates of the rotated
/// picture (origin top-left), so it keeps covering the same part of the picture when the picture turns.
public enum CameraCrop: Hashable, Sendable {
    case original
    case square
    case fourThree
    case sixteenNine
    case free(CGRect)

    /// The presets the Crop and rotate panel offers, in order.
    public static let presets: [CameraCrop] = [.original, .square, .fourThree, .sixteenNine]

    /// A preset's long side over its short side; nil for the whole picture and a free crop.
    public var ratio: CGFloat? {
        switch self {
        case .square: 1
        case .fourThree: 4.0 / 3.0
        case .sixteenNine: 16.0 / 9.0
        case .original, .free: nil
        }
    }

    public var isFree: Bool {
        if case .free = self {
            return true
        }
        return false
    }
}

/// The ONE non-destructive edit list over a capture under review (MSGR-31.16-IOS): what the edit tools changed, kept in
/// memory only — never written to disk — and flattened into the picture only when Send is tapped
/// (`CameraEditFlattener`), before the shell's send pipeline strips its metadata and seals it. Back discards the
/// capture and, with its review, this list.
///
/// Later tools (Draw — MSGR-31.17-IOS's `strokes` —, Add text, Blur faces) add their own entries to THIS list and
/// their own pass to the same flattener; they never build a parallel pipeline. MSGR-31.18-IOS's Add text does: its
/// `texts` (CameraEditList+Text.swift) are drawn by the flattener's text pass (photo) or burned into the clip's frames
/// at Send (`CameraVideoBurner`). MSGR-31.8-IOS's Blur faces does: its `blurs` (CameraEditList+Blur.swift) are blurred
/// by the flattener's blur pass, before the strokes and the text, so ink and text stay sharp. The geometry here is
/// pure, so the review's preview and the flatten at Send resolve the same rectangle.
public struct CameraEditList: Hashable, Sendable {
    /// Clockwise quarter turns, 0…3.
    public private(set) var quarterTurns = 0
    /// The crop, applied to the rotated picture.
    public private(set) var crop: CameraCrop = .original
    /// MSGR-31.18-IOS: the text items over the EDITED picture (after the turn and the crop), in the order added.
    public internal(set) var texts: [CameraTextItem] = []

    /// A free crop is never smaller than this share of the picture on either side.
    public static let minimumFreeCropFraction: CGFloat = 0.05

    /// MSGR-31.17-IOS: Draw's strokes, oldest first, in unit coordinates of the ROTATED picture
    /// (CameraEditList+Draw.swift).
    public internal(set) var strokes: [CameraStroke] = []

    /// MSGR-31.8-IOS: Blur faces' areas, oldest first, in unit coordinates of the ROTATED picture
    /// (CameraEditList+Blur.swift).
    public internal(set) var blurs: [CameraBlurArea] = []

    public init(
        quarterTurns: Int = 0, crop: CameraCrop = .original, strokes: [CameraStroke] = [],
        blurs: [CameraBlurArea] = []
    ) {
        self.quarterTurns = Self.normalized(quarterTurns)
        self.crop = Self.clamped(crop)
        self.strokes = strokes.compactMap(\.sanitized)
        self.blurs = blurs.compactMap(\.sanitized)
    }

    /// True when nothing is edited: the capture is sent exactly as captured. A text item is an edit (MSGR-31.18-IOS),
    /// and so is a blur area (MSGR-31.8-IOS: forgetting it here would send a blur-only list's unblurred original).
    public var isIdentity: Bool {
        !hasGeometryEdits && strokes.isEmpty && texts.isEmpty && blurs.isEmpty
    }

    /// Whether the picture is turned or cropped (Crop and rotate's edits, which a clip never takes).
    public var hasGeometryEdits: Bool {
        quarterTurns != 0 || !resolvesToWholePicture
    }

    /// Turns the picture 90° clockwise. A free crop, every stroke and every blur area turn with it, so they still cover
    /// the same part of the picture.
    public mutating func rotateClockwise() {
        quarterTurns = Self.normalized(quarterTurns + 1)
        if case let .free(rect) = crop {
            crop = .free(CGRect(x: 1 - rect.maxY, y: rect.minX, width: rect.height, height: rect.width))
        }
        strokes = strokes.map(\.turnedClockwise)
        blurs = blurs.map(\.turnedClockwise)
    }

    /// Sets the crop (a free rectangle is clamped inside the picture and to the minimum size).
    public mutating func setCrop(_ crop: CameraCrop) {
        self.crop = Self.clamped(crop)
    }

    // MARK: Geometry

    /// The picture's size after the rotation.
    public func rotatedSize(for pixelSize: CGSize) -> CGSize {
        quarterTurns.isMultiple(of: 2) ? pixelSize : CGSize(width: pixelSize.height, height: pixelSize.width)
    }

    /// The crop in whole pixels of the ROTATED picture (origin top-left), never empty and never outside it.
    public func resolvedCropRect(for pixelSize: CGSize) -> CGRect {
        let size = rotatedSize(for: pixelSize)
        let width = max(size.width.rounded(), 1)
        let height = max(size.height.rounded(), 1)
        return integral(unitCropRect(for: size), width: width, height: height)
    }

    /// The flattened picture's size in pixels.
    public func outputPixelSize(for pixelSize: CGSize) -> CGSize {
        resolvedCropRect(for: pixelSize).size
    }

    /// The crop in unit coordinates of the rotated picture of `rotatedSize` (origin top-left): what the review's crop
    /// frame draws over the rotated preview.
    public func unitCropRect(for rotatedSize: CGSize) -> CGRect {
        switch crop {
        case .original:
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        case let .free(rect):
            return rect
        case .square, .fourThree, .sixteenNine:
            guard let ratio = crop.ratio, rotatedSize.width > 0, rotatedSize.height > 0 else {
                return CGRect(x: 0, y: 0, width: 1, height: 1)
            }
            return Self.centredUnitRect(ratio: ratio, in: rotatedSize)
        }
    }

    /// The largest rectangle a picture of `content` aspect fills inside `container`, centred: where a fitted preview is
    /// drawn, so a drag on the screen maps back to the picture.
    public static func fittedRect(content: CGSize, in container: CGRect) -> CGRect {
        guard content.width > 0, content.height > 0, container.width > 0, container.height > 0 else { return .zero }
        let scale = min(container.width / content.width, container.height / content.height)
        let size = CGSize(width: content.width * scale, height: content.height * scale)
        return CGRect(
            x: container.midX - size.width / 2, y: container.midY - size.height / 2,
            width: size.width, height: size.height
        )
    }

    /// The free crop a drag from `start` to `end` (points over `fitted`, the drawn picture) spans, in unit
    /// coordinates.
    public static func freeCrop(from start: CGPoint, to end: CGPoint, in fitted: CGRect) -> CameraCrop {
        guard fitted.width > 0, fitted.height > 0 else { return .original }
        func unit(_ point: CGPoint) -> CGPoint {
            CGPoint(
                x: min(max((point.x - fitted.minX) / fitted.width, 0), 1),
                y: min(max((point.y - fitted.minY) / fitted.height, 0), 1)
            )
        }
        let first = unit(start)
        let second = unit(end)
        return .free(CGRect(
            x: min(first.x, second.x), y: min(first.y, second.y),
            width: abs(first.x - second.x), height: abs(first.y - second.y)
        ))
    }

    // MARK: Private

    private var resolvesToWholePicture: Bool {
        switch crop {
        case .original: true
        case let .free(rect): rect == CGRect(x: 0, y: 0, width: 1, height: 1)
        case .square, .fourThree, .sixteenNine: false
        }
    }

    private static func normalized(_ turns: Int) -> Int {
        ((turns % 4) + 4) % 4
    }

    private static func clamped(_ crop: CameraCrop) -> CameraCrop {
        guard case let .free(rect) = crop else { return crop }
        let minimum = minimumFreeCropFraction
        let width = min(max(rect.width, minimum), 1)
        let height = min(max(rect.height, minimum), 1)
        let x = min(max(rect.minX, 0), 1 - width)
        let y = min(max(rect.minY, 0), 1 - height)
        return .free(CGRect(x: x, y: y, width: width, height: height))
    }

    /// A centred rectangle of `ratio` (long over short side, the long side along the picture's) in unit coordinates.
    private static func centredUnitRect(ratio: CGFloat, in size: CGSize) -> CGRect {
        let landscape = size.width >= size.height
        let target = landscape ? ratio : 1 / ratio
        let aspect = size.width / size.height
        let width = aspect > target ? size.height * target / size.width : 1
        let height = aspect > target ? 1 : size.width / target / size.height
        return CGRect(x: (1 - width) / 2, y: (1 - height) / 2, width: width, height: height)
    }

    /// `unit` scaled to a `width` × `height` picture and rounded to whole pixels inside it.
    private func integral(_ unit: CGRect, width: CGFloat, height: CGFloat) -> CGRect {
        let cropWidth = min(max((unit.width * width).rounded(), 1), width)
        let cropHeight = min(max((unit.height * height).rounded(), 1), height)
        let x = min(max((unit.minX * width).rounded(), 0), width - cropWidth)
        let y = min(max((unit.minY * height).rounded(), 0), height - cropHeight)
        return CGRect(x: x, y: y, width: cropWidth, height: cropHeight)
    }
}
