import Foundation
@testable import MsgrCameraFeature
import MsgrDesign
import XCTest

/// MSGR-31.15-IOS: the review's View once option (design/msgr/CameraSend.dc.html) — off on open; while on, My story
/// cannot be picked, is never counted or sent, and reads "Not available for view-once"; the request carries the
/// toggle; the strings, the option's white-with-dark-ink fill and the 0.45 disabled row are pinned.
@MainActor
final class CameraSendViewOnceModelTests: XCTestCase {
    private var base: URL?

    override func setUp() async throws {
        base = try makeTemporaryBase()
    }

    override func tearDown() async throws {
        if let base {
            try? FileManager.default.removeItem(at: base)
        }
    }

    private static let recipients = [
        CameraSendRecipient(id: "c-mara", title: "Mara Okafor"),
        CameraSendRecipient(id: "c-dad", title: "Dad"),
    ]

    private func harness() async throws -> (model: CameraSendModel, seams: RecordingSendSeams) {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let capture = try store.write(Data("capture".utf8))
        let seams = RecordingSendSeams(recipients: Self.recipients)
        let model = CameraSendModel(
            destination: .chatList, capture: capture, seams: seams.seams, store: store,
            onBack: {}, onClose: {}, onSend: {}
        )
        await model.start()
        return (model, seams)
    }

    // MARK: Model

    func testViewOnceIsOffOnOpenAndMyStoryIsAvailable() async throws {
        let model = try await harness().model

        XCTAssertFalse(model.viewOnce)
        XCTAssertTrue(model.isMyStoryAvailable)
    }

    func testWhileViewOnceIsOnMyStoryCannotBePicked() async throws {
        let model = try await harness().model

        model.toggleViewOnce()
        model.toggleMyStory()

        XCTAssertTrue(model.viewOnce)
        XCTAssertFalse(model.isMyStoryAvailable)
        XCTAssertFalse(model.myStoryChecked, "a tap picked My story while View once is on")
        XCTAssertEqual(model.pickedCount, 0)
        XCTAssertFalse(model.canSend)
    }

    func testTurningViewOnceOnTakesAPickedMyStoryOutOfTheSendAndOffBringsItBack() async throws {
        let model = try await harness().model
        model.toggleMyStory()
        model.toggle(Self.recipients[0])
        XCTAssertEqual(model.sendLabel, "Send to 2")

        model.toggleViewOnce()
        XCTAssertFalse(model.myStoryChecked, "My story still reads checked while View once is on")
        XCTAssertEqual(model.sendLabel, "Send to 1", "My story is still counted while View once is on")

        model.toggleViewOnce()
        XCTAssertTrue(model.myStoryChecked, "turning View once off lost the My story pick")
        XCTAssertEqual(model.sendLabel, "Send to 2")
    }

    func testAViewOnceSendCarriesTheToggleAndNeverMyStory() async throws {
        let (model, seams) = try await harness()
        model.toggleMyStory()
        model.toggle(Self.recipients[0])
        model.toggle(Self.recipients[1])
        model.toggleViewOnce()

        model.send()
        await model.sendTask?.value

        let request = try XCTUnwrap(seams.sent.first)
        XCTAssertTrue(request.viewOnce, "the View once toggle did not reach the send")
        XCTAssertFalse(request.myStory, "a view-once send asked for My story")
        XCTAssertEqual(request.conversationIDs, ["c-mara", "c-dad"])
    }

    func testAnOrdinarySendIsNotViewOnce() async throws {
        let (model, seams) = try await harness()
        model.toggle(Self.recipients[0])

        model.send()
        await model.sendTask?.value

        XCTAssertEqual(seams.sent.first?.viewOnce, false)
    }

    // MARK: Presenter

    func testTheViewOnceStrings() {
        XCTAssertEqual(CameraSendPresenter.note(viewOnce: false), "Location data is removed")
        XCTAssertEqual(CameraSendPresenter.note(viewOnce: true), "View once: not available for stories")
        XCTAssertEqual(CameraSendPresenter.myStoryRowSubtitle(viewOnce: false), "Visible for 24 hours")
        XCTAssertEqual(CameraSendPresenter.myStoryRowSubtitle(viewOnce: true), "Not available for view-once")
        XCTAssertEqual(CameraSendPresenter.viewOnceLabel(on: true), "View once on")
        XCTAssertEqual(CameraSendPresenter.viewOnceLabel(on: false), "View once off")
        XCTAssertEqual(CameraSendPresenter.viewOnceGlyph, "1")
    }

    // MARK: Style (the artboard's `onPill` and `opacity` values)

    func testTheOptionIsWhiteWithDarkInkWhenOnAndTheDarkChipWhenOff() {
        XCTAssertEqual(CameraSendStyle.onceFill(on: true), MsgrColor.cameraPillSelected)
        XCTAssertEqual(CameraSendStyle.onceInk(on: true), MsgrColor.cameraPillSelectedInk)
        XCTAssertEqual(CameraSendStyle.onceFill(on: false), MsgrColor.cameraChip)
        XCTAssertEqual(CameraSendStyle.onceInk(on: false), MsgrColor.cameraInk)
        XCTAssertEqual(CameraSendStyle.onceSize, 44)
        XCTAssertEqual(CameraSendStyle.onceCornerRadius, 22)
        XCTAssertEqual(MsgrMetric.cameraSendOnceTextSize, 14)
        XCTAssertEqual(CameraSendStyle.optionsRowGap, 8)
    }

    func testAnUnavailableRowIsDrawnAt45PercentOpacity() {
        XCTAssertEqual(CameraSendStyle.rowOpacity(available: false), 0.45)
        XCTAssertEqual(CameraSendStyle.rowOpacity(available: true), 1)
    }
}
