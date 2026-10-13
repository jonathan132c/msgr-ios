import CoreImage
import Foundation
@testable import MsgrSettingsFeature
import XCTest

/// MSGR-4.9-IOS: the QR code is Core Image's generator at error correction M, and its payload is exactly the share
/// link string — decoded back with CIDetector on what the screen would render.
final class UsernameQRCodeTests: XCTestCase {
    private let link = "https://msgr.example/u/rowan.42"

    func testTheCorrectionLevelIsM() {
        XCTAssertEqual(UsernameQRCode.correctionLevel, "M")
    }

    func testTheSymbolIsAnOpaqueMaskOnClearScaledByTheFactor() throws {
        let one = try XCTUnwrap(UsernameQRCode.image(for: link, scale: 1))
        let eight = try XCTUnwrap(UsernameQRCode.image(for: link, scale: 8))

        XCTAssertEqual(eight.width, one.width * 8)
        XCTAssertEqual(eight.height, one.height * 8)
        XCTAssertNotEqual(eight.alphaInfo, .none, "the symbol must carry alpha so the tile color shows between modules")
    }

    func testThePayloadDecodesBackToTheLink() throws {
        let symbol = try XCTUnwrap(UsernameQRCode.image(for: link, scale: 8))
        // Lay the mask's modules black on white with a quiet zone, as the tile draws them, then read it back.
        let mask = CIImage(cgImage: symbol)
        let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: mask.extent)
        let modules = black.applyingFilter("CIBlendWithAlphaMask", parameters: [
            kCIInputBackgroundImageKey: CIImage.empty(),
            kCIInputMaskImageKey: mask,
        ])
        let page = mask.extent.insetBy(dx: -32, dy: -32)
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: page)
        let composed = modules.composited(over: white)

        let detector = try XCTUnwrap(CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: CIContext(),
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        ))
        let features = detector.features(in: composed).compactMap { $0 as? CIQRCodeFeature }

        XCTAssertEqual(features.count, 1)
        XCTAssertEqual(features.first?.messageString, link)
    }
}
