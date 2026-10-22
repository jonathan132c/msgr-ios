import Foundation
@testable import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-5.13-IOS: the composer's card over the seeded conversation with a COUNTING Generate preview fake — nothing is
/// fetched without the tap or with the preference off; Remove cancels a running fetch (an explicit stop, not a
/// failure); a failure, a removal or a pending fetch sends the text alone; a loaded card goes with its own text only;
/// and a stored card renders from the snapshot under the untouched body. Every wait is on a signal.
@MainActor
final class ConversationModelLinkPreviewTests: XCTestCase {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar
    }()

    private static let link = "https://news.example/story?id=7"

    func testStopAndRestartOfferAnInterruptedPreviewWithoutAutomaticallyFetching() async throws {
        let model = try await started(previewsOn: true, holds: true)
        model.draft = "look \(Self.link)"
        model.generateLinkPreview()
        let fetching = expectation(description: "preview request started")
        messaging.linkPreviews.fulfill(fetching, whenFetches: 1)
        await fulfillment(of: [fetching], timeout: 5)
        model.stop()
        await waitForCancellations(1)
        model.start()
        await waitUntil("conversation restarted", timeout: 5) { model.phase == .ready }
        XCTAssertEqual(model.linkPreview, .idle)
        XCTAssertEqual(model.linkPreviewOfferURL?.absoluteString, Self.link)
        XCTAssertEqual(messaging.linkPreviews.fetches, 1, "returning to a screen must not fetch without Generate")
    }

    private static let card = LinkPreviewDraft(
        url: URL(fileURLWithPath: "/"),
        title: "Headline",
        description: "Summary",
        image: nil
    )

    private var directory: URL?
    private var messages: MessageStore?
    private var model: ConversationModel?
    private let messaging = RecordingMessaging()

    override func setUp() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationModelLinkPreviewTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
        let messages = MessageStore(database: database)
        try ConversationFixture.seed(
            conversations: ConversationStore(database: database),
            messages: messages,
            calendar: Self.calendar
        )
        self.messages = messages
        let calendar = Self.calendar
        model = ConversationModel(
            conversationID: ConversationFixture.conversationID,
            makeStore: { messages },
            messaging: messaging,
            now: { ConversationFixture.artboardNow(calendar: calendar) },
            calendar: calendar,
            locale: Locale(identifier: "en_GB"),
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) }
        )
    }

    override func tearDown() async throws {
        model?.stop()
        model = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func started(
        previewsOn: Bool,
        answer: LinkPreviewDraft? = ConversationModelLinkPreviewTests.card,
        holds: Bool = false
    ) async throws -> ConversationModel {
        messaging.linkPreviews.configure(enabled: previewsOn, answer: answer, holds: holds)
        let model = try XCTUnwrap(model)
        model.start()
        await waitUntil("the conversation loads", timeout: 5) { model.phase == .ready }
        if previewsOn {
            await waitUntil("the preference is read", timeout: 5) { model.linkPreviewsEnabled }
        }
        return model
    }

    private func waitForCancellations(_ count: Int) async {
        let cancelled = expectation(description: "\(count) fetch(es) cancelled")
        messaging.linkPreviews.fulfill(cancelled, whenCancellations: count)
        await fulfillment(of: [cancelled], timeout: 5)
    }

    private func waitForTexts(_ count: Int) async {
        let sent = expectation(description: "\(count) text(s) sent")
        // `@Sendable`: the recorder evaluates it on whatever thread records a call, so it must not inherit this
        // test's main-actor isolation (Swift 6 traps an isolated closure run off the main queue).
        messaging.fulfill(sent) { @Sendable calls in
            calls.filter {
                if case .text = $0 {
                    true
                } else {
                    false
                }
            }.count >= count
        }
        await fulfillment(of: [sent], timeout: 5)
    }

    func testGenerateIsOfferedOnlyForTheFirstHTTPSLinkAndFetchesOnlyOnTap() async throws {
        let model = try await started(previewsOn: true)
        model.draft = "see http://plain.example and \(Self.link) and https://second.example"

        XCTAssertEqual(model.linkPreviewOfferURL?.absoluteString, Self.link)
        XCTAssertEqual(messaging.linkPreviews.fetches, 0, "typing a link fetched it")

        model.generateLinkPreview()
        await waitUntil("the card loads", timeout: 5) { model.linkPreviewCard != nil }
        XCTAssertEqual(messaging.linkPreviews.fetches, 1)
        XCTAssertEqual(model.linkPreviewCard?.url.absoluteString, Self.link, "the card is pinned to the draft's link")
        XCTAssertEqual(model.linkPreviewCard?.hostname, "news.example")
        XCTAssertNil(model.linkPreviewOfferURL, "Generate is not offered again for a loaded card")
    }

    func testWithThePreferenceOffNothingIsOfferedAndNothingIsFetched() async throws {
        let model = try await started(previewsOn: false)
        model.draft = "look \(Self.link)"

        XCTAssertNil(model.linkPreviewOfferURL)
        model.generateLinkPreview()
        model.send()
        await waitForTexts(1)

        XCTAssertEqual(messaging.linkPreviews.fetches, 0, "a fetch ran with the preference off")
        XCTAssertEqual(messaging.sentLinkPreviews, [nil])
    }

    func testRemoveCancelsTheRunningFetchAndTheTextSendsAlone() async throws {
        let model = try await started(previewsOn: true, holds: true)
        model.draft = "look \(Self.link)"
        model.generateLinkPreview()
        let fetching = expectation(description: "the fetch started")
        messaging.linkPreviews.fulfill(fetching, whenFetches: 1)
        await fulfillment(of: [fetching], timeout: 5)
        try XCTAssertEqual(model.linkPreview, .loading(url: XCTUnwrap(URL(string: Self.link))))

        model.removeLinkPreview()

        await waitForCancellations(1)
        let removed = try LinkPreviewComposerState.removed(url: XCTUnwrap(URL(string: Self.link)))
        XCTAssertEqual(model.linkPreview, removed, "a stop, not a failure")
        XCTAssertNil(model.linkPreviewOfferURL, "a removed link is not offered again in this draft")
        model.send()
        await waitForTexts(1)
        XCTAssertEqual(messaging.sentLinkPreviews, [nil])
        XCTAssertEqual(messaging.linkPreviews.fetches, 1)
    }

    func testSendNeverWaitsForALoadingCard() async throws {
        let model = try await started(previewsOn: true, holds: true)
        model.draft = "look \(Self.link)"
        model.generateLinkPreview()
        let fetching = expectation(description: "the fetch started")
        messaging.linkPreviews.fulfill(fetching, whenFetches: 1)
        await fulfillment(of: [fetching], timeout: 5)

        model.send()
        await waitForTexts(1)

        XCTAssertEqual(messaging.sentLinkPreviews, [nil], "a loading card must never hold or join the send")
        XCTAssertEqual(model.linkPreview, .idle)
        await waitForCancellations(1)
    }

    func testAFailedFetchLeavesATextOnlySendAndCanBeRetried() async throws {
        let model = try await started(previewsOn: true, answer: nil)
        model.draft = "look \(Self.link)"
        model.generateLinkPreview()
        let failed = try LinkPreviewComposerState.failed(url: XCTUnwrap(URL(string: Self.link)))
        await waitUntil("the fetch fails", timeout: 5) { model.linkPreview == failed }
        XCTAssertEqual(model.linkPreviewOfferURL?.absoluteString, Self.link, "Generate is offered again after failing")

        model.send()
        await waitForTexts(1)
        XCTAssertEqual(messaging.sentLinkPreviews, [nil])
    }

    func testALoadedCardGoesWithItsTextAndADroppedLinkDropsIt() async throws {
        let model = try await started(previewsOn: true)
        model.draft = "look \(Self.link)"
        model.generateLinkPreview()
        await waitUntil("the card loads", timeout: 5) { model.linkPreviewCard != nil }

        model.send()
        await waitForTexts(1)
        XCTAssertEqual(messaging.sentLinkPreviews.first??.url.absoluteString, Self.link)
        XCTAssertEqual(messaging.sentLinkPreviews.first??.title, "Headline")

        model.draft = "another \(Self.link)"
        model.generateLinkPreview()
        await waitUntil("the second card loads", timeout: 5) { model.linkPreviewCard != nil }
        model.draft = "the link is gone"
        XCTAssertEqual(model.linkPreview, .idle, "a card whose link left the draft must not be sent")
        model.send()
        await waitForTexts(2)
        let secondPreview = try XCTUnwrap(messaging.sentLinkPreviews.last)
        XCTAssertNil(secondPreview)
    }

    func testAStoredCardRendersUnderTheUntouchedBody() async throws {
        let model = try await started(previewsOn: false)
        let messages = try XCTUnwrap(messages)
        let body = "Signed: \(Self.link)"
        _ = try messages.apply(
            .text(
                timestamp: 1,
                body: body,
                quote: nil,
                linkPreview: NewLinkPreview(url: Self.link, title: "Headline", description: "Sum", thumbnail: nil)
            ),
            guid: "with-card",
            sourceAci: ConversationFixture.peerAci,
            sourceDeviceId: 1,
            receivedAt: 2
        )
        await waitUntil("the card renders", timeout: 10) { model.rows.contains { $0.linkPreview != nil } }
        let row = try XCTUnwrap(model.rows.first { $0.linkPreview != nil })
        XCTAssertEqual(row.text, body)
        XCTAssertEqual(row.linkPreview?.url.absoluteString, Self.link)
        XCTAssertEqual(row.linkPreview?.hostname, "news.example")
        XCTAssertNil(row.linkPreview?.thumbnailPosition)
        XCTAssertTrue(row.accessibilityLabel.contains("Link preview: Headline, news.example"))
    }
}
