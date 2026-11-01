import Foundation
@testable import MsgrConversationFeature
import MsgrCore
import MsgrSecurity
import MsgrStorage
import XCTest

/// MSGR-2.12-IOS: the conversation header — the second surface the ticket names — reads the same one fallback chain as
/// the chat list: a contact added from device contacts with no profile name or username is headed by their contact
/// name, never "Unknown", and a later profile name replaces it. Seeded through the production store APIs over a real
/// encrypted database; the header is formatted from the store's own `ConversationSnapshot`.
final class ConversationHeaderContactNameTests: XCTestCase {
    private static let peer = "6f1c2b9e-8d3a-4c57-9e21-0a4b5c6d7e8f"

    private var directory: URL?
    private var database: MsgrDatabase?

    private let presenter = ConversationPresenter(
        calendar: Calendar(identifier: .gregorian),
        locale: Locale(identifier: "en_GB"),
        tintCount: 5
    )

    override func setUpWithError() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ConversationHeaderContactNameTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: InMemoryKeychain()
        )
    }

    override func tearDownWithError() throws {
        database = nil
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func headerName(_ id: String) throws -> String {
        try presenter.header(for: MessageStore(database: XCTUnwrap(database)).snapshot(conversationID: id)).name
    }

    func testTheHeaderReadsTheContactNameAndThenTheProfileName() throws {
        let database = try XCTUnwrap(database)
        let id = try ConversationStore(database: database)
            .openOrCreateDirectConversation(aci: Self.peer, knownContactName: "Mara Boone")

        XCTAssertEqual(try headerName(id), "Mara Boone")
        XCTAssertNotEqual(try headerName(id), ConversationPresenter.unknownName)

        let peers = PeerProfileStore(database: database)
        let key = Data(repeating: 0x33, count: PeerProfileStore.keyLength)
        try peers.learnProfileKey(aci: Self.peer, key: key)
        try peers.recordFetch(
            aci: Self.peer,
            key: key,
            profile: FetchedProfile(name: ProfileName("Mara Real"), about: nil, avatar: nil),
            now: 1
        )

        XCTAssertEqual(try headerName(id), "Mara Real")
    }

    func testWithNoNameSourceTheHeaderReadsUnknown() throws {
        let id = try ConversationStore(database: XCTUnwrap(database)).openOrCreateDirectConversation(aci: Self.peer)

        XCTAssertEqual(try headerName(id), ConversationPresenter.unknownName)
    }
}
