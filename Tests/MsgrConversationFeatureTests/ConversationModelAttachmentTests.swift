import Foundation
@testable import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-5.5-IOS: `ConversationModel`'s attachment behaviour over a real encrypted temp database seeded with the
/// Conversation artboard plus its view-once photo and voice note, a recording messaging fake, a fake local file access
/// and a fake recorder. Every wait is on the model's own observed change or the fake's recorded call, bounded.
@MainActor
final class ConversationModelAttachmentTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private var directory: URL?
    private var model: ConversationModel?
    private var seeded: (viewOnce: String, voice: String)?
    private var messages: MessageStore?
    private let messaging = RecordingMessaging()
    private let access = FakeAttachmentAccess()
    private let recorder = FakeRecorder(
        voice: RecordedVoice(url: URL(fileURLWithPath: "/tmp/voice.m4a"), durationMs: 4200, byteCount: 900)
    )

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationModelAttachmentTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let messages = MessageStore(database: database)
        self.messages = messages
        try ConversationFixture.seed(
            conversations: ConversationStore(database: database),
            messages: messages,
            calendar: Self.calendar
        )
        func file() -> AttachmentLocalFile {
            AttachmentLocalFile(fileID: UUID().uuidString, key: Data(count: 32), nonce: Data(count: 12))
        }
        seeded = try ConversationFixture.seedAttachments(
            messages: messages,
            calendar: Self.calendar,
            viewOncePhoto: file(),
            voice: file()
        )
        model = ConversationModel(
            conversationID: ConversationFixture.conversationID,
            makeStore: { messages },
            messaging: messaging,
            attachments: access,
            recorder: recorder,
            calendar: Self.calendar,
            locale: Locale(identifier: "en_GB")
        )
    }

    override func tearDown() async throws {
        model?.stop()
        model = nil
        messages = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func started() async throws -> ConversationModel {
        let model = try XCTUnwrap(model)
        model.start()
        await waitUntil("the seeded conversation loads") { model.phase == .ready && model.rows.count == 6 }
        return model
    }

    /// A second model over the same seeded database whose recorder is `recorder`.
    private func recordingModel(_ recorder: any VoiceRecording) throws -> ConversationModel {
        let messages = try XCTUnwrap(messages)
        return ConversationModel(
            conversationID: ConversationFixture.conversationID,
            makeStore: { messages },
            messaging: messaging,
            attachments: access,
            recorder: recorder,
            calendar: Self.calendar,
            locale: Locale(identifier: "en_GB")
        )
    }

    private func waitForCalls(_ description: String, _ condition: @escaping ([RecordingMessaging.Call]) -> Bool) async {
        let expectation = expectation(description: description)
        messaging.fulfill(expectation, when: condition)
        await fulfillment(of: [expectation], timeout: 1)
    }

    private static func draft(bytes: Int64, contentType: String = "image/jpeg") -> AttachmentDraft {
        AttachmentDraft(content: .data(Data([1])), contentType: contentType, fileName: "a.jpg", byteCount: bytes)
    }

    // MARK: - Rows

    func testTheSeededAttachmentsAreFormatted() async throws {
        let model = try await started()
        let ids = try XCTUnwrap(seeded)
        let viewOnce = try XCTUnwrap(model.rows.first { $0.id == ids.viewOnce })
        XCTAssertEqual(viewOnce.attachments.first?.kind, .viewOnce(openable: true))
        XCTAssertEqual(viewOnce.attachments.first?.label, "View-once photo")
        XCTAssertFalse(viewOnce.isQuotable, "a caption-less attachment cannot be quoted")
        let voice = try XCTUnwrap(model.rows.first { $0.id == ids.voice })
        XCTAssertEqual(voice.attachments.first?.kind, .voice(durationMs: 42000, waveform: nil))
        XCTAssertEqual(voice.attachments.first?.label, "Voice message, 0:42")
        XCTAssertTrue(voice.accessibilityLabel.hasPrefix("Voice message, 0:42, "), voice.accessibilityLabel)
    }

    func testStartingAsksForThePendingDownloadsOnce() async throws {
        _ = try await started()
        let fetched = expectation(description: "pending downloads fetched")
        messaging.fulfillOnFetch(fetched)
        await fulfillment(of: [fetched], timeout: 1)
        XCTAssertEqual(messaging.pendingFetches, [ConversationFixture.conversationID])
    }

    // MARK: - Sending

    func testAFileOverTheCapIsRefusedBeforeTheMessagingLayer() async throws {
        let model = try await started()
        model.pickAttachment(Self.draft(bytes: AttachmentLimits.maxCiphertextBytes))
        model.sendAttachment()

        XCTAssertEqual(model.attachmentNotice, "This file is too large")
        XCTAssertNil(model.attachmentDraft)
        XCTAssertFalse(messaging.calls.contains {
            if case .attachment = $0 {
                true
            } else {
                false
            }
        })
    }

    func testViewOnceIsSentForImagesOnly() async throws {
        let model = try await started()
        model.pickAttachment(Self.draft(bytes: 10))
        model.attachmentViewOnce = true
        model.sendAttachment()
        var expected = Self.draft(bytes: 10)
        expected.viewOnce = true
        await waitForCalls("the photo is sent view-once") { $0.contains(.attachment(expected)) }

        model.pickAttachment(Self.draft(bytes: 10, contentType: "application/pdf"))
        model.attachmentViewOnce = true
        model.sendAttachment()
        let file = Self.draft(bytes: 10, contentType: "application/pdf")
        await waitForCalls("the file is sent, not view-once") { $0.contains(.attachment(file)) }
    }

    func testARateLimitShowsItsRetryAfter() async throws {
        let model = try await started()
        messaging.failNextAttachment(with: AttachmentSendRefusal.rateLimited(retryAfter: 60))
        model.pickAttachment(Self.draft(bytes: 10))
        model.sendAttachment()
        await waitUntil("the rate-limit notice") {
            model.attachmentNotice == "Too many attachments. Try again in 60 s."
        }
        XCTAssertFalse(model.sendFailed)
    }

    func testAnyOtherFailureIsMessageNotSent() async throws {
        let model = try await started()
        messaging.failNextAttachment(with: AttachmentSendRefusal.failed)
        model.pickAttachment(Self.draft(bytes: 10))
        model.sendAttachment()
        await waitUntil("message not sent and photo progress clears") {
            model.sendFailed && model.attachmentActivity.sendingPhoto == nil && !model.attachmentActivity
                .showsSendingPhoto
        }
    }

    // MARK: - Voice

    func testHoldSlideAndReleaseRecordsAndSendsAVoiceMessage() async throws {
        let model = try await started()
        model.beginRecording()
        XCTAssertEqual(model.recording, .recording)
        model.lockRecording()
        XCTAssertEqual(model.recording, .locked)
        model.finishRecording()
        let voice = AttachmentDraft(
            content: .file(URL(fileURLWithPath: "/tmp/voice.m4a")),
            contentType: "audio/mp4",
            fileName: nil,
            byteCount: 900,
            durationMs: 4200
        )
        await waitForCalls("the voice message is sent") { $0.contains(.attachment(voice)) }
        await waitUntil("the recorder is idle again") { model.recording == .idle }
        XCTAssertEqual(recorder.recorded, ["start", "stop", "discard"], "the recording was not deleted after sending")
    }

    func testCancellingDiscardsTheRecording() async throws {
        let model = try await started()
        model.beginRecording()
        model.cancelRecording()
        XCTAssertEqual(model.recording, .idle)
        model.finishRecording()
        XCTAssertEqual(model.recording, .idle, "finishing after a cancel sent something")
    }

    /// A quick tap releases the record button while `start()` is still awaiting the microphone: the stop must wait for
    /// the start, so the recording that start produces is stopped rather than left capturing behind an idle UI.
    func testAReleaseBeforeStartCompletesStopsTheStartedRecording() async throws {
        let gated = GatedRecorder(voice: RecordedVoice(
            url: URL(fileURLWithPath: "/tmp/quick.m4a"),
            durationMs: 4200,
            byteCount: 900
        ))
        let quick = try recordingModel(gated)
        quick.beginRecording()
        quick.finishRecording()
        await fulfillment(of: [gated.startEntered], timeout: 1)
        gated.releaseStart()
        let both = expectation(description: "start and stop both ran")
        gated.fulfill(both) { $0.contains("start") && $0.contains("stop") }
        await fulfillment(of: [both], timeout: 1)
        await waitUntil("the recorder is idle again") { quick.recording == .idle }
        XCTAssertEqual(Array(gated.recorded.prefix(2)), ["start", "stop"], "stop ran before start completed")
        XCTAssertFalse(gated.isRunning, "the microphone was left recording")
    }

    /// The same race for a slide-away cancel: the cancel must wait for the start it cancels.
    func testACancelBeforeStartCompletesCancelsTheStartedRecording() async throws {
        let gated = GatedRecorder(voice: RecordedVoice(
            url: URL(fileURLWithPath: "/tmp/quick.m4a"),
            durationMs: 4200,
            byteCount: 900
        ))
        let quick = try recordingModel(gated)
        quick.beginRecording()
        quick.cancelRecording()
        XCTAssertEqual(quick.recording, .idle)
        await fulfillment(of: [gated.startEntered], timeout: 1)
        gated.releaseStart()
        let both = expectation(description: "start and cancel both ran")
        gated.fulfill(both) { $0.contains("start") && $0.contains("cancel") }
        await fulfillment(of: [both], timeout: 1)
        XCTAssertEqual(gated.recorded, ["start", "cancel"], "cancel ran before start completed")
        XCTAssertFalse(gated.isRunning, "the microphone was left recording")
    }

    func testTheSpeedChipCyclesPerMessage() async throws {
        let model = try await started()
        let voice = try XCTUnwrap(seeded).voice
        XCTAssertEqual(model.speed(for: voice), .normal)
        model.cycleSpeed(messageID: voice)
        XCTAssertEqual(model.speed(for: voice), .oneAndAHalf)
        model.cycleSpeed(messageID: voice)
        XCTAssertEqual(model.speed(for: voice), .double)
        model.cycleSpeed(messageID: voice)
        XCTAssertEqual(model.speed(for: voice), .normal)
        XCTAssertEqual(model.speed(for: "another"), .normal)
    }

    func testTheWaveformIsLoadedOnce() async throws {
        let model = try await started()
        let voice = try XCTUnwrap(seeded).voice
        XCTAssertNil(model.waveform(for: voice))
        model.loadWaveform(messageID: voice)
        await waitUntil("the bars arrive") { model.waveform(for: voice)?.count == 24 }
    }

    // MARK: - View once

    func testAViewOncePhotoIsConsumedAsItOpensAndShownOnce() async throws {
        let model = try await started()
        let id = try XCTUnwrap(seeded).viewOnce
        model.openViewOnce(messageID: id)
        await waitUntil("the viewer opens") { model.viewOnce?.messageID == id }
        XCTAssertEqual(model.viewOnce?.imageData, Data([1, 2, 3]))
        // Consumed while the viewer is still up: a process killed now cannot show it again.
        XCTAssertEqual(access.consumedMessages, [id])

        model.closeViewOnce()

        XCTAssertNil(model.viewOnce)
        XCTAssertEqual(access.consumedMessages, [id], "closing consumed it a second time")
    }

    func testOnlyAnOpenableViewOncePhotoOpens() async throws {
        let model = try await started()
        try model.openViewOnce(messageID: XCTUnwrap(seeded).voice)
        model.openViewOnce(messageID: "unknown")
        XCTAssertNil(model.viewOnce)
    }
}

extension ConversationModelAttachmentTests {
    func testPhotoSendRetainsProgressWhenItsPreviewIsDismissed() async throws {
        let model = try await started()
        let draft = Self.draft(bytes: 10)

        model.pickAttachment(draft)
        model.sendAttachment()
        XCTAssertEqual(model.attachmentPreviewDraft, draft)

        // Nothing suspends the main actor here: the send task cannot have completed yet.
        model.cancelAttachment()
        model.sendAttachment()
        XCTAssertNil(model.attachmentPreviewDraft)
        XCTAssertEqual(model.attachmentActivity.sendingPhoto, draft)

        await waitUntil("photo send progress clears") { model.attachmentActivity.sendingPhoto == nil }
        XCTAssertEqual(messaging.calls.filter { $0 == .attachment(draft) }.count, 1)
        XCTAssertFalse(model.sendFailed)
    }
}
