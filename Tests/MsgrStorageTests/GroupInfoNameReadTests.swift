import Foundation
import GRDB
import MsgrSecurity
@testable import MsgrStorage
import XCTest

/// A group-info refresh resolves every member's private name with a fixed number of database reads.
final class GroupInfoNameReadTests: XCTestCase {
    private var directory: URL?
    private var database: MsgrDatabase?
    private let groupID = "0f7a2b8e-6c1d-4f3a-9b2e-5d4c3b2a1f00"
    private let own = "00000000-0000-4000-8000-000000000000"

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

    private func aci(_ index: Int) -> String {
        "00000000-0000-4000-8000-\(String(format: "%012d", index + 1))"
    }

    private func save(_ groups: GroupStore, members: [GroupMember]) throws -> String {
        try groups.save(GroupRecord(id: groupID, key: nil, revision: 1, name: "Tenants", members: members))
    }

    private func measuredInfo(_ groups: GroupStore, conversationID: String) throws -> (GroupInfoSnapshot, Int) {
        let database = try XCTUnwrap(database)
        let recorder = StatementRecorder()
        database.queue.inDatabase { db in
            db.trace { event in
                if case let .statement(statement) = event {
                    recorder.record(statement.sql)
                }
            }
        }
        defer { database.queue.inDatabase { db in db.trace(nil) } }
        let snapshot = try groups.info(conversationID: conversationID, localAci: own)
        return (snapshot, recorder.statements.filter { $0.uppercased().hasPrefix("SELECT") }.count)
    }

    func testDatabaseReadsDoNotGrowWithTheNamedRoster() throws {
        let groups = try GroupStore(database: XCTUnwrap(database))
        var readCounts: [Int] = []
        for count in [1, 64] {
            let members = (0 ..< count).map { GroupMember(aci: aci($0), role: .member, displayName: "Roster \($0)") }
            let conversationID = try save(groups, members: members)

            let (info, reads) = try measuredInfo(groups, conversationID: conversationID)

            XCTAssertEqual(info.members.map(\.name), members.map(\.displayName))
            XCTAssertGreaterThan(reads, 0, "the connection trace did not observe the info read")
            readCounts.append(reads)
        }
        XCTAssertEqual(readCounts[0], readCounts[1], "info performed database reads for individual members")
    }

    func testBatchResolutionPreservesPrecedenceFallbacksAndRosterOrder() throws {
        let database = try XCTUnwrap(database)
        let groups = GroupStore(database: database)
        let members = (0 ..< 7).map {
            GroupMember(aci: aci($0), role: .member, displayName: $0 == 6 ? "  " : " Roster \($0) ")
        }
        let conversationID = try save(groups, members: members)
        // Per member: nickname, profile name, username, contact name.
        let sources: [[String?]] = [
            ["Mars", "Profile 0", "mara.42", "Contact 0"],
            ["  ", " Profile 1 ", "mara.42", "Contact 1"],
            [nil, "  ", "mara.42", "Contact 2"],
            [nil, nil, nil, " Contact 3 "],
        ]
        try database.queue.write { db in
            for (index, source) in sources.enumerated() {
                try db.execute(
                    sql: """
                    INSERT INTO peer_profiles (aci, nickname, name, username, contact_name) VALUES (?, ?, ?, ?, ?)
                    """,
                    arguments: [aci(index), source[0], source[1], source[2], source[3]]
                )
            }
            // Legacy direct titles remain a fallback only when none of the shared resolver's sources is known.
            for index in 0 ..< 7 {
                try db.execute(
                    sql: "INSERT INTO conversations (id, kind, recipient_aci, title) VALUES (?, 'direct', ?, ?)",
                    arguments: ["direct-\(index)", aci(index), index < 5 ? " Direct \(index) " : "  "]
                )
            }
        }

        let (info, reads) = try measuredInfo(groups, conversationID: conversationID)

        XCTAssertEqual(
            info.members.map(\.name),
            ["Mars", "Profile 1", "mara.42", "Contact 3", "Direct 4", "Roster 5", nil]
        )
        for (index, member) in info.members.enumerated() {
            XCTAssertEqual(member.name, try groups.memberName(groupID: groupID, aci: aci(index)))
        }
        try PeerProfileStore(database: database).setNickname(aci: aci(0), nickname: nil, now: 2000)
        let (afterRemoval, afterReads) = try measuredInfo(groups, conversationID: conversationID)
        XCTAssertEqual(afterRemoval.members.first?.name, "Profile 0")
        XCTAssertEqual(afterRemoval.members.map(\.memberID), info.members.map(\.memberID))
        XCTAssertEqual(afterReads, reads)
    }
}
