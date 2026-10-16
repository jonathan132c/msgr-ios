import Foundation
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// MSGR-2.9-IOS: contact discovery's matches are hashes and acis only, replaced whole on every run.
final class DiscoveredContactStoreTests: XCTestCase {
    private var directory: URL?
    private var database: MsgrDatabase?

    override func setUpWithError() throws {
        let directory = try Fixture.tempDirectory()
        self.directory = directory
        database = try MsgrDatabase.open(at: Fixture.databaseURL(in: directory), keychain: InMemoryKeychain())
    }

    override func tearDownWithError() throws {
        try database?.close()
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func testARunReplacesTheWholeSetAndDropsANonUUIDAci() throws {
        let store = try DiscoveredContactStore(database: XCTUnwrap(database))
        let aci = "6F1C2B9E-8D3A-4C57-9E21-0A4B5C6D7E8F"
        try store.replaceMatches([
            DiscoveredMatch(numberHash: "hashA=", aci: aci),
            DiscoveredMatch(numberHash: "hashB=", aci: "not-an-aci"),
        ], now: 5)
        XCTAssertEqual(try store.matches(), [DiscoveredMatch(numberHash: "hashA=", aci: aci.lowercased())])

        try store.replaceMatches([DiscoveredMatch(numberHash: "hashC=", aci: aci)], now: 6)
        XCTAssertEqual(try store.matches().map(\.numberHash), ["hashC="], "an opted-out match stayed")
        try store.replaceMatches([], now: 7)
        XCTAssertEqual(try store.matches(), [])
    }
}
