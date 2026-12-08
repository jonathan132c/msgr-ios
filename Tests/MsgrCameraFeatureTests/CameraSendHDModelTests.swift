import Foundation
@testable import MsgrCameraFeature
import MsgrDesign
import XCTest

/// MSGR-31.6-IOS: the review's HD option (design/msgr/CameraSend.dc.html) — it starts at the seam's server default
/// (`hdDefault`), a tap overrides it for THIS send only (the request carries it; nothing is stored, so the next
/// capture's review starts at the default again), and it never touches View once or My story; the strings, the
/// option's white-with-dark-ink fill and its 44 pt capsule are pinned.
@MainActor
final class CameraSendHDModelTests: XCTestCase {
    private var base: URL?

    override func setUp() async throws {
        base = try makeTemporaryBase()
    }

    override func tearDown() async throws {
        if let base {
            try? FileManager.default.removeItem(at: base)
        }
    }

    private static let recipients = [CameraSendRecipient(id: "c-mara", title: "Mara Okafor")]

    /// A review over seams whose `hdDefault()` answers `hdDefault`, counting how often it was read.
    private func review(
        hdDefault: Bool,
        seams: RecordingSendSeams? = nil
    ) async throws -> (model: CameraSendModel, seams: RecordingSendSeams) {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let recording = seams ?? RecordingSendSeams(recipients: Self.recipients, hdDefault: hdDefault)
        let model = try CameraSendModel(
            destination: .chatList, capture: store.write(Data("capture".utf8)), seams: recording.seams, store: store,
            onBack: {}, onClose: {}, onSend: {}
        )
        await model.start()
        return (model, recording)
    }

    // MARK: Model

    func testHDStartsOnWhenTheDefaultIsOn() async throws {
        let model = try await review(hdDefault: true).model

        XCTAssertTrue(model.hd, "a true hdDefault opened the review with HD off")
    }

    func testHDStartsOffWhenTheDefaultIsOff() async throws {
        let model = try await review(hdDefault: false).model

        XCTAssertFalse(model.hd)
    }

    func testTheSendCarriesHDAsTheDefaultSetIt() async throws {
        let (model, seams) = try await review(hdDefault: true)
        model.toggle(Self.recipients[0])

        model.send()
        await model.sendTask?.value

        XCTAssertEqual(seams.sent.first?.hd, true, "HD on did not reach the send")
    }

    func testATapOverridesTheDefaultForThisSend() async throws {
        let (model, seams) = try await review(hdDefault: true)
        model.toggle(Self.recipients[0])

        model.toggleHD()
        XCTAssertFalse(model.hd)
        model.send()
        await model.sendTask?.value

        XCTAssertEqual(seams.sent.first?.hd, false, "tapping HD off still sent the original resolution")
    }

    func testATapTurnsHDOnForThisSendWhenTheDefaultIsOff() async throws {
        let (model, seams) = try await review(hdDefault: false)
        model.toggle(Self.recipients[0])

        model.toggleHD()
        model.send()
        await model.sendTask?.value

        XCTAssertEqual(seams.sent.first?.hd, true)
    }

    /// AC1 "the next capture starts on again": the override is never written back — a new review over the SAME seams
    /// (the next capture) reads the default again.
    func testTheNextCaptureStartsAtTheDefaultAgain() async throws {
        let (first, seams) = try await review(hdDefault: true)
        first.toggleHD()
        XCTAssertFalse(first.hd)

        let next = try await review(hdDefault: true, seams: seams).model

        XCTAssertTrue(next.hd, "the previous capture's HD tap carried over to the next capture")
    }

    func testHDNeverChangesViewOnceOrMyStory() async throws {
        let model = try await review(hdDefault: true).model
        model.toggleMyStory()

        model.toggleHD()
        model.toggleHD()

        XCTAssertFalse(model.viewOnce)
        XCTAssertTrue(model.isMyStoryAvailable)
        XCTAssertTrue(model.myStoryChecked)
        model.toggleViewOnce()
        XCTAssertTrue(model.hd, "View once changed HD")
    }

    // MARK: Presenter

    func testTheHDStrings() {
        XCTAssertEqual(CameraSendPresenter.hdLabel(on: true), "High quality on")
        XCTAssertEqual(CameraSendPresenter.hdLabel(on: false), "High quality off")
        XCTAssertEqual(CameraSendPresenter.hdGlyph, "HD")
    }

    // MARK: Style (the artboard's `onPill(s.hd)` and the button's inline values)

    func testTheOptionIsWhiteWithDarkInkWhenOnAndTheDarkChipWhenOff() {
        XCTAssertEqual(CameraSendStyle.hdFill(on: true), MsgrColor.cameraPillSelected)
        XCTAssertEqual(CameraSendStyle.hdInk(on: true), MsgrColor.cameraPillSelectedInk)
        XCTAssertEqual(CameraSendStyle.hdFill(on: false), MsgrColor.cameraChip)
        XCTAssertEqual(CameraSendStyle.hdInk(on: false), MsgrColor.cameraInk)
    }

    func testTheOptionIsA44PointCapsule() {
        XCTAssertEqual(CameraSendStyle.hdHeight, 44)
        XCTAssertGreaterThanOrEqual(CameraSendStyle.hdHeight, MsgrMetric.minHitTarget)
        XCTAssertGreaterThanOrEqual(CameraSendStyle.hdMinWidth, MsgrMetric.minHitTarget)
        XCTAssertEqual(CameraSendStyle.hdPadding, 12)
        XCTAssertEqual(CameraSendStyle.hdCornerRadius, 22)
        XCTAssertEqual(MsgrMetric.cameraSendHDTextSize, 12)
    }
}
