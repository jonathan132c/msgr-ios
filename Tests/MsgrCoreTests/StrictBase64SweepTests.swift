import Foundation
@testable import MsgrCore
import XCTest

/// MSGR-11.239-IOS: the device-linking contract's strict base64 reading lives in ONE place, `StrictBase64`. A source
/// sweep (the TokensSweepTests style) fails when a second canonical decoder or a second base64url alphabet appears
/// anywhere in Sources, so the frame, plaintext and QR readers cannot drift apart again; the unit cases pin its rules.
final class StrictBase64SweepTests: XCTestCase {
    private static let owner = "Sources/MsgrCore/StrictBase64.swift"
    /// The canonical re-encode comparison of a strict decoder.
    private static let decoderMarker = "base64EncodedString() =="
    /// The base64url alphabet's switch arm.
    private static let alphabetMarker = #"case "A" ... "Z", "a" ... "z", "0" ... "9", "-", "_""#

    private static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    /// Every `path:line` in Sources/**/*.swift whose line contains `marker`.
    private func hits(of marker: String) throws -> [String] {
        let root = Self.repositoryRoot
        let walker = try XCTUnwrap(
            FileManager.default.enumerator(at: root.appendingPathComponent("Sources"), includingPropertiesForKeys: nil)
        )
        var found: [String] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            let relative = String(url.path.dropFirst(root.path.count + 1))
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            for (index, line) in lines.enumerated() where line.contains(marker) {
                found.append("\(relative):\(index + 1)")
            }
        }
        return found.sorted()
    }

    private func assertOnlyTheOwner(_ marker: String, _ what: String) throws {
        let files = try hits(of: marker).map { String($0.split(separator: ":")[0]) }
        XCTAssertEqual(files, [Self.owner], "exactly one \(what), in \(Self.owner)")
    }

    func testThereIsOneCanonicalBase64Decoder() throws {
        try assertOnlyTheOwner(Self.decoderMarker, "canonical base64 decoder")
    }

    func testThereIsOneBase64URLAlphabet() throws {
        try assertOnlyTheOwner(Self.alphabetMarker, "base64url alphabet switch")
    }

    func testTheSweepSeesTheTree() throws {
        let found = try hits(of: "import Foundation")
        XCTAssertFalse(found.isEmpty, "the walk found no sources: the sweep proves nothing")
    }

    func testCanonicalDecodeAcceptsOnlyCanonicalPaddedBase64() {
        XCTAssertEqual(StrictBase64.canonicalDecode("AQID"), Data([1, 2, 3]))
        XCTAssertEqual(StrictBase64.canonicalDecode("AQI="), Data([1, 2]))
        XCTAssertNil(StrictBase64.canonicalDecode(""), "empty")
        XCTAssertNil(StrictBase64.canonicalDecode("AB=="), "non-zero trailing bits re-encode differently")
        XCTAssertNil(StrictBase64.canonicalDecode("AQI"), "missing padding")
        XCTAssertNil(StrictBase64.canonicalDecode("AQ-_"), "base64url is not standard base64")
        XCTAssertNil(StrictBase64.canonicalDecode(" AQID"), "a stray space")
    }

    func testIsBase64URLAcceptsOnlyTheUnpaddedAlphabet() {
        XCTAssertTrue(StrictBase64.isBase64URL("AZaz09-_"))
        XCTAssertFalse(StrictBase64.isBase64URL(""), "empty")
        XCTAssertFalse(StrictBase64.isBase64URL("a+b"))
        XCTAssertFalse(StrictBase64.isBase64URL("a/b"))
        XCTAssertFalse(StrictBase64.isBase64URL("ab=="))
        XCTAssertFalse(StrictBase64.isBase64URL("a b"))
    }
}
