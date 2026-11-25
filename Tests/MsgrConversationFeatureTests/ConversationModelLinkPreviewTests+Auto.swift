import Foundation
@testable import MsgrConversationFeature
import MsgrCore
import MsgrStorage
import XCTest

/// MSGR-5.20-IOS: the card builds itself once the debounce elapses, over the same fixture, counting fake and manual
/// sleeper as `ConversationModelLinkPreviewTests` (kept apart for the type length limit): never per keystroke, never
/// with the preference off, never for a restored draft, never again for a removed or failed link in the same draft;
/// `stop()` and Send before the elapse cancel it — an explicit stop, distinct from the debounce's expiry.
extension ConversationModelLinkPreviewTests {
    /// AC1: typing a draft with an https link builds the card on its own once the debounce elapsed — the test never
    /// calls Generate — and nothing is fetched before it elapsed.
    func testTypingALinkBuildsTheCardAutomaticallyOnceTheDebounceElapsed() async throws {
        let model = try await started(previewsOn: true)
        model.draft = "look \(Self.link)"
        await waitForDebounce()
        XCTAssertEqual(messaging.linkPreviews.fetches, 0, "fetched before the debounce elapsed")

        sleeper.release(Self.debounce)

        await waitUntil("the card builds itself", timeout: 5) { model.linkPreviewCard != nil }
        XCTAssertEqual(model.linkPreviewCard?.url.absoluteString, Self.link)
        XCTAssertEqual(messaging.linkPreviews.fetches, 1)
    }

    /// A link still being typed at the end of the draft is never fetched, however long the pause: a half-typed host
    /// (`https://news.ex`) would leak the sender's address to whoever owns it. Ending the link (a space after it)
    /// arms the wait, and the finished link is fetched once.
    func testALinkStillBeingTypedAtTheEndOfTheDraftIsNotFetched() async throws {
        let model = try await started(previewsOn: true)
        let typed = "look \(Self.link)"
        model.draft = String(typed.dropLast(2))
        model.draft = String(typed.dropLast())
        model.draft = typed

        XCTAssertNil(model.linkPreviewAutoGenerate, "a link still being typed armed the automatic fetch")
        XCTAssertEqual(model.linkPreview, .idle)

        model.draft = typed + " "
        try await elapseDebounce(armed: 2)

        await waitUntil("the finished link's card loads", timeout: 5) { model.linkPreviewCard != nil }
        XCTAssertEqual(model.linkPreviewCard?.url.absoluteString, Self.link)
        XCTAssertEqual(messaging.linkPreviews.fetches, 1, "a half-typed link was fetched")
    }

    /// AC1 debounce: rapid edits each restart the wait; nothing is fetched per keystroke, exactly once after it.
    func testRapidEditsFetchOnceAfterTheLastDebounce() async throws {
        let model = try await started(previewsOn: true)
        model.draft = "look \(Self.link)"
        model.draft = "look \(Self.link) t"
        model.draft = "look \(Self.link) to"
        await waitForDebounce(count: 3)
        XCTAssertEqual(messaging.linkPreviews.fetches, 0, "an edit fetched before the debounce elapsed")

        try await elapseDebounce(armed: 3)

        await waitUntil("the card loads", timeout: 5) { model.linkPreviewCard != nil }
        XCTAssertEqual(messaging.linkPreviews.fetches, 1, "each keystroke fetched")
    }

    /// Only the draft's FIRST https link is fetched automatically; an http link and a later https link never are.
    func testOnlyTheFirstHTTPSLinkIsFetchedAutomatically() async throws {
        let model = try await started(previewsOn: true)
        model.draft = "see http://plain.example and \(Self.link) and https://second.example"
        try await elapseDebounce()

        await waitUntil("the card loads", timeout: 5) { model.linkPreviewCard != nil }
        XCTAssertEqual(messaging.linkPreviews.fetches, 1)
        XCTAssertEqual(model.linkPreviewCard?.url.absoluteString, Self.link, "the card is pinned to the draft's link")
        XCTAssertEqual(model.linkPreviewCard?.hostname, "news.example")
        XCTAssertNil(model.linkPreviewOfferURL, "a loaded card is not fetched again")
    }

    /// AC2: with the preference off the elapsed debounce fetches nothing, shows no card, and the text sends alone.
    func testWithThePreferenceOffNothingIsFetchedAutomatically() async throws {
        let model = try await started(previewsOn: false)
        model.draft = "look \(Self.link)"
        XCTAssertNil(model.linkPreviewOfferURL)

        try await elapseDebounce()

        XCTAssertEqual(model.linkPreview, .idle, "a fetch started with the preference off")
        XCTAssertNil(model.linkPreviewCard)
        model.generateLinkPreview()
        model.send()
        await waitForTexts(1)
        XCTAssertEqual(messaging.linkPreviews.fetches, 0, "a preview request left the composer with the preference off")
        XCTAssertEqual(messaging.sentLinkPreviews, [nil])
    }

    /// AC3: a removed card is not regenerated while the same first link stays in the draft; a DIFFERENT first link
    /// is fetched again (the block is per link, per draft).
    func testARemovedCardIsNotRegeneratedWhileTheSameLinkStays() async throws {
        let model = try await started(previewsOn: true)
        model.draft = "look \(Self.link)"
        try await elapseDebounce()
        await waitUntil("the card builds itself", timeout: 5) { model.linkPreviewCard != nil }

        model.removeLinkPreview()
        model.draft = "look \(Self.link) tonight"

        let removed = try LinkPreviewComposerState.removed(url: XCTUnwrap(URL(string: Self.link)))
        XCTAssertEqual(model.linkPreview, removed)
        XCTAssertNil(model.linkPreviewAutoGenerate, "an edit re-armed the fetch of a removed link")
        XCTAssertEqual(sleeper.parkedCount(Self.debounce), 0)
        XCTAssertNil(model.linkPreviewCard)
        XCTAssertEqual(messaging.linkPreviews.fetches, 1)

        model.draft = "now https://other.example/page"
        try await elapseDebounce()
        await waitUntil("the new link's card loads", timeout: 5) { model.linkPreviewCard != nil }
        XCTAssertEqual(model.linkPreviewCard?.url.absoluteString, "https://other.example/page")
        XCTAssertEqual(messaging.linkPreviews.fetches, 2)
    }

    /// A fetch already running is not duplicated by an edit that keeps its link.
    func testALoadingFetchIsNotDuplicatedByALaterEdit() async throws {
        let model = try await started(previewsOn: true, holds: true)
        model.draft = "look \(Self.link)"
        try await elapseDebounce()
        await waitForFetches(1)

        model.draft = "look \(Self.link) now"

        XCTAssertNil(model.linkPreviewAutoGenerate, "an edit re-armed a running fetch")
        try XCTAssertEqual(model.linkPreview, .loading(url: XCTUnwrap(URL(string: Self.link))))
        XCTAssertEqual(messaging.linkPreviews.fetches, 1)
    }

    /// A failed fetch is not retried on every edit: the text sends alone and nothing re-arms for the same link.
    func testAFailedFetchIsNotRetriedAutomaticallyAndTheTextSendsAlone() async throws {
        let model = try await started(previewsOn: true, answer: nil)
        model.draft = "look \(Self.link)"
        try await elapseDebounce()
        let failed = try LinkPreviewComposerState.failed(url: XCTUnwrap(URL(string: Self.link)))
        await waitUntil("the fetch fails", timeout: 5) { model.linkPreview == failed }

        model.draft = "look \(Self.link) again"
        XCTAssertNil(model.linkPreviewAutoGenerate, "an edit re-armed a failed link")
        XCTAssertEqual(model.linkPreview, failed)

        model.send()
        await waitForTexts(1)
        XCTAssertEqual(messaging.sentLinkPreviews, [nil])
        XCTAssertEqual(messaging.linkPreviews.fetches, 1)
    }

    /// Explicit stop vs expiry: `stop()` before the debounce elapses cancels it — releasing the sleep afterwards
    /// fetches nothing (the expiry siblings above fetch exactly once).
    func testStopBeforeTheDebounceElapsesFetchesNothing() async throws {
        let model = try await started(previewsOn: true)
        model.draft = "look \(Self.link)"
        await waitForDebounce()
        let pending = try XCTUnwrap(model.linkPreviewAutoGenerate)

        model.stop()
        sleeper.release(Self.debounce)
        await pending.value

        XCTAssertEqual(model.linkPreview, .idle)
        XCTAssertEqual(messaging.linkPreviews.fetches, 0, "a stopped screen fetched once the timer fired")
    }

    /// Explicit stop vs expiry: Send before the debounce elapses sends the text alone and the wait never fetches.
    func testSendBeforeTheDebounceElapsesFetchesNothing() async throws {
        let model = try await started(previewsOn: true)
        model.draft = "look \(Self.link)"
        await waitForDebounce()
        let pending = try XCTUnwrap(model.linkPreviewAutoGenerate)

        model.send()
        sleeper.release(Self.debounce)
        await pending.value
        await waitForTexts(1)

        XCTAssertEqual(messaging.sentLinkPreviews, [nil])
        XCTAssertEqual(model.linkPreview, .idle)
        XCTAssertEqual(messaging.linkPreviews.fetches, 0, "a sent draft's link was fetched")
    }

    /// A draft restored from storage is not typing: it arms no automatic fetch.
    func testARestoredDraftArmsNoAutomaticFetch() async throws {
        let messages = try XCTUnwrap(messages)
        let stored = "look \(Self.link)"
        try messages.setDraft(stored, conversationID: ConversationFixture.conversationID)
        let model = try await started(previewsOn: true)
        await waitUntil("the draft is restored", timeout: 5) { model.draft == stored }

        XCTAssertNil(model.linkPreviewAutoGenerate, "restoring a draft armed a fetch")
        XCTAssertEqual(sleeper.parkedCount(Self.debounce), 0)
        XCTAssertEqual(messaging.linkPreviews.fetches, 0)
    }
}
