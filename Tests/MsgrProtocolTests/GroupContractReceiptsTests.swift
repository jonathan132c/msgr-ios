import CryptoKit
import Foundation
import XCTest

/// MSGR-6.5-IOS consumes three published contracts (msgr-server-patch-group-request-v1 and
/// msgr-server-group-record-response-v1 from MSGR-1.14-SERVER, content-document-group-key from MSGR-6.2-ANDROID).
/// scripts/contract_receipts.py runs each producer's contract_gate.py against contracts/msgr-6-5-ios.yaml on an
/// isolated store and writes docs/evidence/msgr-6-5-ios/contract-receipts.json. These tests pin those receipts to
/// the CURRENT candidate and generator bytes, so an edited contract without regenerated receipts fails.
final class GroupContractReceiptsTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private static func receipts() throws -> [String: Any] {
        let url = root.appendingPathComponent("docs/evidence/msgr-6-5-ios/contract-receipts.json")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private static func sha256(_ relative: String) throws -> String {
        let data = try Data(contentsOf: root.appendingPathComponent(relative))
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func scenarios() throws -> [[String: Any]] {
        try XCTUnwrap(receipts()["scenarios"] as? [[String: Any]])
    }

    func testTheReceiptsAreForTheCurrentCandidateAndGenerator() throws {
        let receipts = try Self.receipts()
        let candidate = try XCTUnwrap(receipts["candidateConsumer"] as? [String: Any])
        XCTAssertEqual(candidate["record"] as? String, "contracts/msgr-6-5-ios.yaml")
        XCTAssertEqual(candidate["coverage"] as? String, "implemented-candidate-proposal")
        XCTAssertEqual(candidate["sha256"] as? String, try Self.sha256("contracts/msgr-6-5-ios.yaml"))
        let generator = try XCTUnwrap(receipts["generator"] as? [String: Any])
        XCTAssertEqual(generator["sha256"] as? String, try Self.sha256("scripts/contract_receipts.py"))
        XCTAssertEqual(receipts["allPass"] as? Bool, true)
    }

    func testEveryAssignedContractIsCheckedAgainstItsProducer() throws {
        let assigned = try XCTUnwrap(Self.receipts()["assignedContracts"] as? [[String: String]])
        XCTAssertEqual(
            Set(assigned.map { "\($0["name"] ?? "")<-\($0["producer"] ?? "")" }),
            [
                "msgr-server-patch-group-request-v1<-MSGR-1.14-SERVER",
                "msgr-server-group-record-response-v1<-MSGR-1.14-SERVER",
                "content-document-group-key<-MSGR-6.2-ANDROID",
            ]
        )
        let compatible = try Self.scenarios().filter { ($0["scenario"] as? String)?.hasPrefix("compatible") == true }
        XCTAssertEqual(compatible.count, 2)
        for scenario in compatible {
            XCTAssertEqual(scenario["exit"] as? Int, 0)
            let consumers = try XCTUnwrap(scenario["consumers"] as? [String: [[String: Any]]])
            for (name, rows) in consumers {
                let ios = rows.first { $0["key"] as? String == "MSGR-6.5-IOS" }
                XCTAssertEqual(ios?["coverage"] as? String, "implemented-candidate-proposal", name)
            }
        }
    }

    func testDeliberateBreaksFailTheGateAndNameThisConsumer() throws {
        let breaking = try Self.scenarios().filter { $0["expectedExit"] as? Int == 1 }
        XCTAssertGreaterThanOrEqual(breaking.count, 10)
        for scenario in breaking {
            let verdict = try XCTUnwrap(scenario["verdict"] as? [String: Any])
            XCTAssertEqual(scenario["exit"] as? Int, 1, scenario["scenario"] as? String ?? "")
            XCTAssertEqual(verdict["breaking"] as? Bool, true)
            XCTAssertTrue((verdict["breaking_consumers"] as? [String] ?? []).contains("MSGR-6.5-IOS"))
        }
        let titles = breaking.compactMap { $0["scenario"] as? String }
        for kind in [
            "required-field removal",
            "wire-name mismatch",
            "enum boundary",
            "optional boundary",
            "nullable boundary",
        ] {
            XCTAssertTrue(titles.contains { $0.contains(kind) }, kind)
        }
        for kind in ["nullable boundary (groupKey", "optional boundary (groupKey"] {
            XCTAssertTrue(titles.contains { $0.hasPrefix(kind) }, kind)
        }
    }

    func testAnUnverifiableAssertionCouldNotRunAndNeverPasses() throws {
        let unverifiable = try Self.scenarios().filter { $0["expectedExit"] as? Int == 2 }
        XCTAssertGreaterThanOrEqual(unverifiable.count, 2)
        for scenario in unverifiable {
            let title = scenario["scenario"] as? String ?? ""
            let verdict = try XCTUnwrap(scenario["verdict"] as? [String: Any])
            XCTAssertEqual(scenario["exit"] as? Int, 2, title)
            XCTAssertEqual(verdict["error"] as? Bool, true, title)
            XCTAssertEqual(verdict["breaking"] as? Bool, false, title)
            let details = verdict["details"] as? [String] ?? []
            XCTAssertTrue(details.contains { $0.contains("could not run") && $0.contains("MSGR-6.5-IOS") }, title)
        }
    }

    func testThePublishRehearsalReadsBackTheCandidate() throws {
        let scenarios = try Self.scenarios()
        let publish = try XCTUnwrap(scenarios.first { ($0["scenario"] as? String)?.contains("--publish") == true })
        XCTAssertEqual(publish["exit"] as? Int, 0)
        let readBack = try XCTUnwrap(publish["readBack"] as? [String: Any])
        XCTAssertEqual(readBack["recordEqualsCandidate"] as? Bool, true)
        XCTAssertEqual(readBack["otherRecordsUnchanged"] as? Bool, true)
    }
}
