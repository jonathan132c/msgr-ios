import Foundation
@testable import MsgrConversationFeature
import MsgrCore
import MsgrStorage
import XCTest

/// MSGR-2.7-IOS: the Verify screen's model over a recording seam. AC2: a matching scan shows `.match`; a payload one
/// byte off (or not a payload at all) shows `.mismatch`; neither ever calls `setVerified`.
@MainActor
final class SafetyNumberModelTests: XCTestCase {
    private static let digits = "300354477692869396892869876765458257569162576843440918079131"
    private static let scannable = Data((0 ..< 74).map { UInt8($0) })

    private func number(verified: Bool = false) throws -> SafetyNumber {
        try SafetyNumber(
            digits: XCTUnwrap(SafetyNumberDigits(Self.digits)),
            scannable: Self.scannable,
            isVerified: verified
        )
    }

    private func model(_ seam: RecordingSafetyNumbers) -> SafetyNumberModel {
        SafetyNumberModel(conversationID: "c1", name: "Mara Okafor", safetyNumbers: seam)
    }

    func testLoadShowsTwelveGroupsTheQRPayloadAndTheFlag() async throws {
        let model = try model(RecordingSafetyNumbers(number: number(verified: true)))
        XCTAssertEqual(model.phase, .loading)

        await model.load()

        XCTAssertEqual(model.phase, .ready)
        XCTAssertEqual(model.groups.count, 12)
        XCTAssertEqual(model.groups.first, "30035")
        XCTAssertEqual(SafetyNumberPresenter.lines(model.groups).map(\.count), [4, 4, 4])
        XCTAssertEqual(model.qrPayload, Self.scannable.base64EncodedString())
        XCTAssertEqual(SafetyNumberQRPayload.decode(model.qrPayload), Self.scannable)
        XCTAssertTrue(model.isVerified)
        XCTAssertNil(model.scanResult)
    }

    func testAPeerWithoutAKeyIsUnavailableAndOtherFailuresAreFailed() async throws {
        let missing = try model(RecordingSafetyNumbers(
            number: number(),
            loadError: MsgrStorageError.remoteIdentityMissing
        ))
        await missing.load()
        XCTAssertEqual(missing.phase, .unavailable)

        let broken = try model(RecordingSafetyNumbers(number: number(), loadError: MsgrStorageError.readFailed))
        await broken.load()
        XCTAssertEqual(broken.phase, .failed)
    }

    func testAMatchingScanIsAMatchAndNeverMarksVerified() async throws {
        let seam = try RecordingSafetyNumbers(number: number())
        let model = model(seam)
        await model.load()

        await model.scanned(text: SafetyNumberQRPayload.encode(Self.scannable))

        XCTAssertEqual(model.scanResult, .match)
        XCTAssertFalse(model.isVerified)
        XCTAssertFalse(seam.calls.contains {
            if case .setVerified = $0 {
                true
            } else {
                false
            }
        })
    }

    func testAOneByteDifferenceOrGarbageIsAMismatchAndNeverMarksVerified() async throws {
        let seam = try RecordingSafetyNumbers(number: number(verified: true))
        let model = model(seam)
        await model.load()
        var altered = Self.scannable
        altered[10] ^= 0x01

        await model.scanned(text: SafetyNumberQRPayload.encode(altered))
        XCTAssertEqual(model.scanResult, .mismatch)
        XCTAssertEqual(seam.calls.last, .compare(altered))

        await model.scanned(text: "https://example.com/not-a-safety-number")
        XCTAssertEqual(model.scanResult, .mismatch)
        XCTAssertEqual(seam.calls.last, .compare(altered), "an undecodable payload never reaches the seam")

        XCTAssertTrue(model.isVerified, "the flag is untouched")
        XCTAssertFalse(seam.calls.contains {
            if case .setVerified = $0 {
                true
            } else {
                false
            }
        })

        model.clearScanResult()
        XCTAssertNil(model.scanResult)
    }

    func testTheToggleWritesThroughTheSeamAndReloads() async throws {
        let seam = try RecordingSafetyNumbers(number: number())
        let model = model(seam)
        await model.load()

        await model.setVerified(true)
        XCTAssertTrue(model.isVerified)
        await model.setVerified(false)
        XCTAssertFalse(model.isVerified)

        XCTAssertEqual(seam.calls, [.load, .setVerified(true), .load, .setVerified(false), .load])
        XCTAssertFalse(model.writeFailed)
    }

    func testCopy() {
        XCTAssertEqual(SafetyNumberPresenter.title, "Verify safety number")
        XCTAssertEqual(SafetyNumberPresenter.markVerifiedTitle, "Mark as verified")
        XCTAssertEqual(
            SafetyNumberPresenter.explanation(name: "Mara Okafor"),
            // MSGR-18.5-IOS: the explanation names the displayed name (the nickname while one is set).
            "Compare this with Mara Okafor's screen, or scan their code, to confirm nobody is between you."
        )
        XCTAssertEqual(SafetyNumberPresenter.accessibilityLabel(["12345", "67890"]), "1 2 3 4 5, 6 7 8 9 0")
    }

    /// MSGR-11.21-IOS: the fallback layouts the view picks from when 4 groups per line do not fit.
    func testTheGridFallsBackToFewerGroupsPerLine() {
        let groups = (0 ..< 12).map { String(format: "%05d", $0) }
        XCTAssertEqual(SafetyNumberPresenter.lineWidths, [4, 3, 2, 1])
        XCTAssertEqual(SafetyNumberPresenter.lines(groups).map(\.count), [4, 4, 4], "the default stays 3 lines of 4")
        XCTAssertEqual(SafetyNumberPresenter.lines(groups, perLine: 3).map(\.count), [3, 3, 3, 3])
        XCTAssertEqual(SafetyNumberPresenter.lines(groups, perLine: 2).map(\.count), Array(repeating: 2, count: 6))
        XCTAssertEqual(SafetyNumberPresenter.lines(groups, perLine: 1).map(\.count), Array(repeating: 1, count: 12))
        XCTAssertEqual(SafetyNumberPresenter.lines(groups, perLine: 0).map(\.count), Array(repeating: 1, count: 12))
        for perLine in SafetyNumberPresenter.lineWidths {
            XCTAssertEqual(SafetyNumberPresenter.lines(groups, perLine: perLine).flatMap(\.self), groups)
        }
    }

    /// MSGR-11.21-IOS: VoiceOver hears a scan result that newly appears or changes, never a cleared or repeated one.
    func testTheScanResultIsAnnouncedWhenItAppears() {
        XCTAssertEqual(
            SafetyNumberPresenter.scanAnnouncement(previous: nil, current: .match),
            SafetyNumberPresenter.matchText
        )
        XCTAssertEqual(
            SafetyNumberPresenter.scanAnnouncement(previous: nil, current: .mismatch),
            SafetyNumberPresenter.mismatchText
        )
        XCTAssertEqual(
            SafetyNumberPresenter.scanAnnouncement(previous: .match, current: .mismatch),
            SafetyNumberPresenter.mismatchText
        )
        XCTAssertNil(SafetyNumberPresenter.scanAnnouncement(previous: .match, current: nil))
        XCTAssertNil(SafetyNumberPresenter.scanAnnouncement(previous: .match, current: .match))
        XCTAssertNil(SafetyNumberPresenter.scanAnnouncement(previous: nil, current: nil))
    }

    func testTheNoopSeamIsUnavailable() async {
        let model = SafetyNumberModel(conversationID: "c1", name: "Mara", safetyNumbers: NoopSafetyNumbers())
        await model.load()
        XCTAssertEqual(model.phase, .unavailable)
    }

    func testTheFixtureSeamComparesBytesAndKeepsTheFlag() async {
        let fixture = FixtureSafetyNumbers()
        let model = SafetyNumberModel(conversationID: "c1", name: "Mara", safetyNumbers: fixture)
        await model.load()
        XCTAssertEqual(model.groups.joined(), FixtureSafetyNumbers.digits)

        await model.scanned(text: SafetyNumberQRPayload.encode(FixtureSafetyNumbers.scannable))
        XCTAssertEqual(model.scanResult, .match)
        await model.setVerified(true)
        XCTAssertTrue(model.isVerified)
    }
}
