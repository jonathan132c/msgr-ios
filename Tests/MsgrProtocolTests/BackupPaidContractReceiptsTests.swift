import CryptoKit
import Foundation
import XCTest

/// Run scripts/backup_paid_contract_receipts.py before this evidence check. A pending or missing receipt is not green.
final class BackupPaidContractReceiptsTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    private static let assignedPairs: Set<String> = [
        "MSGR-9.5-IOS/msgr-ios-backup-paid-media-v1/MSGR-9.6-IOS",
        "MSGR-9.5-IOS/msgr-ios-backup-paid-media-v1/MSGR-9.7-IOS",
        "MSGR-1.12-SERVER/msgr-server-backups-tier-v1/MSGR-9.5-IOS",
        "MSGR-1.12-SERVER/msgr-server-backups-media-upload-url-v1/MSGR-9.5-IOS",
        "MSGR-1.12-SERVER/msgr-server-backups-upload-url-response-v1/MSGR-9.5-IOS",
        "MSGR-9.4-IOS/msgr-ios-backup-coordinator-v1/MSGR-9.5-IOS",
        "MSGR-9.4-IOS/msgr-ios-backup-archive-v1/MSGR-9.5-IOS",
        "MSGR-5.5-IOS/chunked-aead-v1/MSGR-9.5-IOS",
    ]

    private func receipt() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf:
            Self.root.appendingPathComponent("docs/evidence/msgr-9-5-ios/contract-receipts.json"))) as? [String: Any])
    }

    private func hash(_ path: String, root: URL = BackupPaidContractReceiptsTests.root) throws -> String {
        try SHA256.hash(data: Data(contentsOf: root.appendingPathComponent(path)))
            .map { String(format: "%02x", $0) }.joined()
    }

    func testReceiptsMatchCurrentInputs() throws {
        let receipt = try receipt()
        XCTAssertEqual(receipt["status"] as? String, "executed")
        XCTAssertEqual(receipt["allPass"] as? Bool, true)
        XCTAssertEqual(receipt["candidateSha256"] as? String, try hash("contracts/msgr-9-5-ios.yaml"))
        let files = (receipt["references"] as? [[String: String]] ?? [])
            + (receipt["generators"] as? [[String: String]] ?? [])
        XCTAssertFalse(files.isEmpty)
        for file in files {
            XCTAssertEqual(file["sha256"], try hash(XCTUnwrap(file["file"])))
        }
        let inputs = try XCTUnwrap(receipt["inputs"] as? [[String: String]])
        for input in inputs where input["coverage"] != "registered-store" {
            XCTAssertEqual(input["sha256"], try hash(XCTUnwrap(input["record"])))
        }
        // Lane worktrees can additionally bind retained upstream and engine inputs to their current store bytes.
        var ancestor = Self.root
        while ancestor.path != "/" {
            let engine = ancestor.appendingPathComponent(".claude/skills/run-ticket-lane/engine")
            if FileManager.default.fileExists(atPath: engine.appendingPathComponent("contract_gate.py").path) {
                for item in receipt["engine"] as? [[String: String]] ?? [] {
                    XCTAssertEqual(item["sha256"], try hash(XCTUnwrap(item["file"]), root: engine))
                }
                let instance = ancestor.appendingPathComponent("subprojects/boards/MSGR")
                for input in inputs where input["coverage"] == "registered-store" {
                    XCTAssertEqual(input["sha256"], try hash(XCTUnwrap(input["record"]), root: instance))
                }
                for item in receipt["upstreamReferences"] as? [[String: String]] ?? [] {
                    XCTAssertEqual(item["sha256"], try hash(XCTUnwrap(item["file"]), root: instance))
                }
                break
            }
            ancestor.deleteLastPathComponent()
        }
    }

    func testEveryAssignedPairWasChecked() throws {
        let receipt = try receipt()
        let pairs = try XCTUnwrap(receipt["pairs"] as? [[String: String]])
        XCTAssertEqual(pairs.count, 8, "six upstream handoffs and two explicitly identified downstream consumers")
        XCTAssertEqual(Set(pairs.map { pair in
            ["producer", "name", "consumer"].compactMap { pair[$0] }.joined(separator: "/")
        }), Self.assignedPairs)
        let scenarios = try XCTUnwrap(receipt["scenarios"] as? [[String: Any]])
        for pair in pairs {
            let relevant = scenarios.filter {
                ($0["name"] as? String) == pair["name"] && ($0["consumer"] as? String) == pair["consumer"]
            }
            XCTAssertTrue(relevant.contains {
                ($0["scenario"] as? String) == "compatible" && ($0["pass"] as? Bool) == true
            })
            XCTAssertTrue(relevant.contains { ($0["exit"] as? Int) == 1 && ($0["pass"] as? Bool) == true })
            for result in relevant where result["scenario"] as? String == "compatible" {
                let checked = try XCTUnwrap(result["checkedPairs"] as? [[String: String]])
                XCTAssertTrue(checked.contains { $0["name"] == pair["name"] && $0["consumer"] == pair["consumer"] })
                if pair["producer"] == "MSGR-9.5-IOS" {
                    let files = try XCTUnwrap(result["producerReferences"] as? [[String: String]])
                    XCTAssertEqual(Set(files.compactMap { $0["file"] }), [
                        "contracts/schemas/backup-paid-media-v1.json", "contracts/vectors/backup-paid-media-v1.json",
                    ])
                    for file in files {
                        XCTAssertEqual(file["sha256"], try hash(XCTUnwrap(file["file"])))
                    }
                }
            }
        }
    }

    func testMutationsNameAffectedConsumer() throws {
        let scenarios = try XCTUnwrap(receipt()["scenarios"] as? [[String: Any]])
        let breaking = scenarios.filter { $0["expectedExit"] as? Int == 1 }
        XCTAssertGreaterThan(breaking.count, 8)
        for scenario in breaking {
            XCTAssertEqual(scenario["exit"] as? Int, 1)
            let verdict = try XCTUnwrap(scenario["verdict"] as? [String: Any])
            let affected = try XCTUnwrap(verdict["breaking_consumers"] as? [String])
            XCTAssertTrue(try affected.contains(XCTUnwrap(scenario["consumer"] as? String)))
        }
    }

    func testUnverifiableAssertionsCannotPassAndNoOpsAreRejected() throws {
        let receipt = try receipt()
        let scenarios = try XCTUnwrap(receipt["scenarios"] as? [[String: Any]])
        XCTAssertTrue(scenarios.contains { ($0["exit"] as? Int) == 2 && ($0["pass"] as? Bool) == true })
        XCTAssertTrue(scenarios.allSatisfy { ($0["pass"] as? Bool) == true })
        for scenario in scenarios where scenario["expectedExit"] as? Int == 2 {
            XCTAssertEqual(scenario["exit"] as? Int, 2)
            XCTAssertEqual(scenario["countsAsCompatibilityEvidence"] as? Bool, false)
            let verdict = try XCTUnwrap(scenario["verdict"] as? [String: Any])
            XCTAssertEqual(verdict["error"] as? Bool, true)
        }
        let noOps = try XCTUnwrap(receipt["rejectedNoOps"] as? [[String: Any]])
        XCTAssertEqual(noOps.count, 2)
        XCTAssertTrue(noOps.allSatisfy { $0["rejectedAsCompatibilityEvidence"] as? Bool == true })
        let publication = try XCTUnwrap(receipt["publicationRehearsal"] as? [String: Any])
        XCTAssertEqual(publication["pass"] as? Bool, true)
        XCTAssertEqual(publication["schemasEqual"] as? Bool, true)
        XCTAssertEqual(publication["referencesCopiedByGate"] as? Bool, true)
        XCTAssertEqual(publication["canonicalRecordBytesEqual"] as? Bool, true)
    }
}
