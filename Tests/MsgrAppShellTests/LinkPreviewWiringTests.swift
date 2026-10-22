import Foundation
import MsgrAPI
@testable import MsgrAppShell
import MsgrConversationFeature
import MsgrCore
import MsgrProtocol
@testable import MsgrStorage
import Observation
import XCTest

/// MSGR-5.13-IOS, AC2 / AC4 through PRODUCTION wiring: a counting `LinkMetadataFetching` injected at `AppEnvironment`
/// reaches the conversation screen only through `makeConversation` → `LiveConversationMessaging`. With "Generate
/// link previews" off (or the store unreadable) it is never called; Remove cancels the running fetch; and a card
/// generated on the real composer is stored by `MessageSender` with its text and rendered from the stored snapshot —
/// so a preview renderer fed by hand cannot satisfy these.
@MainActor
final class LinkPreviewWiringTests: XCTestCase {
    private var fixture: ShellFixture?
    private var model: ConversationModel?
    private static let link = "https://news.example/story?id=7"

    override func tearDown() async throws {
        model?.stop()
        model = nil
        if let fixture {
            try? FileManager.default.removeItem(at: fixture.directory)
        }
        fixture = nil
    }

    private func environment(_ fixture: ShellFixture, fetcher: CountingFetcher) -> AppEnvironment {
        var environment = AppEnvironment(
            baseURL: fixture.server.client.baseURL,
            keychain: fixture.keychain,
            database: fixture.launch,
            preferences: PrivacyPreferencesCache(database: fixture.launch),
            profiles: ProfileHub(database: fixture.launch, baseURL: fixture.server.client.baseURL),
            attachmentStore: EncryptedAttachmentStore(root: fixture.directory.appendingPathComponent("attachments")),
            attachmentTransport: URLSessionAttachmentTransport()
        )
        environment.linkMetadata = fetcher
        return environment
    }

    /// The production conversation model for a 1:1 chat, started and loaded, with "Generate link previews" as given.
    private func openConversation(previewsOn: Bool, fetcher: CountingFetcher) async throws -> ConversationModel {
        let fixture = try ShellFixture()
        self.fixture = fixture
        let shell = environment(fixture, fetcher: fetcher)
        var preferences = PrivacyPreferences.defaults
        preferences.linkPreviews = previewsOn
        try shell.preferences.save(preferences)
        let conversation = try ConversationStore(database: fixture.database)
            .openOrCreateDirectConversation(aci: UUID().uuidString.lowercased())
        let model = shell.makeConversation(conversationID: conversation, credential: fixture.credential)
        self.model = model
        model.start()
        await waitUntil("the conversation loads") { model.phase == .ready }
        await waitUntil("the preference is read") { model.linkPreviewsEnabled == previewsOn }
        return model
    }

    func testWithThePreferenceOffTheFetcherIsNeverCalled() async throws {
        let fetcher = CountingFetcher()
        let model = try await openConversation(previewsOn: false, fetcher: fetcher)
        model.draft = "look \(Self.link)"

        XCTAssertNil(model.linkPreviewOfferURL, "Generate preview was offered with the preference off")
        model.generateLinkPreview()
        let fixture = try XCTUnwrap(fixture)
        let live = environment(fixture, fetcher: fetcher).makeLiveMessaging(credential: fixture.credential)
        do {
            _ = try await live.generateLinkPreview(conversationID: "any", url: XCTUnwrap(URL(string: Self.link)))
            XCTFail("the live messaging fetched with the preference off")
        } catch {
            XCTAssertEqual(error as? LinkPreviewRefusal, .disabled)
        }
        XCTAssertEqual(fetcher.calls, 0, "a metadata fetch ran with Generate link previews off")
    }

    func testAnUnreadablePreferenceFailsClosed() async throws {
        let fetcher = CountingFetcher()
        let unreadable = LaunchDatabase { () throws(MsgrStorageError) -> MsgrDatabase in
            throw MsgrStorageError.couldNotOpenDatabase
        }
        let fixture = try ShellFixture()
        self.fixture = fixture
        var environment = AppEnvironment(
            baseURL: fixture.server.client.baseURL,
            keychain: fixture.keychain,
            database: unreadable,
            preferences: PrivacyPreferencesCache(database: unreadable),
            profiles: ProfileHub(database: unreadable, baseURL: fixture.server.client.baseURL),
            attachmentStore: EncryptedAttachmentStore(root: fixture.directory.appendingPathComponent("attachments")),
            attachmentTransport: URLSessionAttachmentTransport()
        )
        environment.linkMetadata = fetcher
        let live = environment.makeLiveMessaging(credential: fixture.credential)

        let enabled = await live.linkPreviewsEnabled()
        XCTAssertFalse(enabled)
        do {
            _ = try await live.generateLinkPreview(conversationID: "any", url: XCTUnwrap(URL(string: Self.link)))
            XCTFail("an unreadable store let a fetch run")
        } catch {
            XCTAssertEqual(error as? LinkPreviewRefusal, .disabled)
        }
        XCTAssertEqual(fetcher.calls, 0)
    }

    func testRemoveCancelsTheProductionFetch() async throws {
        let fetcher = CountingFetcher(holds: true)
        let model = try await openConversation(previewsOn: true, fetcher: fetcher)
        model.draft = "look \(Self.link)"
        model.generateLinkPreview()
        let started = expectation(description: "the fetch reached the injected fetcher")
        fetcher.onCall { started.fulfill() }
        await fulfillment(of: [started], timeout: 10)

        let cancelled = expectation(description: "the fetch was cancelled")
        fetcher.onCancel { cancelled.fulfill() }
        model.removeLinkPreview()

        await fulfillment(of: [cancelled], timeout: 10)
        XCTAssertEqual(fetcher.calls, 1)
        let removedURL = try XCTUnwrap(URL(string: Self.link))
        XCTAssertEqual(model.linkPreview, .removed(url: removedURL))
    }

    /// The disconnected-renderer guard: the card generated on the real composer is stored by `MessageSender` with its
    /// pending text (the stub relay has no keys, so the submit itself fails afterwards) and the bubble's card comes
    /// from the stored snapshot.
    func testAGeneratedCardIsStoredWithTheSentTextAndRenderedFromStorage() async throws {
        let fetcher = CountingFetcher()
        let model = try await openConversation(previewsOn: true, fetcher: fetcher)
        let body = "look \(Self.link) tonight"
        model.draft = body
        model.generateLinkPreview()
        await waitUntil("the card loads", timeout: 10) { model.linkPreviewCard != nil }

        model.send()

        await waitUntil("the stored card renders", timeout: 10) { model.rows.contains { $0.linkPreview != nil } }
        let row = try XCTUnwrap(model.rows.first { $0.linkPreview != nil })
        XCTAssertEqual(row.text, body, "the original text is intact")
        XCTAssertEqual(row.linkPreview?.url.absoluteString, Self.link)
        XCTAssertEqual(row.linkPreview?.title, CountingFetcher.title)
        XCTAssertEqual(row.linkPreview?.hostname, "news.example")
        XCTAssertEqual(fetcher.calls, 1)
    }
}

/// A counting `LinkMetadataFetching`: records every call, optionally parks until cancelled, never touches a network.
private final class CountingFetcher: LinkMetadataFetching, @unchecked Sendable {
    static let title = "Counted headline"
    private let lock = NSLock()
    private let holds: Bool
    private var callCount = 0
    private var callHandlers: [@Sendable () -> Void] = []
    private var cancelHandlers: [@Sendable () -> Void] = []

    init(holds: Bool = false) {
        self.holds = holds
    }

    var calls: Int {
        lock.withLock { callCount }
    }

    func onCall(_ handler: @escaping @Sendable () -> Void) {
        let already = lock.withLock { () -> Bool in
            guard callCount == 0 else { return true }
            callHandlers.append(handler)
            return false
        }
        if already {
            handler()
        }
    }

    func onCancel(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { cancelHandlers.append(handler) }
    }

    func fetch(_: URL) async throws(LinkPreviewFetchFailure) -> LinkMetadata {
        let handlers = lock.withLock {
            callCount += 1
            defer { callHandlers.removeAll() }
            return callHandlers
        }
        handlers.forEach { $0() }
        if holds {
            await withTaskCancellationHandler {
                await Self.parkForever()
            } onCancel: { [self] in
                let cancelled = lock.withLock { cancelHandlers }
                cancelled.forEach { $0() }
            }
            throw .cancelled
        }
        return LinkMetadata(title: Self.title, description: "Counted summary", image: nil)
    }

    /// Returns only once the calling task is cancelled.
    private static func parkForever() async {
        while !Task.isCancelled {
            await Task.yield()
            try? await Task.sleep(for: .seconds(3600))
        }
    }
}

/// Waits (bounded) until `condition` holds, re-checked on every observed change it reads — never a sleep.
@MainActor
private final class Waiter {
    private let condition: @MainActor () -> Bool
    private let expectation: XCTestExpectation
    private var done = false

    init(condition: @escaping @MainActor () -> Bool, expectation: XCTestExpectation) {
        self.condition = condition
        self.expectation = expectation
    }

    func arm() {
        guard !done else { return }
        let holds = withObservationTracking { condition() } onChange: { [weak self] in
            Task { @MainActor in self?.arm() }
        }
        if holds {
            done = true
            expectation.fulfill()
        }
    }
}

private extension XCTestCase {
    @MainActor
    func waitUntil(
        _ description: String,
        timeout: TimeInterval = 5,
        _ condition: @escaping @MainActor () -> Bool
    ) async {
        let expectation = expectation(description: description)
        let waiter = Waiter(condition: condition, expectation: expectation)
        waiter.arm()
        await fulfillment(of: [expectation], timeout: timeout)
    }
}
