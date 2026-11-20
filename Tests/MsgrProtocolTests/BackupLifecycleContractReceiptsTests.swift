import CryptoKit
import Foundation
import XCTest

/// MSGR-9.7-IOS exposes nothing and depends on four published contracts (MSGR-1.12-SERVER's backups info / delete,
/// MSGR-9.4-IOS's coordinator, MSGR-9.5-IOS's paid media). scripts/backup_lifecycle_contract_receipts.py runs the
/// kit's contract_gate.py for every pair on isolated store copies and writes
/// docs/evidence/msgr-9-7-ios/contract-receipts.json. These tests pin those receipts to the CURRENT candidate and
/// generator bytes, so an edited contract without regenerated receipts fails.
final class BackupLifecycleContractReceiptsTests: XCTestCase {
    private static let ticket = "MSGR-9.7-IOS"
    private static let receiptsPath = "docs/evidence/msgr-9-7-ios/contract-receipts.json"
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static func receipts() throws -> [String: Any] {
        let url = root.appendingPathComponent(receiptsPath)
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

    func testTheReceiptsAreForTheCurrentCandidateAndGenerator() throws {
        let receipts = try Self.receipts()
        let candidate = try XCTUnwrap(receipts["candidate"] as? [String: Any])
        XCTAssertEqual(candidate["record"] as? String, "contracts/msgr-9-7-ios.yaml")
        XCTAssertEqual(candidate["coverage"] as? String, "implemented-candidate-proposal")
        XCTAssertEqual(candidate["sha256"] as? String, try Self.sha256("contracts/msgr-9-7-ios.yaml"))
        let generator = try XCTUnwrap(receipts["generator"] as? [String: Any])
        XCTAssertEqual(
            generator["sha256"] as? String, try Self.sha256("scripts/backup_lifecycle_contract_receipts.py")
        )
        XCTAssertEqual(receipts["allPass"] as? Bool, true)
        XCTAssertTrue(try Self.scenarios().allSatisfy { $0["pass"] as? Bool == true })
        let producers = try XCTUnwrap(receipts["producerRecords"] as? [[String: Any]])
        XCTAssertEqual(Set(producers.compactMap { $0["key"] as? String }), [
            "MSGR-1.12-SERVER", "MSGR-9.4-IOS", "MSGR-9.5-IOS",
        ])
        XCTAssertTrue(producers.allSatisfy { ($0["sha256"] as? String)?.count == 64 })
        let referenced = try XCTUnwrap(receipts["referencedFiles"] as? [[String: Any]])
        XCTAssertEqual(referenced.count, 2)
        XCTAssertTrue(referenced.allSatisfy { ($0["storeSha256"] as? String)?.count == 64 })
        let text = try String(contentsOf: Self.root.appendingPathComponent(Self.receiptsPath), encoding: .utf8)
        for hostPath in ["/Users/", "/private/", "/var/folders/", "/home/"] {
            XCTAssertFalse(text.contains(hostPath), "the receipts retain a host path (\(hostPath))")
        }
    }

    func testEveryAssignedContractIsResolvedToItsPair() throws {
        let assigned = try XCTUnwrap(Self.receipts()["assignedContracts"] as? [[String: String]])
        XCTAssertEqual(
            Set(assigned.map { "\($0["name"] ?? ""):\($0["producer"] ?? "")->\($0["consumer"] ?? "")" }),
            [
                "msgr-server-backups-info-response-v1:MSGR-1.12-SERVER->MSGR-9.7-IOS",
                "msgr-server-backups-delete-v1:MSGR-1.12-SERVER->MSGR-9.7-IOS",
                "msgr-ios-backup-coordinator-v1:MSGR-9.4-IOS->MSGR-9.7-IOS",
                "msgr-ios-backup-paid-media-v1:MSGR-9.5-IOS->MSGR-9.7-IOS",
            ]
        )
        let compatible = try Self.scenarios().filter { Self.title($0).hasPrefix("compatible") }
        XCTAssertEqual(compatible.count, 3)
        for scenario in compatible {
            XCTAssertEqual(scenario["exit"] as? Int, 0, Self.title(scenario))
            let consumers = try XCTUnwrap(scenario["consumers"] as? [String: [[String: Any]]])
            for (name, rows) in consumers {
                XCTAssertTrue(rows.contains { $0["key"] as? String == Self.ticket }, "\(name) never saw the candidate")
                for row in rows {
                    XCTAssertTrue(
                        ["registered-store", "implemented-candidate-proposal", "expectation-fixture"]
                            .contains(row["coverage"] as? String ?? ""),
                        name
                    )
                }
            }
            let verdict = try XCTUnwrap(scenario["verdict"] as? [String: Any])
            XCTAssertFalse((verdict["contracts"] as? [Any] ?? []).isEmpty, "\(Self.title(scenario)) checked nothing")
        }
    }

    func testTheNoOpRunIsNotCountedAsEvidence() throws {
        let bare = try XCTUnwrap(Self.scenarios().first { Self.title($0).hasPrefix("no-op") })
        XCTAssertEqual(bare["countsAsEvidence"] as? Bool, false)
    }

    func testDeliberateBreaksFailTheGateAndNameTheConsumer() throws {
        let breaking = try Self.scenarios().filter { $0["expectedExit"] as? Int == 1 }
        XCTAssertGreaterThanOrEqual(breaking.count, 15)
        for scenario in breaking {
            let verdict = try XCTUnwrap(scenario["verdict"] as? [String: Any])
            XCTAssertEqual(scenario["exit"] as? Int, 1, Self.title(scenario))
            XCTAssertEqual(verdict["breaking"] as? Bool, true)
            XCTAssertTrue(
                (verdict["breaking_consumers"] as? [String] ?? []).contains(Self.ticket), Self.title(scenario)
            )
        }
        let titles = breaking.map(Self.title)
        for kind in [
            "required-field removal (info response",
            "required-field removal (DELETE",
            "required-field removal (paid media",
            "wire-name mismatch (info response",
            "wire-name mismatch (DELETE",
            "wire-name mismatch, consumer side",
            "nullable boundary (info response",
            "optional boundary (info response",
            "optional boundary, consumer side",
            "enum boundary (info response tier",
            "enum boundary (BackupRunFailure",
            "enum boundary, consumer side (candidate decodes tier",
            "enum boundary, consumer side (candidate switch over BackupNowError",
        ] {
            XCTAssertTrue(titles.contains { $0.hasPrefix(kind) }, kind)
        }
    }

    func testANarrowerProducerEnumIsDangerousButNonBlocking() throws {
        let narrower = try Self.scenarios().filter { $0["expectedSeverity"] as? String == "dangerous" }
        XCTAssertEqual(narrower.count, 1)
        for scenario in narrower {
            let verdict = try XCTUnwrap(scenario["verdict"] as? [String: Any])
            XCTAssertEqual(scenario["exit"] as? Int, 0, Self.title(scenario))
            XCTAssertEqual(verdict["severity"] as? String, "dangerous")
        }
    }

    func testAnUnverifiableAssertionCouldNotRunAndNeverPasses() throws {
        let unverifiable = try Self.scenarios().filter { $0["expectedExit"] as? Int == 2 }
        XCTAssertGreaterThanOrEqual(unverifiable.count, 2)
        for scenario in unverifiable {
            let verdict = try XCTUnwrap(scenario["verdict"] as? [String: Any])
            XCTAssertEqual(scenario["exit"] as? Int, 2, Self.title(scenario))
            XCTAssertEqual(verdict["error"] as? Bool, true)
            XCTAssertEqual(verdict["breaking"] as? Bool, false)
            let details = verdict["details"] as? [String] ?? []
            XCTAssertTrue(details.contains { $0.contains("could not run") && $0.contains(Self.ticket) })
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
        // The store keeps the gate's normalized serialization: compared as a record, its own bytes hashed.
        XCTAssertEqual((readBack["sha256"] as? String)?.count, 64)
        let referenced = try XCTUnwrap(readBack["referencedFiles"] as? [String: Any])
        XCTAssertEqual(referenced.count, 2)
        XCTAssertTrue(
            referenced.values.allSatisfy { ($0 as? String)?.count == 64 }, "a referenced file was not read back"
        )
        let regated = scenarios.filter { Self.title($0).contains("PUBLISHED MSGR-9.7-IOS record") }
        XCTAssertEqual(regated.count, 3)
        XCTAssertTrue(regated.allSatisfy { $0["exit"] as? Int == 0 })
    }
}
