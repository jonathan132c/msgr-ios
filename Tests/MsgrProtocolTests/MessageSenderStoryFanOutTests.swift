import Foundation
@testable import MsgrProtocol
@testable import MsgrStorage
import XCTest

/// MSGR-11.174-IOS over real parties (LibSignalClient sessions, encrypted stores, stub relays): `postStory`'s bounded
/// fan-out with five recipients, one more than `MessageSender.storyFanOutWidth`. At most four PUTs are in flight at
/// once, and a failure collected to make room for the fifth is still thrown. Every wait is on the stub's arrival
/// signal, never a sleep.
final class MessageSenderStoryFanOutTests: XCTestCase {
    private var directory: URL?
    private let clock = TestClock(Date(timeIntervalSince1970: 1_767_312_000))

    override func setUpWithError() throws {
        directory = try ProtocolFixture.tempDirectory()
    }

    override func tearDownWithError() throws {
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Rose and five accepted peers she can reach, in audience order.
    private func audience() async throws -> (rose: MessagingParty, accepted: [MessagingParty]) {
        let root = try XCTUnwrap(directory)
        let rose = try MessagingFixture.party("rose", in: root, clock: clock.clock)
        var accepted: [MessagingParty] = []
        for name in ["mara", "jonas", "dad", "ivy", "theo"] {
            let peer = try MessagingFixture.party(name, in: root, clock: clock.clock)
            try await MessagingFixture.connect(rose, to: peer, upload: MessagingFixture.publish(peer))
            _ = try rose.conversations.openOrCreateDirectConversation(aci: peer.aci)
            _ = try peer.conversations.openOrCreateDirectConversation(aci: rose.aci)
            peer.server.on(peer.putMessages(to: rose.aci), ProtocolFixture.accepted)
            accepted.append(peer)
        }
        return (rose, accepted)
    }

    private static func story() throws -> ContentDocument.Story {
        try XCTUnwrap(ContentDocument.Story(
            timestamp: 1_767_312_000_000,
            text: ContentDocument.StoryText(
                body: "Moving day is Sunday. Pizza for anyone with a dolly.", background: "#3E6B14", font: "display"
            )
        ))
    }

    private func puts(_ party: MessagingParty) -> [String] {
        party.server.requests.map(RouteStubURLProtocol.route(of:)).filter { $0.hasPrefix("PUT ") }
    }

    /// Every PUT held: exactly four arrive, and the fifth is sent only once one of them was answered.
    func testAtMostFourRecipientsAreInFlightAtOnce() async throws {
        XCTAssertEqual(MessageSender.storyFanOutWidth, 4)
        let (rose, accepted) = try await audience()
        let routes = accepted.map { rose.putMessages(to: $0.aci) }
        let story = try Self.story()
        let probe = FanOutProbe()
        let firstFour = expectation(description: "four recipients' PUTs are in flight")
        firstFour.expectedFulfillmentCount = 4
        let fifth = expectation(description: "the fifth recipient's PUT, once one of the four was answered")
        // Fulfilled only by a fifth PUT sent while none of the four was answered: an unbounded fan-out sends all five
        // without waiting, so it lands well inside the bounded inverted wait below.
        let fifthWhileFourHeld = expectation(description: "a fifth PUT while four are unanswered")
        fifthWhileFourHeld.isInverted = true
        let gate = FanOutReleaseGate()
        for route in routes {
            rose.server.hold(route) { [server = rose.server] in
                let arrival = probe.arrived(route)
                if arrival.count <= 4 {
                    firstFour.fulfill()
                } else if arrival.answered == 0 {
                    fifthWhileFourHeld.fulfill()
                } else {
                    fifth.fulfill()
                }
                if gate.isOpen {
                    server.release(route)
                }
            }
        }

        let post = Task { try await rose.sender.postStory(story, to: accepted.map(\.aci)) }
        await fulfillment(of: [firstFour], timeout: 10)
        await fulfillment(of: [fifthWhileFourHeld], timeout: 1)
        let inFlight = probe.routes
        XCTAssertEqual(inFlight.count, 4, "no fifth PUT while four are unanswered")
        XCTAssertEqual(Set(inFlight), Set(routes.prefix(4)), "the first four recipients in audience order")
        probe.released()
        rose.server.release(inFlight[0])
        await fulfillment(of: [fifth], timeout: 10)
        gate.open()
        for route in routes {
            rose.server.release(route)
        }

        try await post.value
        XCTAssertEqual(probe.releasedWhenArriving.last, 1, "the fifth was sent only after one answer")
        XCTAssertEqual(puts(rose).count, 5, "every recipient was attempted")
    }

    /// The first recipient fails while the next three are held: its failure is the one `postStory` collects to make
    /// room for the fifth (the fan-out's limit branch), and it is still thrown once everything finished.
    func testAFailureCollectedToMakeRoomForTheFifthRecipientIsStillThrown() async throws {
        let (rose, accepted) = try await audience()
        let routes = accepted.map { rose.putMessages(to: $0.aci) }
        let story = try Self.story()
        rose.server.replace(routes[0], .json(500, "{}"))
        let held = expectation(description: "recipients two to five are in flight")
        held.expectedFulfillmentCount = 4
        let gate = FanOutReleaseGate()
        for route in routes.dropFirst() {
            rose.server.hold(route) { [server = rose.server] in
                held.fulfill()
                if gate.isOpen {
                    server.release(route)
                }
            }
        }

        let post = Task { try await rose.sender.postStory(story, to: accepted.map(\.aci)) }
        // The fifth PUT can only start after the first recipient's failure was taken from the group.
        await fulfillment(of: [held], timeout: 10)
        gate.open()
        for route in routes.dropFirst() {
            rose.server.release(route)
        }

        do {
            try await post.value
            XCTFail("a failed recipient was reported as a successful post")
        } catch {
            XCTAssertEqual(error as? MessageSendFailure, .network)
        }
        XCTAssertEqual(puts(rose).count, 5, "every recipient was still attempted")
    }
}

/// The held story PUTs in arrival order, and how many had been answered when each one arrived.
private final class FanOutProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var arrivals: [String] = []
    private var answered = 0
    private var answeredAtArrival: [Int] = []

    var routes: [String] {
        lock.withLock { arrivals }
    }

    var releasedWhenArriving: [Int] {
        lock.withLock { answeredAtArrival }
    }

    /// Records `route`'s arrival; returns how many have arrived so far and how many had been answered by then.
    func arrived(_ route: String) -> (count: Int, answered: Int) {
        lock.withLock {
            arrivals.append(route)
            answeredAtArrival.append(answered)
            return (arrivals.count, answered)
        }
    }

    func released() {
        lock.withLock { answered += 1 }
    }
}

/// Once open, a held route that parks later is answered at once, so a test that timed out never hangs its post.
private final class FanOutReleaseGate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false

    var isOpen: Bool {
        lock.withLock { opened }
    }

    func open() {
        lock.withLock { opened = true }
    }
}
