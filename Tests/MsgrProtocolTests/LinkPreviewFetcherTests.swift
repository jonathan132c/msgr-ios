import Foundation
import MsgrCore
@testable import MsgrProtocol
import XCTest

/// MSGR-5.13-IOS, AC3: the sender's bounded metadata fetch over a stubbed protocol — https only, at most 3 redirects
/// each re-validated before it is requested, loopback / private / link-local targets refused before any connection,
/// 1 MiB of HTML and 5 MiB of image, a 10 s budget whose expiry (`.timedOut`) is distinct from the caller's explicit
/// cancellation (`.cancelled`), malformed HTML and a missing image handled. Every wait is on a signal (a stub arrival,
/// the injected sleeper), never a real sleep.
final class LinkPreviewFetcherTests: XCTestCase {
    func testMetadataAcceptsWhitespaceAroundAttributeEquals() throws {
        let url = try XCTUnwrap(URL(string: "https://news.example/story"))
        let value = LinkPreviewHTML.metadata(
            in: "<meta property = \"og:title\" content = \"Headline\"><meta name = 'description' content = 'Summary'>",
            pageURL: url
        )
        XCTAssertEqual(value.title, "Headline")
        XCTAssertEqual(value.description, "Summary")
    }

    func testQuotedTagDelimitersStayInsideTheirAttribute() throws {
        let page = try XCTUnwrap(URL(string: "https://news.example/story"))
        for quote in ["\"", "'"] {
            let html = "<meta content=\(quote)A > B\(quote) property=\(quote)og:title\(quote)>"
            XCTAssertEqual(LinkPreviewHTML.metadata(in: html, pageURL: page).title, "A > B")
        }
    }

    private var host = ""

    override func setUp() {
        super.setUp()
        host = "t\(UUID().uuidString.prefix(8).lowercased()).example"
    }

    private func url(_ path: String, scheme: String = "https") throws -> URL {
        try XCTUnwrap(URL(string: "\(scheme)://\(host)\(path)"))
    }

    private static let page = """
    <html><head><title>Fallback</title>
    <meta property="og:title" content="Okafor &amp; Co sign">
    <meta name="description" content="Both parties approved.">
    <meta property="og:image" content="/thumb.jpg">
    <script>alert(1)</script></head><body>hi</body></html>
    """

    /// A fetcher over the stub whose budget never expires unless the test's own sleeper says so.
    private func fetcher(sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in
        try await Task.sleep(for: .seconds(3600))
    }) -> LinkPreviewFetcher {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PreviewStub.self]
        return LinkPreviewFetcher(configuration: configuration, sleep: sleep)
    }

    private func html(_ body: String, at path: String) throws {
        let page = PreviewStub.Response(
            status: 200,
            headers: ["Content-Type": "text/html; charset=utf-8"],
            body: Data(body.utf8)
        )
        try PreviewStub.on(url(path), page)
    }

    func testAPageGivesSanitizedTitleDescriptionAndItsRasterThumbnail() async throws {
        let photo = try AttachmentFixture.photo(side: 32)
        try html(Self.page, at: "/a")
        try PreviewStub.on(url("/thumb.jpg"), .init(status: 200, headers: ["Content-Type": "image/jpeg"], body: photo))

        let metadata = try await fetcher().fetch(url("/a"))

        XCTAssertEqual(metadata.title, "Okafor & Co sign")
        XCTAssertEqual(metadata.description, "Both parties approved.")
        XCTAssertEqual(metadata.image, photo)
        XCTAssertEqual(PreviewStub.requested(host: host).count, 2, "only the page and its one image")
    }

    func testAMissingImageGivesATextOnlyResult() async throws {
        try html("<title>Just text</title>", at: "/a")
        let metadata = try await fetcher().fetch(url("/a"))
        XCTAssertEqual(metadata.title, "Just text")
        XCTAssertNil(metadata.image)
    }

    func testAnImageThatIsNotARasterIsDropped() async throws {
        try html(Self.page, at: "/a")
        try PreviewStub.on(
            url("/thumb.jpg"),
            .init(status: 200, headers: ["Content-Type": "image/jpeg"], body: Data("<svg/>".utf8))
        )
        let metadata = try await fetcher().fetch(url("/a"))
        XCTAssertNotNil(metadata.title)
        XCTAssertNil(metadata.image)
    }

    func testMalformedHTMLAndNonHTMLGiveNoMetadata() async throws {
        try html("<<<>>> no tags <meta content=", at: "/bad")
        let json = PreviewStub.Response(
            status: 200,
            headers: ["Content-Type": "application/json"],
            body: Data(#"{"title":"x"}"#.utf8)
        )
        try PreviewStub.on(url("/json"), json)
        await assertFails(.noMetadata, try url("/bad"))
        await assertFails(.noMetadata, try url("/json"))
    }

    func testThreeRedirectsAreFollowedAndAFourthIsRefused() async throws {
        for hop in 0 ..< 3 {
            try PreviewStub.on(url("/a\(hop)"), .init(status: 302, headers: ["Location": "/a\(hop + 1)"]))
        }
        try html("<title>Arrived</title>", at: "/a3")
        for hop in 0 ..< 4 {
            try PreviewStub.on(url("/b\(hop)"), .init(status: 302, headers: ["Location": "/b\(hop + 1)"]))
        }
        try html("<title>Arrived</title>", at: "/b4")

        let followed = try await fetcher().fetch(url("/a0"))
        XCTAssertEqual(followed.title, "Arrived", "three redirects are allowed")
        await assertFails(.tooManyRedirects, try url("/b0"))
        XCTAssertFalse(
            PreviewStub.requested(host: host).contains { $0.hasSuffix("/b4") },
            "the fourth redirect's target was requested"
        )
    }

    func testARedirectToHTTPOrAPrivateAddressIsRefusedBeforeItIsRequested() async throws {
        try PreviewStub.on(url("/to-http"), .init(status: 301, headers: ["Location": "http://\(host)/plain"]))
        try PreviewStub.on(url("/to-loopback"), .init(status: 302, headers: ["Location": "https://127.0.0.1/admin"]))
        try PreviewStub.on(url("/to-metadata"), .init(status: 307, headers: ["Location": "https://169.254.169.254/"]))

        await assertFails(.refusedTarget, try url("/to-http"))
        await assertFails(.refusedTarget, try url("/to-loopback"))
        await assertFails(.refusedTarget, try url("/to-metadata"))
        XCTAssertEqual(PreviewStub.requested(host: "127.0.0.1"), [])
        XCTAssertEqual(PreviewStub.requested(host: "169.254.169.254"), [])
        XCTAssertFalse(PreviewStub.requested(host: host).contains { $0.hasPrefix("http:") })
    }

    func testLoopbackPrivateAndLinkLocalTargetsAreRefusedWithoutAnyRequest() async throws {
        let targets = [
            "https://localhost/", "https://10.0.0.1/", "https://192.168.1.1/", "https://[::1]/", "https://[fe80::1]/",
            "http://\(host)/",
        ]
        for target in targets {
            await assertFails(.refusedTarget, try XCTUnwrap(URL(string: target)))
        }
        XCTAssertEqual(PreviewStub.requested(host: "localhost"), [])
        XCTAssertEqual(PreviewStub.requested(host: "10.0.0.1"), [])
        XCTAssertEqual(PreviewStub.requested(host: host), [])
    }

    func testHTMLOverOneMebibyteIsRefusedWhileStreaming() async throws {
        let big = String(repeating: "a", count: LinkPreviewRules.maxHTMLBytes + 1)
        try html("<title>t</title>" + big, at: "/big")
        await assertFails(.tooLarge, try url("/big"))
        let declared = PreviewStub.Response(
            status: 200,
            headers: ["Content-Type": "text/html", "Content-Length": "\(LinkPreviewRules.maxHTMLBytes + 1)"],
            body: Data("<title>t</title>".utf8)
        )
        try PreviewStub.on(url("/declared"), declared)
        await assertFails(.tooLarge, try url("/declared"))
    }

    func testAnImageOverFiveMebibytesIsDropped() async throws {
        try html(Self.page, at: "/a")
        var huge = try AttachmentFixture.photo(side: 32)
        huge.append(Data(count: LinkPreviewRules.maxImageBytes))
        try PreviewStub.on(url("/thumb.jpg"), .init(status: 200, headers: ["Content-Type": "image/jpeg"], body: huge))
        let metadata = try await fetcher().fetch(url("/a"))
        XCTAssertNotNil(metadata.title)
        XCTAssertNil(metadata.image, "an image over 5 MiB was kept")
    }

    func testTheBudgetExpiringIsATimeoutDistinctFromCancellation() async throws {
        let slow = try url("/slow")
        PreviewStub.on(slow, .init(status: 200, hangs: true))
        // Timer expiry: the injected sleeper returns as soon as the stub has the request.
        let arrived = expectation(description: "the slow request arrived")
        PreviewStub.onArrival(of: slow) { arrived.fulfill() }
        let gate = Gate()
        let timed = fetcher { _ in await gate.wait() }
        let fetch = Task { try await timed.fetch(slow) }
        await fulfillment(of: [arrived], timeout: 10)
        await gate.open()
        let timeout = await fetch.result
        XCTAssertEqual(timeout.failure as? LinkPreviewFetchFailure, .timedOut)

        // Explicit stop: the caller cancels (Remove), the budget never expires.
        let slower = try url("/slow2")
        PreviewStub.on(slower, .init(status: 200, hangs: true))
        let arrivedAgain = expectation(description: "the second slow request arrived")
        PreviewStub.onArrival(of: slower) { arrivedAgain.fulfill() }
        let patient = fetcher()
        let cancelled = Task { try await patient.fetch(slower) }
        await fulfillment(of: [arrivedAgain], timeout: 10)
        cancelled.cancel()
        let stopped = await cancelled.result
        XCTAssertEqual(stopped.failure as? LinkPreviewFetchFailure, .cancelled)
    }

    func testOfflineIsANetworkFailure() async throws {
        try PreviewStub.on(url("/off"), .init(status: 0, fails: true))
        await assertFails(.network, try url("/off"))
    }

    private func assertFails(
        _ expected: LinkPreviewFetchFailure,
        _ target: @autoclosure () throws -> URL,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            _ = try await fetcher().fetch(target())
            XCTFail("expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? LinkPreviewFetchFailure, expected, file: file, line: line)
        }
    }
}

private extension Result {
    var failure: Failure? {
        if case let .failure(error) = self {
            return error
        }
        return nil
    }
}

/// A one-shot async gate: `wait()` returns once `open()` ran (before or after).
private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
    }
}
