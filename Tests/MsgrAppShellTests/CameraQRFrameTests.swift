import Foundation
@testable import MsgrAppShell
import MsgrCore
import XCTest

/// MSGR-31.12-IOS (AC1): a `qr-*` camera fixture feeds its frame source a QR IMAGE, and the chip's code is what Core
/// Image decodes out of that picture — never a scripted string handed straight to the camera. (`swift test` has no
/// MSGR_BASE_URL, so the codes here are the fixture's formats spelled with a literal base.)
final class CameraQRFrameTests: XCTestCase {
    private let codes = [
        LinkingQRPayload.text(
            address: UITestCameraQRFixture.linkAddress,
            publicKey: Data([LinkingQRPayload.publicKeyType] + Array(repeating: 0x11, count: 32))
        ),
        "https://msgr.example/u/mara.42",
        "https://msgr.example/g/\(UITestCameraQRFixture.groupLinkId)",
        "https://msgr.example/g/\(UITestCameraQRFixture.expiredGroupLinkId)",
        "https://example.com/x",
    ]

    /// Every code the fixtures use renders to an image that decodes back to exactly that code.
    func testEachFixtureImageDecodesToItsCode() throws {
        for code in codes {
            let png = try XCTUnwrap(UITestCameraQRFrame.png(for: code), "\(code) rendered nothing")
            XCTAssertEqual(UITestCameraQRFrame.codes(in: png), [code])
        }
    }

    /// The fixture capture is handed the image (not the text) and its stream yields what was decoded from it.
    func testTheFixtureFrameSourceYieldsTheCodeDecodedFromItsImage() async throws {
        let code = "https://msgr.example/u/mara.42"
        let frame = try XCTUnwrap(UITestCameraQRFrame.png(for: code))
        XCTAssertNil(String(data: frame, encoding: .utf8), "the frame is image bytes, not the code's text")
        let capture = FixtureCameraCapture(backLenses: [.wide], qrFrame: frame)

        var stream = capture.qrCodes().makeAsyncIterator()
        let first = await stream.next()
        XCTAssertEqual(first, code)
    }

    /// An image with no QR code in it, or bytes that are no image, decode nothing.
    func testAFrameWithoutACodeDecodesNothing() {
        XCTAssertEqual(UITestCameraQRFrame.codes(in: UITestCameraFixture.photo), [])
        XCTAssertEqual(UITestCameraQRFrame.codes(in: Data("not an image".utf8)), [])
    }
}
