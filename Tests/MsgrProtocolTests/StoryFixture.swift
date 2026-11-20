import Foundation
import MsgrAPI
import MsgrCore
@testable import MsgrProtocol
import MsgrStorage
import XCTest

enum StoryFixture {
    static let now: Int64 = 1_767_225_600_000
    static let group = "5e1b8a3c-0d2f-4b6a-9c7e-1f2a3b4c5d6e"

    struct Vector: Decodable {
        let id: String
        let json: String
        let bytes: Int?
        let padded: Int?
        let valid: Bool
        var data: Data {
            Data(json.utf8)
        }
    }

    static var root: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func vectors() throws -> [Vector] {
        try JSONDecoder().decode([Vector].self, from: Data(contentsOf: root.appendingPathComponent(
            "Tests/Fixtures/story-vectors.json"
        )))
    }

    static func vector(_ id: String) throws -> Data {
        try XCTUnwrap(vectors().first { $0.id == id }).data
    }

    static func text(timestamp: Int64 = now) throws -> ContentDocument {
        try .story(XCTUnwrap(ContentDocument.Story(timestamp: timestamp, text: .init(
            body: "Rally at noon", background: "#3E6B14", font: "display"
        ))))
    }

    static func processor(
        _ party: MessagingParty,
        discard: @escaping @Sendable (StoryDiscardReason) -> Void = { _ in }
    ) -> EnvelopeProcessor {
        EnvelopeProcessor(
            store: party.party.store,
            messages: party.messages,
            sender: party.sender,
            localAci: party.aci,
            localDeviceId: party.deviceId,
            clock: PreKeyClock { Date(timeIntervalSince1970: Double(now) / 1000) },
            onStoryDiscard: discard
        )
    }

    static func envelope(_ bytes: Data, pair: DeliveryPair) async throws -> IncomingEnvelope {
        try await pair.alice.sender.submit(encoded: bytes, timestamp: now, to: pair.bob.aci, envelopeType: "story")
        return try MessagingFixture.lastEnvelope(from: pair.alice, to: pair.bob)
    }
}
