import Foundation
import MsgrCore
import XCTest

/// MSGR-5.13-IOS: the link-preview rules every layer shares — the first https link, the body-match rule both ends
/// enforce, the hosts a sender's fetch may never reach, and metadata as inert, bounded plain text.
final class LinkPreviewRulesTests: XCTestCase {
    // MARK: - First https URL

    func testTheFirstHTTPSLinkIsOffered() {
        let body = "see http://plain.example/a then https://first.example/a?b=1#c, and https://second.example."
        XCTAssertEqual(LinkPreviewRules.firstHTTPSURL(in: body)?.absoluteString, "https://first.example/a?b=1#c")
    }

    func testNoHTTPSLinkOffersNothing() {
        XCTAssertNil(LinkPreviewRules.firstHTTPSURL(in: "only http://plain.example and www.bare.example"))
        XCTAssertNil(LinkPreviewRules.firstHTTPSURL(in: "javascript:alert(1) msgr://link"))
        XCTAssertNil(LinkPreviewRules.firstHTTPSURL(in: ""))
    }

    func testTrailingPunctuationIsNotPartOfTheOfferedURL() {
        XCTAssertEqual(
            LinkPreviewRules.firstHTTPSURL(in: "(read https://news.example/story).")?.absoluteString,
            "https://news.example/story"
        )
    }

    // MARK: - Body match

    func testAPreviewURLMustBeExactlyALinkOfTheBody() {
        let body = "look: https://news.example/story?id=7 !"
        XCTAssertTrue(LinkPreviewRules.previewURLMatchesBody(url: "https://news.example/story?id=7", body: body))
        XCTAssertFalse(LinkPreviewRules.previewURLMatchesBody(url: "https://news.example/story", body: body))
        XCTAssertFalse(LinkPreviewRules.previewURLMatchesBody(url: "https://evil.example/", body: body))
        XCTAssertFalse(
            LinkPreviewRules.previewURLMatchesBody(url: "https://NEWS.example/story?id=7", body: body),
            "the match is character for character"
        )
    }

    func testAnHTTPOrOverlongPreviewURLNeverMatches() {
        XCTAssertFalse(LinkPreviewRules.previewURLMatchesBody(url: "http://a.example/", body: "http://a.example/"))
        let long = "https://a.example/" + String(repeating: "x", count: LinkPreviewRules.maxURLLength)
        XCTAssertFalse(LinkPreviewRules.previewURLMatchesBody(url: long, body: long))
    }

    func testDisplayHostDropsWWWAndLowercases() {
        XCTAssertEqual(LinkPreviewRules.displayHost("https://WWW.News.Example/a"), "news.example")
        XCTAssertEqual(LinkPreviewRules.displayHost("https://example.org"), "example.org")
        XCTAssertNil(LinkPreviewRules.displayHost("not a url"))
    }

    // MARK: - Hosts

    func testLoopbackPrivateLinkLocalAndSpecialAddressesAreRefused() {
        let refused = [
            "localhost", "LOCALHOST.", "api.localhost", "printer.local", "router.home.arpa", "metadata.internal",
            "127.0.0.1", "127.1.2.3", "0.0.0.0", "10.0.0.1", "172.16.0.1", "172.31.255.255", "192.168.1.1",
            "169.254.169.254", "100.64.0.1", "224.0.0.1", "255.255.255.255", "198.18.0.1",
            "::1", "[::1]", "::", "fe80::1", "fe80::1%en0", "fc00::1", "fd12:3456::1", "ff02::1",
            "::ffff:127.0.0.1", "::ffff:10.0.0.1", "64:ff9b::a00:1",
            "2130706433", "0x7f000001", "0x7f.1", "017700000001", "127.1", "intranet",
        ]
        for host in refused {
            XCTAssertTrue(LinkPreviewRules.isRefusedHost(host), "\(host) must be refused")
        }
    }

    func testPublicHostsAreAllowed() {
        let allowed = [
            "example.com", "news.example.org", "1e100.net", "cafe.de", "8.8.8.8", "172.32.0.1", "192.169.0.1",
            "2606:4700::6810:84e5", "[2001:4860:4860::8888]", "bücher.example",
        ]
        for host in allowed {
            XCTAssertFalse(LinkPreviewRules.isRefusedHost(host), "\(host) must be allowed")
        }
    }

    func testOnlyHTTPSURLsWithoutCredentialsAreFetchable() throws {
        XCTAssertTrue(try LinkPreviewRules.isFetchable(XCTUnwrap(URL(string: "https://example.com/a"))))
        XCTAssertFalse(try LinkPreviewRules.isFetchable(XCTUnwrap(URL(string: "http://example.com/a"))))
        XCTAssertFalse(try LinkPreviewRules.isFetchable(XCTUnwrap(URL(string: "https://user:pw@example.com/"))))
        XCTAssertFalse(try LinkPreviewRules.isFetchable(XCTUnwrap(URL(string: "https://127.0.0.1/"))))
        XCTAssertFalse(try LinkPreviewRules.isFetchable(XCTUnwrap(URL(string: "https://[::1]:8443/"))))
        XCTAssertFalse(try LinkPreviewRules.isFetchable(XCTUnwrap(URL(string: "file:///etc/passwd"))))
    }

    // MARK: - Sanitizing

    func testMarkupAndEntitiesBecomePlainText() {
        XCTAssertEqual(
            LinkPreviewRules.sanitizedTitle("<b>Big</b> &amp; <script>alert(1)</script>bold&#33; &lt;tag&gt;"),
            "Big & alert(1) bold! <tag>"
        )
    }

    func testControlZeroWidthAndBidiCharactersAreDropped() {
        let raw = "Pay\u{200B}Pal\u{202E}moc.\u{0007}\u{FEFF} login\u{E000}"
        XCTAssertEqual(LinkPreviewRules.sanitizedTitle(raw), "PayPalmoc. login")
    }

    func testWhitespaceCollapsesAndBlankIsNil() {
        XCTAssertEqual(LinkPreviewRules.sanitizedDescription("  one\n\n two\t three  "), "one two three")
        XCTAssertNil(LinkPreviewRules.sanitizedTitle("  <br/> \u{200B} "))
        XCTAssertNil(LinkPreviewRules.sanitizedTitle(nil))
    }

    func testPlainMetadataBoundsAreIdempotentWithoutHTMLReinterpretation() {
        let raw = "  <vector> guide &amp;\u{200B}  "
        let title = LinkPreviewRules.boundedTitle(raw)
        XCTAssertEqual(title, "<vector> guide &amp;")
        XCTAssertEqual(LinkPreviewRules.boundedTitle(title), title)
        XCTAssertEqual(LinkPreviewRules.boundedDescription(title), title)
        XCTAssertEqual(LinkPreviewRules.boundedDescription("<script>literal</script>"), "<script>literal</script>")
        XCTAssertNil(LinkPreviewRules.boundedTitle("\u{200B} "))
        XCTAssertNil(LinkPreviewRules.boundedDescription(nil))
        XCTAssertEqual(LinkPreviewRules.boundedTitle(String(repeating: "a", count: 1000))?.count, 200)
        XCTAssertEqual(LinkPreviewRules.boundedDescription(String(repeating: "b", count: 1000))?.count, 300)
    }

    func testLengthsAreCapped() {
        let title = LinkPreviewRules.sanitizedTitle(String(repeating: "a", count: 1000))
        XCTAssertEqual(title?.count, LinkPreviewRules.maxTitleLength)
        XCTAssertEqual(title?.last, "…")
        let description = LinkPreviewRules.sanitizedDescription(String(repeating: "b ", count: 1000))
        XCTAssertLessThanOrEqual(description?.count ?? .max, LinkPreviewRules.maxDescriptionLength)
    }

    func testTheBoundsAreTheTicketsNumbers() {
        XCTAssertEqual(LinkPreviewRules.fetchTimeoutSeconds, 10)
        XCTAssertEqual(LinkPreviewRules.maxRedirects, 3)
        XCTAssertEqual(LinkPreviewRules.maxHTMLBytes, 1_048_576)
        XCTAssertEqual(LinkPreviewRules.maxImageBytes, 5_242_880)
    }

    /// MSGR-5.20-IOS: the automatic fetch waits 400 ms of an unchanged link — longer than the chat list's 250 ms
    /// search debounce, well under the fetch budget — so typing never fetches per keystroke.
    func testTheAutomaticFetchDebounceIsFourHundredMilliseconds() {
        XCTAssertEqual(LinkPreviewRules.autoGenerateDebounce, .milliseconds(400))
        XCTAssertGreaterThanOrEqual(LinkPreviewRules.autoGenerateDebounce, .milliseconds(250))
        XCTAssertLessThan(LinkPreviewRules.autoGenerateDebounce, .seconds(LinkPreviewRules.fetchTimeoutSeconds))
    }

    /// MSGR-5.20-IOS: only a complete link is fetched unasked — pasted whole, or left unchanged with its token ended;
    /// an edit of the link's own characters (typing it, or trailing punctuation alone) never settles it.
    func testOnlyACompleteLinkIsSettledForTheAutomaticFetch() {
        func settled(_ draft: String, after previous: String) -> String? {
            LinkPreviewRules.settledFirstHTTPSURL(in: draft, previous: previous)?.absoluteString
        }
        XCTAssertNil(settled("look https://news.ex", after: "look https://news.e"), "typing the host")
        XCTAssertNil(settled("look https://news.", after: "look https://news"), "punctuation alone ends nothing")
        XCTAssertNil(settled("https://news.exa tonight", after: "https://news.ex tonight"), "editing it mid-draft")
        XCTAssertNil(settled("look", after: "look https://news.example"), "no link")
        let link = "https://news.example"
        XCTAssertEqual(settled("look \(link) ", after: "look \(link)"), link, "a space ends it")
        XCTAssertEqual(settled("\(link), ok", after: "\(link), o"), link, "typing after it")
        XCTAssertEqual(settled("look \(link)", after: "look "), link, "pasted whole")
        XCTAssertEqual(settled("now https://b.example/p", after: "see https://a.example/q x"), "https://b.example/p")
    }

    func testHexadecimalMappedAndPrivateDottedTailIPv6AreRefused() {
        for host in [
            "::ffff:7f00:1",
            "::ffff:a00:1",
            "::7f00:1",
            "fd00::8.8.8.8",
            "fe80::8.8.8.8",
            "2001:db8::8.8.8.8",
        ] {
            XCTAssertTrue(LinkPreviewRules.isRefusedHost(host), host)
        }
        XCTAssertFalse(LinkPreviewRules.isRefusedHost("::ffff:808:808"), "mapped public IPv4 remains public")
    }
}
