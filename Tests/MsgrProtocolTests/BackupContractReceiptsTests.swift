import CryptoKit
import Foundation
import XCTest

/// MSGR-9.4-IOS exposes msgr-ios-backup-archive-v1 / msgr-ios-backup-coordinator-v1 and depends on nine published
/// contracts (MSGR-1.12-SERVER's backup routes, MSGR-9.2-ANDROID's archive lines, MSGR-5.5-IOS's chunked-aead-v1).
/// scripts/backup_contract_receipts.py runs the kit's contract_gate.py for every pair on isolated store copies and
/// writes docs/evidence/msgr-9-4-ios/contract-receipts.json. These tests pin those receipts to the CURRENT candidate,
/// expectation fixtures and generator bytes, so an edited contract without regenerated receipts fails.
final class BackupContractReceiptsTests: XCTestCase {
    private static let ticket = "MSGR-9.4-IOS"
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static func receipts() throws -> [String: Any] {
        let url = root.appendingPathComponent("docs/evidence/msgr-9-4-ios/contract-receipts.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private static func sha256(_ relative: String) throws -> String {
        let data = try Data(contentsOf: root.appendingPathComponent(relative))
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func scenarios() throws -> [[String: Any]] {
        try XCTUnwrap(receipts()["scenarios"] as? [[String: Any]])
    }

    private static func title(_ scenario: [String: Any]) -> String {
        scenario["scenario"] as? String ?? ""
    }

    func testTheReceiptsAreForTheCurrentCandidateFixturesAndGenerator() throws {
        let receipts = try Self.receipts()
        let candidate = try XCTUnwrap(receipts["candidate"] as? [String: Any])
        XCTAssertEqual(candidate["record"] as? String, "contracts/msgr-9-4-ios.yaml")
        XCTAssertEqual(candidate["coverage"] as? String, "implemented-candidate-proposal")
        XCTAssertEqual(candidate["sha256"] as? String, try Self.sha256("contracts/msgr-9-4-ios.yaml"))
        let generator = try XCTUnwrap(receipts["generator"] as? [String: Any])
        XCTAssertEqual(generator["sha256"] as? String, try Self.sha256("scripts/backup_contract_receipts.py"))
        let fixtures = try XCTUnwrap(receipts["expectationFixtures"] as? [[String: Any]])
        XCTAssertEqual(fixtures.count, 2)
        for fixture in fixtures {
            let record = try XCTUnwrap(fixture["record"] as? String)
            XCTAssertEqual(fixture["coverage"] as? String, "expectation-fixture")
            XCTAssertEqual(fixture["sha256"] as? String, try Self.sha256(record), record)
        }
        XCTAssertEqual(receipts["allPass"] as? Bool, true)
        XCTAssertTrue(try Self.scenarios().allSatisfy { $0["pass"] as? Bool == true })
        let text = try String(
            contentsOf: Self.root.appendingPathComponent("docs/evidence/msgr-9-4-ios/contract-receipts.json"),
            encoding: .utf8
        )
        for hostPath in ["/Users/", "/private/", "/var/folders/", "/home/"] {
            XCTAssertFalse(text.contains(hostPath), "the receipts retain a host path (\(hostPath))")
        }
    }

    func testEveryAssignedContractIsResolvedToItsPair() throws {
        let assigned = try XCTUnwrap(Self.receipts()["assignedContracts"] as? [[String: String]])
        XCTAssertEqual(
            Set(assigned.map { "\($0["name"] ?? ""):\($0["producer"] ?? "")->\($0["consumer"] ?? "")" }),
            [
                "msgr-ios-backup-archive-v1:MSGR-9.4-IOS->MSGR-9.6-IOS",
                "msgr-ios-backup-coordinator-v1:MSGR-9.4-IOS->MSGR-9.7-IOS",
                "msgr-server-backups-auth-v1:MSGR-1.12-SERVER->MSGR-9.4-IOS",
                "msgr-server-backups-upload-url-v1:MSGR-1.12-SERVER->MSGR-9.4-IOS",
                "msgr-server-backups-upload-url-response-v1:MSGR-1.12-SERVER->MSGR-9.4-IOS",
                "archive-header:MSGR-9.2-ANDROID->MSGR-9.4-IOS",
                "archive-conversation:MSGR-9.2-ANDROID->MSGR-9.4-IOS",
                "archive-message:MSGR-9.2-ANDROID->MSGR-9.4-IOS",
                "archive-reaction:MSGR-9.2-ANDROID->MSGR-9.4-IOS",
                "archive-pin:MSGR-9.2-ANDROID->MSGR-9.4-IOS",
                "chunked-aead-v1:MSGR-5.5-IOS->MSGR-9.4-IOS",
            ]
        )
        let compatible = try Self.scenarios().filter { Self.title($0).hasPrefix("compatible") }
        XCTAssertEqual(compatible.count, 4)
        for scenario in compatible {
            XCTAssertEqual(scenario["exit"] as? Int, 0, Self.title(scenario))
            let consumers = try XCTUnwrap(scenario["consumers"] as? [String: [[String: Any]]])
            for (name, rows) in consumers {
                XCTAssertFalse(rows.isEmpty, name)
                for row in rows {
                    let coverage = row["coverage"] as? String ?? ""
                    XCTAssertTrue(
                        ["registered-store", "implemented-candidate-proposal", "expectation-fixture"]
                            .contains(coverage),
                        name
                    )
                }
            }
        }
    }

    func testANoConsumerZeroExitIsNotCountedAsEvidence() throws {
        let bare = try XCTUnwrap(Self.scenarios().first { Self.title($0).hasPrefix("no-consumer") })
        XCTAssertEqual(bare["countsAsEvidence"] as? Bool, false)
    }

    func testDeliberateBreaksFailTheGateAndNameTheConsumer() throws {
        let breaking = try Self.scenarios().filter { $0["expectedExit"] as? Int == 1 }
        XCTAssertGreaterThanOrEqual(breaking.count, 20)
        for scenario in breaking {
            let verdict = try XCTUnwrap(scenario["verdict"] as? [String: Any])
            let consumer = try XCTUnwrap(scenario["expectedConsumer"] as? String)
            XCTAssertEqual(scenario["exit"] as? Int, 1, Self.title(scenario))
            XCTAssertEqual(verdict["breaking"] as? Bool, true)
            XCTAssertTrue((verdict["breaking_consumers"] as? [String] ?? []).contains(consumer), Self.title(scenario))
        }
        let titles = breaking.map(Self.title)
        for kind in [
            "required-field removal (archive",
            "required-field removal (upload-url",
            "wire-name mismatch (archive",
            "wire-name mismatch, consumer side",
            "optional boundary, consumer side (restore asserts conversation.peerAci",
            "nullable boundary, consumer side (scheduler asserts lastSuccess",
            "enum boundary (archive header.tier",
            "enum boundary (archive conversation.kind",
            "enum boundary (archive message.status",
            "enum boundary (BackupRunFailure",
            "enum boundary (BackupNowError",
            "enum boundary (Android publishes archive-header tier",
        ] {
            XCTAssertTrue(titles.contains { $0.hasPrefix(kind) }, kind)
        }
    }

    func testANarrowerProducerEnumIsDangerousButNonBlocking() throws {
        let narrower = try Self.scenarios().filter { $0["expectedSeverity"] as? String == "dangerous" }
        XCTAssertEqual(narrower.count, 2)
        for scenario in narrower {
            let verdict = try XCTUnwrap(scenario["verdict"] as? [String: Any])
            XCTAssertEqual(scenario["exit"] as? Int, 0, Self.title(scenario))
            XCTAssertEqual(verdict["severity"] as? String, "dangerous")
        }
    }

    func testAnUnverifiableAssertionCouldNotRunAndNeverPasses() throws {
        let unverifiable = try Self.scenarios().filter { $0["expectedExit"] as? Int == 2 }
        XCTAssertGreaterThanOrEqual(unverifiable.count, 4)
        for scenario in unverifiable {
            let verdict = try XCTUnwrap(scenario["verdict"] as? [String: Any])
            let consumer = try XCTUnwrap(scenario["expectedConsumer"] as? String)
            XCTAssertEqual(scenario["exit"] as? Int, 2, Self.title(scenario))
            XCTAssertEqual(verdict["error"] as? Bool, true)
            XCTAssertEqual(verdict["breaking"] as? Bool, false)
            let details = verdict["details"] as? [String] ?? []
            XCTAssertTrue(details.contains { $0.contains("could not run") && $0.contains(consumer) })
        }
    }

    func testThePublishRehearsalReadsBackTheCandidate() throws {
        let scenarios = try Self.scenarios()
        let publish = try XCTUnwrap(scenarios.first { Self.title($0).contains("--publish") })
        XCTAssertEqual(publish["exit"] as? Int, 0)
        let verdict = try XCTUnwrap(publish["verdict"] as? [String: Any])
        XCTAssertEqual(verdict["published"] as? Bool, true)
        let readBack = try XCTUnwrap(publish["readBack"] as? [String: Any])
        XCTAssertEqual(readBack["recordEqualsCandidate"] as? Bool, true)
        XCTAssertEqual(readBack["otherRecordsUnchanged"] as? Bool, true)
        let regated = scenarios.filter { Self.title($0).contains("PUBLISHED MSGR-9.4-IOS record") }
        XCTAssertEqual(regated.count, 4)
        XCTAssertTrue(regated.allSatisfy { $0["exit"] as? Int == 0 })
    }
}
