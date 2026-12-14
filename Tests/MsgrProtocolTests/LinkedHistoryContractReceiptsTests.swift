import CryptoKit
import Foundation
import XCTest

/// MSGR-32.14-IOS AC4: contracts/msgr-32-4-ios.yaml names dependsOn msgr-linked-history-transfer-v1 (producer
/// MSGR-7.6-IOS) beside the initial-state entry. scripts/linked_history_contract_receipts.py runs the kit's
/// contract_gate.py on isolated store copies and writes docs/evidence/msgr-32-14-ios/contract-receipts.json. These
/// tests pin the receipts to the CURRENT candidate and generator bytes — an edited contract without regenerated
/// receipts fails — and require the compatible pair at exit 0, each deliberate wire-name mismatch at exit 1 naming the
/// consumer, and an unverifiable assertion at exit 2 (never a pass). The candidate's history entry must also be the
/// producer's published fields and wire, verbatim.
final class LinkedHistoryContractReceiptsTests: XCTestCase {
    private static let ticket = "MSGR-32.4-IOS"
    private static let candidatePath = "contracts/msgr-32-4-ios.yaml"
    private static let receiptsPath = "docs/evidence/msgr-32-14-ios/contract-receipts.json"
    private static let name = "msgr-linked-history-transfer-v1"
    private static let earlier = "msgr-linked-initial-state-v1"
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
        XCTAssertEqual(candidate["sha256"] as? String, try Self.sha256(Self.candidatePath))
        let generator = try XCTUnwrap(receipts["generator"] as? [String: Any])
        XCTAssertEqual(generator["sha256"] as? String, try Self.sha256("scripts/linked_history_contract_receipts.py"))
        XCTAssertEqual(receipts["allPass"] as? Bool, true)
        XCTAssertTrue(try Self.scenarios().allSatisfy { $0["pass"] as? Bool == true })
        let engine = try XCTUnwrap(receipts["engine"] as? [[String: Any]])
        XCTAssertEqual(engine.count, 4)
        XCTAssertTrue(engine.allSatisfy { ($0["sha256"] as? String)?.count == 64 })
        let text = try String(contentsOf: Self.root.appendingPathComponent(Self.receiptsPath), encoding: .utf8)
        for hostPath in ["/Users/", "/private/", "/var/folders/", "/home/"] {
            XCTAssertFalse(text.contains(hostPath), "the receipts retain a host path (\(hostPath))")
        }
    }

    func testTheCandidateDeclaresBothStructuredDependenciesAndTheHistoryOneIsTheStoreRecordsVerbatim() throws {
        let text = try String(contentsOf: Self.root.appendingPathComponent(Self.candidatePath), encoding: .utf8)
        XCTAssertTrue(text.contains("\nkey: \(Self.ticket)\n"))
        XCTAssertTrue(text.contains("\nexposes: []\n"), "the ticket exposes no handoff")
        XCTAssertTrue(text.contains("\n- name: \(Self.name)\n  requires:\n"), "not a {name, requires} entry")
        XCTAssertTrue(text.contains("\n- name: \(Self.earlier)\n  requires:\n"), "the initial-state entry is kept")
        XCTAssertFalse(text.contains("- MSGR-"), "a bare ticket key is not a contract dependency")
        XCTAssertEqual(text.components(separatedBy: "\n- name: ").count - 1, 3, "exactly three dependsOn entries")
        XCTAssertLessThan(
            try XCTUnwrap(text.range(of: "- name: \(Self.earlier)")).lowerBound,
            try XCTUnwrap(text.range(of: "- name: \(Self.name)")).lowerBound,
            "the history entry sits right after the initial-state one"
        )
        // The ten fields, in the producer's order, with its optional facts (Start fresh omits the archive fields).
        for field in [
            "v", "decision", "aci", "deviceId", "linkCode", "archiveId", "archiveKey", "indexAttachmentId",
            "indexDigest", "expiresAt",
        ] {
            XCTAssertTrue(text.contains("      \(field):\n        name: \(field)\n        nullable: false\n"), field)
        }
        XCTAssertTrue(text.contains("        enum:\n        - transfer\n        - startFresh\n"))
        let assigned = try XCTUnwrap(Self.receipts()["assignedContracts"] as? [[String: String]])
        XCTAssertEqual(
            assigned.map { "\($0["name"] ?? ""):\($0["producer"] ?? "")->\($0["consumer"] ?? "")" },
            ["\(Self.name):MSGR-7.6-IOS->\(Self.ticket)"]
        )
    }

    func testTheGatePassesAgainstThePublishedProducerRecord() throws {
        let compatible = try XCTUnwrap(Self.scenarios().first { Self.title($0).hasPrefix("compatible") })
        XCTAssertEqual(compatible["exit"] as? Int, 0)
        let verdict = try XCTUnwrap(compatible["verdict"] as? [String: Any])
        let checked = (verdict["contracts"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertTrue(checked.contains(Self.name), "the compatible run checked \(checked)")
        let consumers = try XCTUnwrap(compatible["consumers"] as? [String: [[String: Any]]])
        let keys = Set((consumers[Self.name] ?? []).compactMap { $0["key"] as? String })
        XCTAssertTrue(keys.contains(Self.ticket))
        for registered in ["MSGR-12.8-DESKTOP"] {
            XCTAssertTrue(keys.contains(registered), "\(registered) was not gated beside the candidate")
        }
        let bare = try XCTUnwrap(Self.scenarios().first { Self.title($0).hasPrefix("no-op") })
        XCTAssertEqual(bare["countsAsEvidence"] as? Bool, false, "a run that checked nothing is not evidence")
    }

    func testDeliberateMismatchesExitOneAndNameTheConsumer() throws {
        let breaking = try Self.scenarios().filter { $0["expectedExit"] as? Int == 1 }
        XCTAssertGreaterThanOrEqual(breaking.count, 6)
        for scenario in breaking {
            let verdict = try XCTUnwrap(scenario["verdict"] as? [String: Any])
            XCTAssertEqual(scenario["exit"] as? Int, 1, Self.title(scenario))
            XCTAssertTrue(
                (verdict["breaking_consumers"] as? [String] ?? []).contains(Self.ticket), Self.title(scenario)
            )
        }
        let titles = breaking.map(Self.title)
        for kind in [
            "wire-name mismatch, consumer side (candidate reads archiveKey",
            "wire-name mismatch, consumer side (candidate reads indexDigest",
            "wire-name mismatch, consumer side (candidate reads deviceId",
            "wire-name mismatch, producer side (linkCode",
            "required-field removal, producer side",
        ] {
            XCTAssertTrue(titles.contains { $0.hasPrefix(kind) }, kind)
        }
        let unverifiable = try Self.scenarios().filter { $0["expectedExit"] as? Int == 2 }
        XCTAssertFalse(unverifiable.isEmpty)
        XCTAssertTrue(unverifiable.allSatisfy { $0["exit"] as? Int == 2 }, "exit 2 never counts as a pass")
    }

    func testThePublishRehearsalReadsBackTheCandidate() throws {
        let publish = try XCTUnwrap(Self.scenarios().first { Self.title($0).contains("--publish") })
        XCTAssertEqual(publish["exit"] as? Int, 0)
        let readBack = try XCTUnwrap(publish["readBack"] as? [String: Any])
        XCTAssertEqual(readBack["recordEqualsCandidate"] as? Bool, true)
        XCTAssertEqual(readBack["otherRecordsUnchanged"] as? Bool, true)
        let regated = try Self.scenarios().filter { Self.title($0).contains("PUBLISHED \(Self.ticket) record") }
        XCTAssertEqual(regated.map { $0["exit"] as? Int }, [0])
    }
}
