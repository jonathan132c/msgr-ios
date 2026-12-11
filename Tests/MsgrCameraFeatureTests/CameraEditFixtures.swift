import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// MSGR-31.16-IOS: in-memory pictures for the edit-list and flatten tests — four solid quadrants (top-left red,
/// top-right green, bottom-left blue, bottom-right yellow), so where each colour lands proves a turn by pixel position,
/// never by the output's size or an orientation tag.
enum CameraEditFixture {
    enum Quadrant: Equatable, CustomStringConvertible {
        case red, green, blue, yellow, other

        var description: String {
            switch self {
            case .red: "red"
            case .green: "green"
            case .blue: "blue"
            case .yellow: "yellow"
            case .other: "other"
            }
        }
    }

    /// A `width` × `height` quadrant picture.
    static func image(width: Int, height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let halfWidth = CGFloat(width) / 2
        let halfHeight = CGFloat(height) / 2
        // CoreGraphics' origin is bottom-left: the top half is y ≥ halfHeight.
        let quadrants: [(CGRect, [CGFloat])] = [
            (CGRect(x: 0, y: halfHeight, width: halfWidth, height: halfHeight), [1, 0, 0]),
            (CGRect(x: halfWidth, y: halfHeight, width: halfWidth, height: halfHeight), [0, 1, 0]),
            (CGRect(x: 0, y: 0, width: halfWidth, height: halfHeight), [0, 0, 1]),
            (CGRect(x: halfWidth, y: 0, width: halfWidth, height: halfHeight), [1, 1, 0]),
        ]
        for (rect, color) in quadrants {
            context.setFillColor(red: color[0], green: color[1], blue: color[2], alpha: 1)
            context.fill(rect)
        }
        return try XCTUnwrap(context.makeImage())
    }

    /// The quadrant picture encoded as `type`, with optional image `properties` (an EXIF orientation, GPS…).
    static func encoded(
        width: Int, height: Int, type: UTType = .png, properties: [CFString: Any]? = nil
    ) throws -> Data {
        let output = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(output as CFMutableData, type.identifier as CFString, 1, nil)
        )
        try CGImageDestinationAddImage(destination, image(width: width, height: height), properties as CFDictionary?)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    /// `data` decoded as stored — no orientation applied — so a turn made only by an orientation tag shows unturned.
    static func decodedAsStored(_ data: Data) throws -> CGImage {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    /// The image properties of `data`'s first image.
    static func properties(_ data: Data) throws -> [CFString: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    /// The 8-bit red, green and blue of `image`'s pixel at (`x`, `y`), origin top-left, read through `space`.
    /// MSGR-11.238-IOS: the ONE pixel reader — `quadrant` reads DeviceRGB, the ink checks sRGB.
    static func rgb(
        of image: CGImage, x: Int, y: Int, space: CGColorSpace = CGColorSpaceCreateDeviceRGB()
    ) throws -> [Int] {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(drawn, "could not read the picture's pixels")
        let index = (y * width + x) * 4
        return [Int(pixels[index]), Int(pixels[index + 1]), Int(pixels[index + 2])]
    }

    /// The quadrant colour of `image`'s pixel at (`x`, `y`), origin top-left, within JPEG tolerance.
    static func quadrant(of image: CGImage, x: Int, y: Int) throws -> Quadrant {
        let pixel = try rgb(of: image, x: x, y: y)
        let (red, green, blue) = (pixel[0], pixel[1], pixel[2])
        func high(_ value: Int) -> Bool {
            value > 190
        }
        func low(_ value: Int) -> Bool {
            value < 70
        }
        switch (red, green, blue) {
        case let (r, g, b) where high(r) && low(g) && low(b): return .red
        case let (r, g, b) where low(r) && high(g) && low(b): return .green
        case let (r, g, b) where low(r) && low(g) && high(b): return .blue
        case let (r, g, b) where high(r) && high(g) && low(b): return .yellow
        default: return .other
        }
    }

    /// The four corners' quadrant colours, `inset` pixels in: top-left, top-right, bottom-right, bottom-left.
    static func corners(of image: CGImage, inset: Int = 4) throws -> [Quadrant] {
        let right = image.width - 1 - inset
        let bottom = image.height - 1 - inset
        return try [
            quadrant(of: image, x: inset, y: inset), quadrant(of: image, x: right, y: inset),
            quadrant(of: image, x: right, y: bottom), quadrant(of: image, x: inset, y: bottom),
        ]
    }
}
