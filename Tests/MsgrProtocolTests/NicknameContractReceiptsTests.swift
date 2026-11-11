import CryptoKit
import Foundation
import MsgrProtocol
import XCTest

/// MSGR-18.5-IOS AC7 / AC8: contracts/msgr-18-5-ios.yaml exposes msgr-nickname-sync-v1 and depends on MSGR-7.5-IOS's
/// msgr-linked-account-state-v1. docs/evidence/msgr-18-5-ios/contract-gate/run_contract_gate_receipts.py runs the
/// kit's contract_gate.py for both roles on isolated store copies and writes contract-receipts.json. These tests pin
/// the receipts to the CURRENT candidate, schema and generator bytes (an edited contract without regenerated receipts
/// fails), and pin the record's facts to the production codec's serialized names.
final class NicknameContractReceiptsTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    private static let receiptsPath = "docs/evidence/msgr-18-5-ios/contract-gate/contract-receipts.json"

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

    func testTheReceiptsAreForTheCurrentCandidateSchemaAndGenerator() throws {
        let receipts = try Self.receipts()
        let candidate = try XCTUnwrap(receipts["candidate"] as? [String: Any])
        XCTAssertEqual(candidate["record"] as? String, "contracts/msgr-18-5-ios.yaml")
        XCTAssertEqual(candidate["sha256"] as? String, try Self.sha256("contracts/msgr-18-5-ios.yaml"))
        let schema = try XCTUnwrap(receipts["schema"] as? [String: Any])
        XCTAssertEqual(schema["sha256"] as? String, try Self.sha256("contracts/schemas/linked-account-state-v1.json"))
        let generator = try XCTUnwrap(receipts["generator"] as? [String: Any])
        XCTAssertEqual(
            generator["sha256"] as? String,
            try Self.sha256("docs/evidence/msgr-18-5-ios/contract-gate/run_contract_gate_receipts.py")
        )
        XCTAssertEqual(receipts["allPass"] as? Bool, true)
        XCTAssertTrue(try Self.scenarios().allSatisfy { $0["pass"] as? Bool == true })
        let text = try String(contentsOf: Self.root.appendingPathComponent(Self.receiptsPath), encoding: .utf8)
        for hostPath in ["/Users/", "/private/", "/var/folders/", "/home/"] {
            XCTAssertFalse(text.contains(hostPath), "the receipts retain a host path (\(hostPath))")
        }
    }

    func testBothRolesRanGreenAndEveryDeliberateBreakFailedAsExpected() throws {
        let runs = try Dictionary(uniqueKeysWithValues: Self.scenarios().map { scenario in
            try ("\(XCTUnwrap(scenario["role"] as? String)):\(XCTUnwrap(scenario["run"] as? String))", scenario)
        })
        let expected: [String: Int] = [
            "producer:green": 0,
            "producer:breaking-required-field-removed": 1,
            "producer:breaking-wire-name-mismatch": 1,
            "producer:boundary-nullable": 1,
            "producer:boundary-optional": 1,
            "producer:boundary-enum": 1,
            "producer:unverifiable-wire-assertion": 2,
            "consumer:upstream-green": 0,
            "consumer:upstream-breaking-required-field-removed": 1,
            "consumer:upstream-breaking-wire-name-mismatch": 1,
            "publish:isolated-publish-readback": 0,
        ]
        XCTAssertEqual(Set(runs.keys), Set(expected.keys))
        for (name, exit) in expected {
            let run = try XCTUnwrap(runs[name], name)
            XCTAssertEqual(run["exit"] as? Int, exit, name)
            XCTAssertEqual(run["expectedExit"] as? Int, exit, name)
            XCTAssertNotEqual(run["rejectedAsNoOp"] as? Bool, true, "\(name) was a no-op")
            if exit == 1 {
                XCTAssertEqual(run["consumerNamedInVerdict"] as? Bool, true, "\(name) did not name the consumer")
            }
            if run["role"] as? String != "publish" {
                XCTAssertEqual(run["compatibilityPass"] as? Bool, exit == 0, name)
                let resolved = try XCTUnwrap(run["resolved"] as? [String: Any])
                let producer = name.hasPrefix("producer:") ? "MSGR-18.5-IOS" : "MSGR-7.5-IOS"
                XCTAssertEqual(resolved["producers"] as? [String], [producer], "\(name) resolved no exact producer")
            }
        }
    }

    func testEveryConsumerIsLabelledAndTheFixtureIsNeverLiveCoverage() throws {
        for scenario in try Self.scenarios() where scenario["role"] as? String != "publish" {
            let consumers = try XCTUnwrap(scenario["consumers"] as? [[String: Any]])
            XCTAssertFalse(consumers.isEmpty)
            for consumer in consumers {
                let label = try XCTUnwrap(consumer["coverage"] as? String)
                XCTAssertTrue(
                    ["registered-store", "implemented-candidate-proposal", "expectation-fixture"].contains(label),
                    label
                )
                XCTAssertNotNil(consumer["sha256"] as? String)
            }
            if scenario["role"] as? String == "producer" {
                XCTAssertTrue(consumers.contains {
                    $0["coverage"] as? String == "expectation-fixture"
                })
                let registered = consumers.contains { $0["coverage"] as? String == "registered-store" }
                let compatible = scenario["compatibilityPass"] as? Bool == true
                XCTAssertEqual(scenario["countsAsLiveCoverage"] as? Bool, registered && compatible)
            } else {
                XCTAssertTrue(consumers.contains {
                    $0["key"] as? String == "MSGR-18.5-IOS"
                        && $0["coverage"] as? String == "implemented-candidate-proposal"
                })
            }
        }
    }

    func testTheRegisteredCheckerSawTheExactLaneResolvedInputs() throws {
        for scenario in try Self.scenarios() where scenario["role"] as? String != "publish" {
            let resolved = try XCTUnwrap(scenario["resolved"] as? [String: Any])
            let expected = try XCTUnwrap(resolved["checkerInputSha256"] as? String)
            XCTAssertEqual(expected.count, 64)
            let verdict = try XCTUnwrap(scenario["verdict"] as? [String: Any])
            let observed = try XCTUnwrap(verdict["checkerInputs"] as? [[String: String]])
            XCTAssertTrue(observed.contains {
                $0["type"] == "mock"
                    && $0["registeredFunction"] == "contract_checkers.check_mock"
                    && $0["inputSha256"] == expected
            }, "the checker did not receive the resolved producer spec and consumer requirements")
        }
    }

    func testTheRecordNamesExactlyTheAssignedHandoffsAndTheEncodersKeys() throws {
        let record = try String(
            contentsOf: Self.root.appendingPathComponent("contracts/msgr-18-5-ios.yaml"),
            encoding: .utf8
        )
        XCTAssertTrue(record.contains("key: MSGR-18.5-IOS"))
        XCTAssertTrue(record.contains("- name: msgr-nickname-sync-v1\n  type: mock"))
        XCTAssertTrue(record.contains("dependsOn:\n- name: msgr-linked-account-state-v1\n  requires:"))
        XCTAssertTrue(record.contains("path: schemas/linked-account-state-v1.json"))
        XCTAssertFalse(record.contains("type: artifact"))
        let fields = [
            "v",
            "nicknameSync.kind",
            "nicknameSync.timestamp",
            "nicknameSync.peerAci",
            "nicknameSync.nickname",
        ]
        for field in fields {
            XCTAssertTrue(record.contains("    - \(field)\n"), field)
        }
        // Every serialized name the record asserts for the nickname document is a key the production writer emits.
        let document = ContentDocument.accountState(.nicknameSync(
            timestamp: 1_767_225_600_000,
            peerAci: "0f8c2a4e-6b1d-4f3a-9c7e-2d5b8a1e4f60",
            nickname: "Mars"
        ))
        let encoded = try XCTUnwrap(String(bytes: document.encoded(), encoding: .utf8))
        for name in ["v", "kind", "timestamp", "peerAci", "nickname"] {
            XCTAssertTrue(record.contains("name: \(name)\n"), name)
            XCTAssertTrue(encoded.contains("\"\(name)\":"), name)
        }
    }
}
