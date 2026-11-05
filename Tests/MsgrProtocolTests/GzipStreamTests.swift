import Foundation
@testable import MsgrProtocol
import XCTest

/// MSGR-9.4-IOS: the archive's gzip framing over Apple Compression's raw DEFLATE — a valid RFC 1952 member (magic,
/// method, CRC-32 and length trailer), round-tripping empty and multi-buffer inputs, fed in pieces, and refusing a
/// corrupt trailer or truncated body.
final class GzipStreamTests: XCTestCase {
    func testAnEmptyInputIsAValidMemberThatInflatesToNothing() throws {
        let gzipped = try GzipStream.compress(Data())
        XCTAssertEqual(Array(gzipped.prefix(4)), [0x1F, 0x8B, 0x08, 0x00])
        XCTAssertEqual(try GzipStream.decompress(gzipped), Data())
    }

    func testTheTrailerIsTheCRC32AndLengthOfTheInput() throws {
        // CRC-32 of "123456789" is the standard check value 0xCBF43926.
        let gzipped = try GzipStream.compress(Data("123456789".utf8))
        let trailer = Array(gzipped.suffix(8))
        XCTAssertEqual(trailer, [0x26, 0x39, 0xF4, 0xCB, 9, 0, 0, 0])
        XCTAssertEqual(try GzipStream.decompress(gzipped), Data("123456789".utf8))
    }

    func testALargeInputFedInPiecesRoundTripsThroughBoundedBuffers() throws {
        // Larger than several 64 KiB output buffers even compressed: pseudo-random bytes barely compress.
        var generator = SplitMix(seed: 42)
        let input = Data((0 ..< 700_000).map { _ in UInt8(truncatingIfNeeded: generator.next()) })
        let encoder = try GzipEncoder()
        var output = Data()
        var largestWrite = 0
        let sink: (Data) -> Void = { chunk in
            largestWrite = max(largestWrite, chunk.count)
            output.append(chunk)
        }
        var offset = 0
        while offset < input.count {
            let end = min(offset + 10000, input.count)
            encoder.write(input.subdata(in: offset ..< end), to: sink)
            offset = end
        }
        encoder.finish(to: sink)
        XCTAssertFalse(encoder.failed)
        XCTAssertLessThanOrEqual(largestWrite, GzipEncoder.bufferSize, "no output chunk exceeds the bounded buffer")
        XCTAssertEqual(try GzipStream.decompress(output), input)
    }

    func testACorruptTrailerOrTruncatedMemberIsRefused() throws {
        let gzipped = try GzipStream.compress(Data(repeating: 0x41, count: 5000))
        var corrupt = gzipped
        corrupt[corrupt.count - 6] ^= 0xFF
        XCTAssertThrowsError(try GzipStream.decompress(corrupt)) { error in
            XCTAssertEqual(error as? GzipError, .malformed)
        }
        XCTAssertThrowsError(try GzipStream.decompress(gzipped.prefix(gzipped.count - 12))) { error in
            XCTAssertEqual(error as? GzipError, .malformed)
        }
        XCTAssertThrowsError(try GzipStream.decompress(Data("not gzip at all, long enough".utf8)))
    }
}

/// A deterministic 64-bit generator for test inputs.
struct SplitMix {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
