import MsgrCore
import XCTest

/// The attachment cap is the server's 100 MiB on the SEALED size: 1 MiB chunks, one 16-byte tag each, an empty input
/// being one chunk.
final class AttachmentLimitsTests: XCTestCase {
    func testTheConstantsAreTheContractsFigures() {
        XCTAssertEqual(AttachmentLimits.maxCiphertextBytes, 104_857_600)
        XCTAssertEqual(AttachmentLimits.chunkSize, 1_048_576)
        XCTAssertEqual(AttachmentLimits.tagSize, 16)
        XCTAssertEqual(AttachmentLimits.maxImagePixel, 2048)
    }

    func testSealedSizeAddsOneTagPerChunk() {
        XCTAssertEqual(AttachmentLimits.sealedSize(plaintextCount: 0), 16, "an empty input is one empty chunk")
        XCTAssertEqual(AttachmentLimits.sealedSize(plaintextCount: 1), 17)
        XCTAssertEqual(AttachmentLimits.sealedSize(plaintextCount: 1_048_576), 1_048_592)
        XCTAssertEqual(AttachmentLimits.sealedSize(plaintextCount: 1_048_577), 1_048_609)
        XCTAssertEqual(AttachmentLimits.sealedSize(plaintextCount: 1_048_676), 1_048_708, "the contract vector")
        XCTAssertEqual(AttachmentLimits.chunkCount(plaintextCount: 3 * 1_048_576), 3)
    }

    func testTheCapAppliesToTheCiphertext() {
        // Exactly 100 MiB of plaintext seals to 100 MiB + 1 600 bytes: over the server's cap.
        XCTAssertFalse(AttachmentLimits.fits(plaintextCount: 104_857_600))
        let largest: Int64 = 104_857_600 - 16 * 100
        XCTAssertTrue(AttachmentLimits.fits(plaintextCount: largest))
        XCTAssertEqual(AttachmentLimits.sealedSize(plaintextCount: largest), 104_857_600)
        XCTAssertFalse(AttachmentLimits.fits(plaintextCount: largest + 1))
    }
}
