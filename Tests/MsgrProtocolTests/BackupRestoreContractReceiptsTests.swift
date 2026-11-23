import CryptoKit
import Foundation
import XCTest

/// MSGR-9.6-IOS AC7 / AC8: the ticket exposes nothing and depends on ten published contracts (MSGR-1.12-SERVER's
/// backups info and media download-url, MSGR-9.4-IOS's archive codec, MSGR-9.5-IOS's paid media, MSGR-9.2-ANDROID's
/// archive records and MSGR-5.5-IOS's chunked AEAD). scripts/backup_restore_contract_receipts.py runs the kit's
/// contract_gate.py for every pair on isolated store copies and writes
/// docs/evidence/msgr-9-6-ios/contract-receipts.json. These tests pin those receipts to the CURRENT candidate and
/// generator bytes, so an edited contract without regenerated receipts fails — and a receipt file that lost a pair, a
/// hash, a break or a coverage label fails too.
final class BackupRestoreContractReceiptsTests: XCTestCase {
    private static let ticket = "MSGR-9.6-IOS"
    private static let candidatePath = "contracts/msgr-9-6-ios.yaml"
    private static let receiptsPath = "docs/evidence/msgr-9-6-ios/contract-receipts.json"
    private static let producers: Set<String> = [
        "MSGR-1.12-SERVER", "MSGR-9.4-IOS", "MSGR-9.5-IOS", "MSGR-9.2-ANDROID", "MSGR-5.5-IOS",
    ]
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
        XCTAssertEqual(candidate["record"] as? String, Self.candidatePath)
        XCTAssertEqual(candidate["coverage"] as? String, "implemented-candidate-proposal")
        XCTAssertEqual(candidate["sha256"] as? String, try Self.sha256(Self.candidatePath))
        let generator = try XCTUnwrap(receipts["generator"] as? [String: Any])
        XCTAssertEqual(generator["sha256"] as? String, try Self.sha256("scripts/backup_restore_contract_receipts.py"))
        XCTAssertEqual(receipts["allPass"] as? Bool, true)
        XCTAssertTrue(try Self.scenarios().allSatisfy { $0["pass"] as? Bool == true })
        let producers = try XCTUnwrap(receipts["producerRecords"] as? [[String: Any]])
        XCTAssertEqual(Set(producers.compactMap { $0["key"] as? String }), Self.producers)
        XCTAssertTrue(producers.allSatisfy { ($0["sha256"] as? String)?.count == 64 })
        let referenced = try XCTUnwrap(receipts["referencedFiles"] as? [[String: Any]])
        XCTAssertEqual(referenced.count, 3)
        XCTAssertTrue(referenced.allSatisfy { ($0["storeSha256"] as? String)?.count == 64 })
        let text = try String(contentsOf: Self.root.appendingPathComponent(Self.receiptsPath), encoding: .utf8)
        for hostPath in ["/Users/", "/private/", "/var/folders/", "/home/"] {
            XCTAssertFalse(text.contains(hostPath), "the receipts retain a host path (\(hostPath))")
        }
    }

    func testTheCandidateDeclaresExactlyTheAssignedStructuredDependencies() throws {
        let text = try String(contentsOf: Self.root.appendingPathComponent(Self.candidatePath), encoding: .utf8)
        XCTAssertTrue(text.contains("\nexposes: []\n"), "the ticket exposes no handoff")
        for name in [
            "msgr-server-backups-info-response-v1", "msgr-server-backups-media-download-url-response-v1",
            "msgr-ios-backup-archive-v1", "msgr-ios-backup-paid-media-v1", "archive-header", "archive-conversation",
            "archive-message", "archive-reaction", "archive-pin", "chunked-aead-v1",
        ] {
            XCTAssertTrue(text.contains("- name: \(name)\n  requires:\n"), "\(name) is not a {name, requires} entry")
        }
        XCTAssertFalse(text.contains("- MSGR-"), "a bare ticket key is not a contract dependency")
        XCTAssertFalse(text.contains("type: artifact"))
    }

    func testEveryAssignedContractIsResolvedToItsPair() throws {
        let assigned = try XCTUnwrap(Self.receipts()["assignedContracts"] as? [[String: String]])
        XCTAssertEqual(assigned.count, 10)
        XCTAssertEqual(
            Set(assigned.map { "\($0["name"] ?? ""):\($0["producer"] ?? "")->\($0["consumer"] ?? "")" }),
            [
                "msgr-server-backups-info-response-v1:MSGR-1.12-SERVER->MSGR-9.6-IOS",
                "msgr-server-backups-media-download-url-response-v1:MSGR-1.12-SERVER->MSGR-9.6-IOS",
                "msgr-ios-backup-archive-v1:MSGR-9.4-IOS->MSGR-9.6-IOS",
                "msgr-ios-backup-paid-media-v1:MSGR-9.5-IOS->MSGR-9.6-IOS",
                "archive-header:MSGR-9.2-ANDROID->MSGR-9.6-IOS",
                "archive-conversation:MSGR-9.2-ANDROID->MSGR-9.6-IOS",
                "archive-message:MSGR-9.2-ANDROID->MSGR-9.6-IOS",
                "archive-reaction:MSGR-9.2-ANDROID->MSGR-9.6-IOS",
                "archive-pin:MSGR-9.2-ANDROID->MSGR-9.6-IOS",
                "chunked-aead-v1:MSGR-5.5-IOS->MSGR-9.6-IOS",
            ]
        )
        let compatible = try Self.scenarios().filter { Self.title($0).hasPrefix("compatible") }
        XCTAssertEqual(compatible.count, Self.producers.count)
        for scenario in compatible {
            XCTAssertEqual(scenario["exit"] as? Int, 0, Self.title(scenario))
            let consumers = try XCTUnwrap(scenario["consumers"] as? [String: [[String: Any]]])
            for (name, rows) in consumers {
                let candidate = rows.first { $0["key"] as? String == Self.ticket }
                XCTAssertEqual(candidate?["coverage"] as? String, "implemented-candidate-proposal", name)
                XCTAssertEqual((candidate?["sha256"] as? String)?.count, 64, name)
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
        XCTAssertEqual(bare["exit"] as? Int, 0)
        let verdict = bare["verdict"] as? [String: Any] ?? [:]
        XCTAssertTrue((verdict["contracts"] as? [Any] ?? []).isEmpty, "the no-op run must have checked nothing")
    }

    func testDeliberateBreaksFailTheGateAndNameTheConsumer() throws {
        let breaking = try Self.scenarios().filter { $0["expectedExit"] as? Int == 1 }
        XCTAssertGreaterThanOrEqual(breaking.count, 25)
        for scenario in breaking {
            let verdict = try XCTUnwrap(scenario["verdict"] as? [String: Any])
            XCTAssertEqual(scenario["exit"] as? Int, 1, Self.title(scenario))
            XCTAssertEqual(verdict["breaking"] as? Bool, true)
            XCTAssertTrue(
                (verdict["breaking_consumers"] as? [String] ?? []).contains(Self.ticket), Self.title(scenario)
            )
            let mutated = try XCTUnwrap(scenario["mutated"] as? [String: Any])
            XCTAssertEqual((mutated["sha256"] as? String)?.count, 64)
        }
        let titles = breaking.map(Self.title)
        for kind in [
            "required-field removal (info response",
            "required-field removal (media download-url",
            "required-field removal (archive codec",
            "required-field removal (paid media",
            "required-field removal (Android message",
            "required-field removal (chunked AEAD",
            "wire-name mismatch (info response archiveDownloadUrl",
            "wire-name mismatch (media downloadUrl",
            "wire-name mismatch (Android pin",
            "wire-name mismatch, consumer side",
            "nullable boundary (media downloadUrl",
            "optional boundary (info response",
            "optional boundary, consumer side (candidate asserts archiveDownloadUrl",
            "enum boundary (info response tier",
            "enum boundary (archive codec message.status",
            "enum boundary (Android header tier",
            "enum boundary, consumer side",
        ] {
            XCTAssertTrue(titles.contains { $0.hasPrefix(kind) }, kind)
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
        XCTAssertEqual((readBack["sha256"] as? String)?.count, 64)
        let referenced = try XCTUnwrap(readBack["referencedFiles"] as? [String: Any])
        XCTAssertEqual(referenced.count, 3)
        XCTAssertTrue(
            referenced.values.allSatisfy { ($0 as? String)?.count == 64 }, "a referenced file was not read back"
        )
        let regated = scenarios.filter { Self.title($0).contains("PUBLISHED MSGR-9.6-IOS record") }
        XCTAssertEqual(regated.count, Self.producers.count)
        XCTAssertTrue(regated.allSatisfy { $0["exit"] as? Int == 0 })
    }
}
