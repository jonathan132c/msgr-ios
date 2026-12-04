import Foundation
import MsgrCore
import XCTest

/// MSGR-31.12-IOS: the camera reads a username link back in exactly the form the Username screen shares it
/// (`<base>/u/<username>`), and refuses everything else.
final class UsernameLinkPayloadTests: XCTestCase {
    private let base = URL(string: "https://msgr.example")

    func testReadsTheShareLinkTheUsernameScreenBuilds() throws {
        let base = try XCTUnwrap(base)
        let shared = base.appending(path: "u").appending(component: "mara.42")

        XCTAssertEqual(UsernameLinkPayload.username(from: shared.absoluteString, base: base)?.value, "mara.42")
    }

    func testCanonicalisesTheUsernameAndIgnoresSurroundingWhitespace() throws {
        let base = try XCTUnwrap(base)

        let read = UsernameLinkPayload.username(from: "  https://MSGR.example/u/Rowan.07\n", base: base)

        XCTAssertEqual(read?.value, "rowan.07")
    }

    func testHonoursABasePath() throws {
        let base = try XCTUnwrap(URL(string: "https://msgr.example/v1"))

        let read = UsernameLinkPayload.username(from: "https://msgr.example/v1/u/mara.42", base: base)

        XCTAssertEqual(read?.value, "mara.42")
        XCTAssertNil(UsernameLinkPayload.username(from: "https://msgr.example/u/mara.42", base: base))
    }

    func testRefusesEverythingThatIsNotThatLink() throws {
        let base = try XCTUnwrap(base)
        let refused = [
            "http://msgr.example/u/mara.42",
            "https://evil.example/u/mara.42",
            "https://msgr.example.evil.example/u/mara.42",
            "https://msgr.example/g/mara.42",
            "https://msgr.example/u/mara.42/extra",
            "https://msgr.example/u/",
            "https://msgr.example/u/mara",
            "https://msgr.example/u/mara.00",
            "https://msgr.example/u/mara.42?x=1",
            "https://msgr.example/u/mara.42#frag",
            "https://user@msgr.example/u/mara.42",
            "https://msgr.example:8443/u/mara.42",
            "msgr://link?address=a&key=b",
            "mara.42",
            "",
        ]
        for text in refused {
            XCTAssertNil(UsernameLinkPayload.username(from: text, base: base), text)
        }
    }
}
