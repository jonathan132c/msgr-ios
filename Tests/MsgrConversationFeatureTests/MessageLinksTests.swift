import Foundation
@testable import MsgrConversationFeature
import SwiftUI
import XCTest

/// MSGR-5.11-IOS: which spans of a message body become clickable web links, what each one opens, and that rendering
/// them never rewrites the body. The simulator leg (ConversationLinkUITests) taps the rendered links through the
/// production open handler.
final class MessageLinksTests: XCTestCase {
    /// The destinations `links(in:)` finds in `text`, as strings.
    private func destinations(_ text: String) -> [String] {
        MessageLinks.links(in: text).map(\.url.absoluteString)
    }

    /// The text each match covers in `text`.
    private func spans(_ text: String) -> [String] {
        MessageLinks.links(in: text).map { String(text[$0.range]) }
    }

    func testTrailingSentencePunctuationStaysOutsideTheDestination() {
        for (text, expected) in [
            ("Read https://a.example/x.", "https://a.example/x"),
            ("Read https://a.example/x, then reply", "https://a.example/x"),
            ("Is it https://a.example/x?", "https://a.example/x"),
            ("Look: https://a.example/x!", "https://a.example/x"),
            ("See https://a.example/x;", "https://a.example/x"),
            ("See https://a.example/x:", "https://a.example/x"),
            ("Wait https://a.example/x…", "https://a.example/x"),
            ("Quoted 'https://a.example/x'.", "https://a.example/x"),
            ("Quoted \"https://a.example/x\".", "https://a.example/x"),
        ] {
            XCTAssertEqual(destinations(text), [expected], text)
            XCTAssertEqual(spans(text), [expected], text)
        }
    }

    func testAParenthesizedLinkLeavesTheUnbalancedBracketOut() {
        XCTAssertEqual(destinations("The map (https://a.example/map) is up"), ["https://a.example/map"])
        XCTAssertEqual(destinations("[https://a.example/doc]."), ["https://a.example/doc"])
        XCTAssertEqual(
            destinations("Wiki https://en.example.org/wiki/Swift_(language)."),
            ["https://en.example.org/wiki/Swift_(language)"],
            "a balanced bracket inside the path belongs to the link"
        )
    }

    func testQueryAndFragmentArePreservedExactly() {
        let text = "Agenda https://a.example/p/q?week=42&lang=en#item-3 tonight"
        XCTAssertEqual(destinations(text), ["https://a.example/p/q?week=42&lang=en#item-3"])
        let url = MessageLinks.links(in: text).first?.url
        XCTAssertEqual(url?.query(percentEncoded: false), "week=42&lang=en")
        XCTAssertEqual(url?.fragment(percentEncoded: false), "item-3")
    }

    func testMultipleLinksAcrossLinesAreEachFound() {
        let text = """
        First https://one.example/a?x=1#top.
        Second (http://two.example/b)
        and HTTPS://Three.Example/C, done
        """
        XCTAssertEqual(
            spans(text),
            ["https://one.example/a?x=1#top", "http://two.example/b", "HTTPS://Three.Example/C"]
        )
        XCTAssertEqual(MessageLinks.links(in: text).map { $0.url.scheme?.lowercased() }, ["https", "http", "https"])
    }

    func testAnInternationalizedHostIsALink() throws {
        let text = "Treffpunkt https://münchen.example/weg?tag=1#karte."
        let match = try XCTUnwrap(MessageLinks.links(in: text).first)
        XCTAssertEqual(String(text[match.range]), "https://münchen.example/weg?tag=1#karte")
        let host = try XCTUnwrap(match.url.host(percentEncoded: false))
        XCTAssertTrue(
            host == "münchen.example" || host == "xn--mnchen-3ya.example",
            "the IDN host was not kept or IDNA-encoded: \(host)"
        )
        XCTAssertEqual(match.url.path(percentEncoded: false), "/weg")
        XCTAssertEqual(match.url.query(percentEncoded: false), "tag=1")
        XCTAssertEqual(match.url.fragment(percentEncoded: false), "karte")
        XCTAssertTrue(MessageLinks.isAllowed(match.url))
    }

    func testBlockedSchemesAndMalformedInputAreInert() {
        for text in [
            "javascript:alert(1)",
            "javascript://comment%0Aalert(1)",
            "data:text/html,<script>alert(1)</script>",
            "file:///etc/passwd",
            "msgr://link?code=abc",
            "ftp://files.example/x",
            "www.example.com",
            "example.com/path",
            "http://",
            "https:// gap.example",
            "https:///no-host",
            "https://.",
            "xhttps://a.example",
            "evil-https://a.example",
            "mailto:someone@example.com",
            "",
            "Just words, no links at all.",
        ] {
            XCTAssertEqual(MessageLinks.links(in: text).count, 0, "\(text) became a link")
        }
    }

    func testIsAllowedRefusesEverySchemeButHttpAndHttps() throws {
        for raw in [
            "javascript:alert(1)",
            "data:text/html,x",
            "file:///etc/passwd",
            "msgr://link",
            "tel:+15555550100",
            "https:///no-host",
            "ftp://files.example/x",
        ] {
            let url = try XCTUnwrap(URL(string: raw), raw)
            XCTAssertFalse(MessageLinks.isAllowed(url), "\(raw) would be opened")
        }
        for raw in ["https://a.example", "http://a.example/p?q=1#f", "HTTPS://A.EXAMPLE/"] {
            let url = try XCTUnwrap(URL(string: raw), raw)
            XCTAssertTrue(MessageLinks.isAllowed(url), "\(raw) would be refused")
        }
    }

    /// The `conversation-links` UI-test fixture holds exactly the links ConversationLinkUITests taps, and its decoy
    /// none.
    func testTheLinksFixtureParsesToTheLinksTheUITestTaps() {
        XCTAssertEqual(spans(ConversationFixture.linksIncomingText), ConversationFixture.incomingLinkTexts)
        XCTAssertEqual(spans(ConversationFixture.linksOutgoingText), ConversationFixture.outgoingLinkTexts)
        XCTAssertEqual(spans(ConversationFixture.linksDecoyText), [])
    }

    /// The hand-off itself (`MessageLinkOpening`, behind both a tap and an accessibility action) re-checks every URL:
    /// a disallowed one never reaches the browser (here the DEBUG recorder standing in for it), an allowed one reaches
    /// it exactly as given.
    @MainActor
    func testTheHandOffReChecksEveryURLAndPassesAllowedOnesUnchanged() throws {
        var opened: [URL] = []
        MessageLinkOpening.uiTestRecorder = { opened.append($0) }
        defer { MessageLinkOpening.uiTestRecorder = nil }

        for raw in ["javascript:alert(1)", "data:text/html,x", "file:///etc/passwd", "msgr://link", "https:///x"] {
            let url = try XCTUnwrap(URL(string: raw), raw)
            _ = MessageLinkOpening.handle(url)
            MessageLinkOpening.open(url)
        }
        XCTAssertEqual(opened, [], "a disallowed URL reached the browser")

        let allowed = try XCTUnwrap(URL(string: "https://a.example/p?q=1#top"))
        _ = MessageLinkOpening.handle(allowed)
        MessageLinkOpening.open(allowed)
        XCTAssertEqual(opened.map(\.absoluteString), ["https://a.example/p?q=1#top", "https://a.example/p?q=1#top"])
    }

    /// Each link gets its own accessibility action, named by the link's visible text (punctuation left out).
    func testEveryLinkHasItsOwnAccessibilityActionName() {
        let text = ConversationFixture.linksIncomingText
        XCTAssertEqual(
            MessageLinks.links(in: text).map { MessageLinks.accessibilityActionName(for: $0, in: text) },
            ConversationFixture.incomingLinkTexts.map { "Open link \($0)" }
        )
    }

    func testRenderingNeverRewritesTheBody() {
        for text in [
            "Read https://a.example/x.",
            "First https://one.example/a?x=1#top.\nSecond (http://two.example/b)",
            "Treffpunkt https://münchen.example/weg?tag=1#karte.",
            "javascript:alert(1) and www.plain.example",
            "",
            "Plain 👋🏽 text with emoji",
        ] {
            let body = MessageLinks.attributedBody(text, linkColor: ConversationStyle.incomingLink)
            XCTAssertEqual(String(body.characters), text, "the body was rewritten")
        }
    }

    func testOnlyValidatedSpansCarryALinkAndItsStyle() {
        let text = "Go https://a.example/x?y=1#z. not javascript:alert(1) or www.b.example"
        let body = MessageLinks.attributedBody(text, linkColor: ConversationStyle.outgoingLink)
        let linked = body.runs.filter { $0.link != nil }
        XCTAssertEqual(linked.count, 1)
        let run = linked[0]
        XCTAssertEqual(String(body[run.range].characters), "https://a.example/x?y=1#z")
        XCTAssertEqual(run.link?.absoluteString, "https://a.example/x?y=1#z")
        XCTAssertEqual(run.swiftUI.underlineStyle, ConversationStyle.linkUnderline)
        XCTAssertEqual(run.swiftUI.foregroundColor, ConversationStyle.outgoingLink)
        for other in body.runs where other.link == nil {
            XCTAssertNil(other.swiftUI.underlineStyle, "unlinked text is underlined")
            XCTAssertNil(other.swiftUI.foregroundColor, "unlinked text is recoloured")
        }
    }

    /// MSGR-21.2-IOS: a bubble's memo answers exactly what a fresh scan does, and scans again once the text changes
    /// (an edit), so the per-frame entrance body never shows a stale link.
    @MainActor
    func testTheLinkMemoMatchesAFreshScanAndFollowsAChangedText() {
        let memo = MessageLinkMemo()
        let first = "see https://a.example/x and http://b.example"
        XCTAssertEqual(memo.links(in: first).map(\.url), MessageLinks.links(in: first).map(\.url))
        XCTAssertEqual(memo.links(in: first).count, 2)
        let edited = "now only https://c.example/y"
        XCTAssertEqual(memo.links(in: edited).map(\.url.absoluteString), ["https://c.example/y"])
        XCTAssertEqual(memo.links(in: "no links").count, 0)
        let ink = ConversationStyle.outgoingLink
        let viaMemo = MessageLinks.attributedBody(edited, links: memo.links(in: edited), linkColor: ink)
        XCTAssertEqual(viaMemo, MessageLinks.attributedBody(edited, linkColor: ink))
    }
}
