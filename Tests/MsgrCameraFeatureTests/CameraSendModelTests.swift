import Foundation
@testable import MsgrCameraFeature
import XCTest

/// MSGR-31.14-IOS: the review-and-send model — the Send label and its disabled state (AC1), the local search that
/// never calls a seam (AC5), the discard question asked once per close and never on Back (AC4 / AC5), and the capture's
/// temporary directory left empty after Discard and after a send, with the photo library untouched (AC4).
@MainActor
final class CameraSendModelTests: XCTestCase {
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
        CameraSendRecipient(id: "c-union", title: "Tenants Union", groupMembers: 248),
        CameraSendRecipient(id: "c-dad", title: "Dad"),
    ]

    private struct Harness {
        let model: CameraSendModel
        let store: CameraCaptureStore
        let seams: RecordingSendSeams
        let events: EventLog
    }

    private func harness(kind: CameraCaptureKind = .photo) async throws -> Harness {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let capture = try store.write(Data("capture".utf8), kind: kind)
        let seams = RecordingSendSeams(recipients: Self.recipients)
        let events = EventLog()
        let model = CameraSendModel(
            destination: .chatList, capture: capture, seams: seams.seams, store: store,
            onBack: { events.append("back") }, onClose: { events.append("close") }, onSend: { events.append("send") }
        )
        await model.start()
        return Harness(model: model, store: store, seams: seams, events: events)
    }

    // MARK: AC1: the Send button

    func testSendIsDisabledWithNobodyAndReadsSendToNOnceChatsArePicked() async throws {
        let model = try await harness().model

        XCTAssertEqual(model.sendLabel, "Choose who to send to")
        XCTAssertFalse(model.canSend)
        model.toggle(Self.recipients[0])
        XCTAssertEqual(model.sendLabel, "Send to 1")
        model.toggle(Self.recipients[2])
        XCTAssertEqual(model.sendLabel, "Send to 2")
        XCTAssertTrue(model.canSend)
        model.toggleMyStory()
        XCTAssertEqual(model.sendLabel, "Send to 3", "My story counts as a destination")
        model.toggleMyStory()
        model.toggle(Self.recipients[0])
        model.toggle(Self.recipients[2])
        XCTAssertEqual(model.sendLabel, "Choose who to send to", "unpicking everyone disables Send again")
        XCTAssertFalse(model.canSend)
    }

    // MARK: AC5: the local search

    func testSearchFiltersTheSnapshotLocallyWithoutCallingASeam() async throws {
        let harness = try await harness()
        let model = harness.model
        let readsBefore = harness.seams.recipientReads

        model.query = "ma"
        XCTAssertEqual(model.visibleRecipients.map(\.id), ["c-mara"])
        XCTAssertFalse(model.showsMyStory, "My story does not match \"ma\"")
        model.query = "  UNION "
        XCTAssertEqual(model.visibleRecipients.map(\.id), ["c-union"], "case-insensitive, trimmed")
        model.query = "story"
        XCTAssertTrue(model.showsMyStory)
        XCTAssertEqual(model.visibleRecipients, [])
        model.query = ""
        XCTAssertEqual(model.visibleRecipients, Self.recipients)

        XCTAssertEqual(harness.seams.recipientReads, readsBefore, "typing read the recipients again")
        XCTAssertEqual(harness.seams.sent, [], "typing sent something")
    }

    func testTheFilterIsPure() {
        XCTAssertEqual(CameraSendFilter.filter(Self.recipients, query: "d").map(\.id), ["c-dad"])
        XCTAssertTrue(CameraSendFilter.matches("Zoë", query: "zoe"), "diacritic-insensitive")
        XCTAssertTrue(CameraSendFilter.matches("Anyone", query: "   "))
    }

    // MARK: AC4 / AC5: Close asks once, Back never asks

    func testCloseAsksOnceAndKeepEditingStays() async throws {
        let harness = try await harness()
        let model = harness.model

        model.requestClose()
        model.requestClose()
        XCTAssertTrue(model.isDiscardDialogPresented)
        XCTAssertEqual(model.discardPrompts, 1, "a second close while the question is up asked again")
        model.keepEditing()
        XCTAssertFalse(model.isDiscardDialogPresented)
        XCTAssertEqual(harness.events.entries, [], "Keep editing closed the review")
        XCTAssertEqual(captureFiles(in: harness.store).count, 1, "Keep editing deleted the capture")

        model.requestClose()
        XCTAssertEqual(model.discardPrompts, 2, "the next close attempt asks again")
    }

    func testBackReturnsToTheCameraWithoutADialog() async throws {
        let harness = try await harness()

        harness.model.back()

        XCTAssertFalse(harness.model.isDiscardDialogPresented)
        XCTAssertEqual(harness.model.discardPrompts, 0, "Back asked to discard")
        XCTAssertEqual(harness.events.entries, ["back"])
    }

    func testDiscardEmptiesTheTemporaryDirectoryThenCloses() async throws {
        let harness = try await harness()
        let library = CountingPhotoLibrary()
        let before = library.count
        harness.model.requestClose()

        await harness.model.discard()

        XCTAssertEqual(captureFiles(in: harness.store), [], "Discard left the capture in the temporary directory")
        XCTAssertEqual(harness.events.entries, ["close"])
        XCTAssertFalse(harness.model.isDiscardDialogPresented)
        XCTAssertEqual(library.count, before, "the photo library changed")
    }

    // MARK: AC2 / AC4: Send

    func testSendHandsOneRequestClosesAndEmptiesTheTemporaryDirectoryOnceItFinished() async throws {
        let harness = try await harness()
        let model = harness.model
        let library = CountingPhotoLibrary()
        let before = library.count
        model.toggle(Self.recipients[2])
        model.toggle(Self.recipients[0])
        model.toggleMyStory()
        model.caption = "  hi \n"

        model.send()

        XCTAssertEqual(
            harness.events.entries, ["send", "close"], "Send did not hand the capture off, then close to the chat list"
        )
        let task = try XCTUnwrap(model.sendTask, "Send started nothing")
        await task.value
        XCTAssertEqual(harness.seams.sent.count, 1, "one request for every destination")
        let request = try XCTUnwrap(harness.seams.sent.first)
        XCTAssertEqual(request.conversationIDs, ["c-mara", "c-dad"], "the chats in list order")
        XCTAssertTrue(request.myStory)
        XCTAssertEqual(request.caption, "hi")
        XCTAssertEqual(request.capture, model.capture)
        XCTAssertEqual(captureFiles(in: harness.store), [], "the capture outlived its send")
        XCTAssertEqual(library.count, before, "the photo library changed")

        model.send()
        XCTAssertEqual(harness.seams.sent.count, 1, "a second Send went out")
    }

    func testAFailedUploadKeepsTheCaptureFile() async throws {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let capture = try store.write(Data("capture".utf8))
        let events = EventLog()
        let recipients = Self.recipients
        let model = CameraSendModel(
            destination: .chatList, capture: capture,
            seams: CameraSendSeams(
                recipients: { recipients }, send: { _ in throw CameraCaptureError.unavailable }, hdDefault: { false }
            ),
            store: store, onBack: {}, onClose: { events.append("close") }, onSend: {}
        )
        await model.start()
        model.toggle(Self.recipients[0])

        model.send()
        await model.sendTask?.value

        XCTAssertEqual(events.entries, ["close"], "a failed upload still closes to the chat list")
        XCTAssertEqual(captureFiles(in: store).count, 1, "the capture was deleted although its upload failed")
    }

    func testAFailedStoryPostKeepsTheCaptureFile() async throws {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let capture = try store.write(Data("capture".utf8))
        let model = CameraSendModel(
            destination: .chatList, capture: capture,
            seams: CameraSendSeams(
                recipients: { [] }, send: { _ in CameraSendResult(storyFailed: true) }, hdDefault: { false }
            ),
            store: store, onBack: {}, onClose: {}, onSend: {}
        )
        await model.start()
        model.toggleMyStory()

        model.send()
        await model.sendTask?.value

        XCTAssertEqual(captureFiles(in: store).count, 1, "the capture was deleted although its story post failed")
    }

    func testAPostedStoryDeletesTheCaptureFile() async throws {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let capture = try store.write(Data("capture".utf8))
        let model = CameraSendModel(
            destination: .chatList, capture: capture,
            seams: CameraSendSeams(
                recipients: { [] }, send: { _ in CameraSendResult(storyFailed: false) }, hdDefault: { false }
            ),
            store: store, onBack: {}, onClose: {}, onSend: {}
        )
        await model.start()
        model.toggleMyStory()

        model.send()
        await model.sendTask?.value

        XCTAssertEqual(captureFiles(in: store), [], "the capture outlived its posted story")
    }

    func testABlankCaptionIsNone() async throws {
        let harness = try await harness()
        harness.model.toggle(Self.recipients[0])
        harness.model.caption = "   "

        harness.model.send()
        await harness.model.sendTask?.value

        XCTAssertNil(harness.seams.sent.first?.caption)
    }

    func testAFailedRecipientReadListsOnlyMyStory() async throws {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let capture = try store.write(Data([1]))
        let model = CameraSendModel(
            destination: .chatList, capture: capture,
            seams: CameraSendSeams(
                recipients: { throw CameraCaptureError.unavailable }, send: { _ in CameraSendResult() },
                hdDefault: { false }
            ),
            store: store, onBack: {}, onClose: {}, onSend: {}
        )

        await model.start()

        XCTAssertEqual(model.visibleRecipients, [])
        XCTAssertTrue(model.showsMyStory)
    }

    // MARK: MSGR-11.223-IOS: a failed read is not "no chats"

    func testAThrownRecipientReadSetsRecipientsFailedAndMyStoryStaysUsable() async throws {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let model = try CameraSendModel(
            destination: .chatList, capture: store.write(Data([1])),
            seams: CameraSendSeams(
                recipients: { throw CameraCaptureError.unavailable }, send: { _ in CameraSendResult() },
                hdDefault: { false }
            ),
            store: store, onBack: {}, onClose: {}, onSend: {}
        )

        await model.start()

        XCTAssertTrue(model.recipientsFailed, "a thrown read must be told apart from having no chats")
        XCTAssertEqual(model.visibleRecipients, [])
        model.toggleMyStory()
        XCTAssertTrue(model.myStoryChecked)
        XCTAssertTrue(model.canSend)
    }

    func testAnEmptyRecipientReadIsNotAFailure() async throws {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let model = try CameraSendModel(
            destination: .chatList, capture: store.write(Data([1])),
            seams: CameraSendSeams(recipients: { [] }, send: { _ in CameraSendResult() }, hdDefault: { false }),
            store: store, onBack: {}, onClose: {}, onSend: {}
        )

        await model.start()

        XCTAssertFalse(model.recipientsFailed, "no chats is not an error")
        XCTAssertEqual(model.visibleRecipients, [])
    }

    func testRetryAfterAFailedReadListsTheChatsAndClearsTheError() async throws {
        let store = try CameraCaptureStore(base: XCTUnwrap(base))
        let reads = FlakyRecipientReads(failures: 1, recipients: Self.recipients)
        let model = try CameraSendModel(
            destination: .chatList, capture: store.write(Data([1])),
            seams: CameraSendSeams(
                recipients: { try reads.next() }, send: { _ in CameraSendResult() }, hdDefault: { false }
            ),
            store: store, onBack: {}, onClose: {}, onSend: {}
        )
        await model.start()
        XCTAssertTrue(model.recipientsFailed)

        await model.retryRecipients()

        XCTAssertFalse(model.recipientsFailed)
        XCTAssertFalse(model.isLoadingRecipients)
        XCTAssertEqual(model.visibleRecipients, Self.recipients)
        XCTAssertEqual(reads.count, 2)
    }
}

/// A recipients read that throws for its first `failures` calls, then answers.
final class FlakyRecipientReads: @unchecked Sendable {
    private let lock = NSLock()
    private var failuresLeft: Int
    private var calls = 0
    private let list: [CameraSendRecipient]

    init(failures: Int, recipients: [CameraSendRecipient]) {
        failuresLeft = failures
        list = recipients
    }

    var count: Int {
        lock.withLock { calls }
    }

    func next() throws -> [CameraSendRecipient] {
        try lock.withLock {
            calls += 1
            guard failuresLeft == 0 else {
                failuresLeft -= 1
                throw CameraCaptureError.unavailable
            }
            return list
        }
    }
}

/// Records what the review asked of its seams.
final class RecordingSendSeams: @unchecked Sendable {
    private let lock = NSLock()
    private let list: [CameraSendRecipient]
    private let hd: Bool
    private var reads = 0
    private var requests: [CameraSendRequest] = []

    /// `hdDefault` is what the seam's `hdDefault()` answers (MSGR-31.6-IOS).
    init(recipients: [CameraSendRecipient], hdDefault: Bool = false) {
        list = recipients
        hd = hdDefault
    }

    var recipientReads: Int {
        lock.withLock { reads }
    }

    var sent: [CameraSendRequest] {
        lock.withLock { requests }
    }

    var seams: CameraSendSeams {
        CameraSendSeams(
            recipients: { [self] in
                lock.withLock {
                    reads += 1
                    return list
                }
            },
            send: { [self] request in
                lock.withLock { requests.append(request) }
                return CameraSendResult()
            },
            hdDefault: { [hd] in hd }
        )
    }
}

/// The review's Back / close callbacks, in order.
@MainActor
final class EventLog {
    private(set) var entries: [String] = []

    func append(_ entry: String) {
        entries.append(entry)
    }
}
