import CryptoKit
import Foundation
import XCTest

/// MSGR-6.5-IOS consumes three published contracts (msgr-server-patch-group-request-v1 and
/// msgr-server-group-record-response-v1 from MSGR-1.14-SERVER, content-document-group-key from MSGR-6.2-ANDROID).
/// scripts/contract_receipts.py runs each producer's contract_gate.py against contracts/msgr-6-5-ios.yaml on an
/// isolated store and writes docs/evidence/msgr-6-5-ios/contract-receipts.json. These tests pin those receipts to
/// the CURRENT candidate and generator bytes, so an edited contract without regenerated receipts fails.
/// MSGR-6.7-IOS pins response enum declarations (members.role strict, permissions an accepted-risk fallback) and
/// coverage labels; these receipts exercise the contract checker,
/// while the runtime tests named in the contract cover decoding and persistence.
final class GroupContractReceiptsTests: XCTestCase {
    private static let publishScenario =
        "contract_gate.py --publish of the candidate on an isolated copy of the store, read back"
    private static let response = "msgr-server-group-record-response-v1"
    private static let responseEnumFields: Set<String> = [
        "members.role",
        "permissions.addMembers",
        "permissions.sendMessages",
        "permissions.editInfo",
        "permissions.pinMessages",
    ]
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

    private static func assertVerdict(
        _ scenario: [String: Any],
        exit: Int,
        severity: String,
        breakingConsumers: [String]
    ) throws {
        let title = try XCTUnwrap(scenario["scenario"] as? String)
        let verdict = try XCTUnwrap(scenario["verdict"] as? [String: Any], title)
        XCTAssertEqual(scenario["expectedExit"] as? Int, exit, title)
        XCTAssertEqual(scenario["expectedSeverity"] as? String, severity, title)
        let expected = try XCTUnwrap(scenario["expectedBreakingConsumers"] as? [String], title)
        XCTAssertEqual(expected.sorted(), breakingConsumers.sorted(), title)
        XCTAssertEqual(scenario["exit"] as? Int, exit, title)
        XCTAssertEqual(verdict["severity"] as? String, severity, title)
        XCTAssertEqual(verdict["error"] as? Bool, exit == 2, title)
        XCTAssertEqual(verdict["breaking"] as? Bool, exit == 1, title)
        let actual = try XCTUnwrap(verdict["breaking_consumers"] as? [String], title)
        XCTAssertEqual(actual.sorted(), breakingConsumers.sorted(), title)
        XCTAssertEqual(scenario["pass"] as? Bool, true, title)
    }

    func testEveryScenarioConsumerUsesAnAllowedCoverageLabel() throws {
        let allowed = Set(["registered-store", "implemented-candidate-proposal", "expectation-fixture"])
        let scenarios = try Self.scenarios()
        XCTAssertFalse(scenarios.isEmpty)
        for scenario in scenarios {
            let title = try XCTUnwrap(scenario["scenario"] as? String)
            if title == Self.publishScenario {
                let consumer = try XCTUnwrap(scenario["consumer"] as? [String: Any], title)
                let source = try XCTUnwrap(consumer["source"] as? String, title)
                XCTAssertTrue(allowed.contains(source), "\(title): invalid consumer source \(source)")
            } else {
                let consumers = try XCTUnwrap(scenario["consumers"] as? [String: [[String: Any]]], title)
                XCTAssertFalse(consumers.isEmpty, title)
                for (name, rows) in consumers {
                    XCTAssertFalse(rows.isEmpty, "\(title): \(name) has no consumers")
                    for row in rows {
                        let label = try XCTUnwrap(row["coverage"] as? String, "\(title): \(name)")
                        XCTAssertTrue(allowed.contains(label), "\(title): \(name) has invalid coverage \(label)")
                    }
                }
            }
        }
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
        let producerKeys = try compatible.map { scenario in
            let producer = try XCTUnwrap(scenario["producer"] as? [String: Any])
            return try XCTUnwrap(producer["key"] as? String)
        }
        XCTAssertEqual(Set(producerKeys), Set(assigned.compactMap { $0["producer"] }))
        for scenario in compatible {
            try Self.assertVerdict(scenario, exit: 0, severity: "safe", breakingConsumers: [])
            let producer = try XCTUnwrap(scenario["producer"] as? [String: Any])
            let producerKey = try XCTUnwrap(producer["key"] as? String)
            let expectedNames = Set(assigned.filter { $0["producer"] == producerKey }.compactMap { $0["name"] })
            XCTAssertFalse(expectedNames.isEmpty)
            let consumers = try XCTUnwrap(scenario["consumers"] as? [String: [[String: Any]]])
            XCTAssertEqual(Set(consumers.keys), expectedNames)
            let verdict = try XCTUnwrap(scenario["verdict"] as? [String: Any])
            let contracts = try XCTUnwrap(verdict["contracts"] as? [[String: Any]])
            let checkedNames = Set(contracts.compactMap { $0["name"] as? String })
            XCTAssertTrue(expectedNames.isSubset(of: checkedNames))
            let details = try XCTUnwrap(verdict["details"] as? [String])
            for (name, rows) in consumers {
                XCTAssertFalse(rows.isEmpty, name)
                XCTAssertFalse(details.contains { $0.hasPrefix("\(name): no consumers") }, name)
                let ios = rows.first { $0["key"] as? String == "MSGR-6.5-IOS" }
                XCTAssertEqual(ios?["coverage"] as? String, "implemented-candidate-proposal", name)
            }
        }
    }

    func testEveryScenarioMatchesItsExpectedVerdict() throws {
        let scenarios = try Self.scenarios()
        XCTAssertFalse(scenarios.isEmpty)
        for scenario in scenarios {
            let exit = try XCTUnwrap(scenario["expectedExit"] as? Int)
            let severity = try XCTUnwrap(scenario["expectedSeverity"] as? String)
            let consumers = try XCTUnwrap(scenario["expectedBreakingConsumers"] as? [String])
            try Self.assertVerdict(scenario, exit: exit, severity: severity, breakingConsumers: consumers)
        }
    }
}

extension GroupContractReceiptsTests {
    func testResponseEnumExpansionsMatchEachDecoderFallback() throws {
        let expansions = try Self.scenarios().filter { $0["enumChange"] as? String == "expansion" }
        XCTAssertEqual(expansions.count, 5)
        XCTAssertEqual(Set(expansions.compactMap { $0["enumField"] as? String }), Self.responseEnumFields)
        for scenario in expansions {
            let field = try XCTUnwrap(scenario["enumField"] as? String)
            let mutated = try XCTUnwrap(scenario["mutated"] as? [String: String])
            XCTAssertEqual(mutated["contract"], Self.response)
            XCTAssertEqual(mutated["side"], "producer")
            let old = try XCTUnwrap(mutated["from"])
            let new = try XCTUnwrap(mutated["to"])
            let added = field == "members.role" ? "owner" : "owners"
            XCTAssertFalse(old.contains("        - \(added)\n"), field)
            XCTAssertTrue(new.contains("        - \(added)\n"), field)
            XCTAssertEqual(new.replacingOccurrences(of: "        - \(added)\n", with: ""), old, field)
            if field == "members.role" {
                // GroupManager.refresh drops an unknown-role row: the caller's own row reads as having left the
                // group and a known member as departed (sender keys forgotten), so the role enum stays strict.
                try Self.assertVerdict(scenario, exit: 1, severity: "breaking", breakingConsumers: ["MSGR-6.5-IOS"])
            } else {
                XCTAssertTrue(old.contains("      \(field):\n"), field)
                try Self.assertVerdict(
                    scenario,
                    exit: 1,
                    severity: "breaking",
                    breakingConsumers: ["MSGR-6.4-ANDROID"]
                )
            }
        }
    }

    func testTheResponseRoleIsStrictWhilePermissionsDeclareTheirFallback() throws {
        let text = try String(
            contentsOf: Self.root.appendingPathComponent("contracts/msgr-6-5-ios.yaml"),
            encoding: .utf8
        )
        let header = "- name: \(Self.response)\n"
        let start = try XCTUnwrap(text.range(of: header))
        let rest = text[start.upperBound...]
        let section = rest.range(of: "\n- name: ").map { rest[..<$0.lowerBound] } ?? rest
        let lines = section.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        func entry(_ field: String) throws -> String {
            let first = try XCTUnwrap(lines.firstIndex(of: "      \(field):"), field)
            let body = lines[(first + 1)...].prefix { $0.hasPrefix("        ") }
            return body.joined(separator: "\n")
        }
        XCTAssertFalse(try entry("members.role").contains("coercesUnknown: true"))
        for field in Self.responseEnumFields where field != "members.role" {
            XCTAssertTrue(try entry(field).contains("coercesUnknown: true"), field)
        }
    }

    func testEnumNarrowingRemainsDangerousAndNonBreaking() throws {
        let narrowing = try Self.scenarios().filter { $0["enumChange"] as? String == "narrowing" }
        XCTAssertEqual(narrowing.count, 5)
        XCTAssertEqual(Set(narrowing.compactMap { $0["enumField"] as? String }), Self.responseEnumFields)
        for scenario in narrowing {
            let field = try XCTUnwrap(scenario["enumField"] as? String)
            let mutated = try XCTUnwrap(scenario["mutated"] as? [String: String])
            XCTAssertEqual(mutated["contract"], Self.response)
            XCTAssertEqual(mutated["side"], "producer")
            let old = try XCTUnwrap(mutated["from"])
            let removed = field == "members.role" ? "pending" : "members"
            XCTAssertTrue(old.contains("        - \(removed)\n"), field)
            XCTAssertEqual(mutated["to"], old.replacingOccurrences(of: "        - \(removed)\n", with: ""), field)
            if field != "members.role" {
                XCTAssertTrue(old.contains("      \(field):\n"), field)
            }
            try Self.assertVerdict(scenario, exit: 0, severity: "dangerous", breakingConsumers: [])
        }
    }

    func testPatchEnumAssertionsRemainStrict() throws {
        let patchEnums = try Self.scenarios().filter {
            let mutated = $0["mutated"] as? [String: String]
            return mutated?["contract"] == "msgr-server-patch-group-request-v1"
                && ($0["scenario"] as? String)?.contains("enum boundary") == true
        }
        XCTAssertEqual(patchEnums.count, 2)
        let mutations = try patchEnums.map { try XCTUnwrap($0["mutated"] as? [String: String]) }
        XCTAssertEqual(Set(mutations.compactMap { $0["side"] }), ["producer", "consumer"])
        XCTAssertTrue(mutations.contains { $0["to"]?.contains("        - owners\n") == true })
        XCTAssertTrue(mutations.contains {
            $0["from"]?.contains("        - pending\n") == true
                && $0["to"]?.contains("        - pending\n") == false
        })
        for scenario in patchEnums {
            try Self.assertVerdict(scenario, exit: 1, severity: "breaking", breakingConsumers: ["MSGR-6.5-IOS"])
        }
    }

    func testStrictBoundaryBreaksContinueToNameThisConsumer() throws {
        let breaking = try Self.scenarios().filter { $0["expectedExit"] as? Int == 1 && $0["enumChange"] == nil }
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
            XCTAssertEqual(verdict["severity"] as? String, "unknown", title)
            let details = verdict["details"] as? [String] ?? []
            XCTAssertTrue(details.contains { $0.contains("could not run") && $0.contains("MSGR-6.5-IOS") }, title)
        }
    }

    func testThePublishRehearsalReadsBackTheCandidate() throws {
        let scenarios = try Self.scenarios()
        let publications = scenarios.filter { $0["scenario"] as? String == Self.publishScenario }
        XCTAssertEqual(publications.count, 1)
        let publish = try XCTUnwrap(publications.first)
        try Self.assertVerdict(publish, exit: 0, severity: "safe", breakingConsumers: [])
        let readBack = try XCTUnwrap(publish["readBack"] as? [String: Any])
        XCTAssertEqual(readBack["recordEqualsCandidate"] as? Bool, true)
        XCTAssertEqual(readBack["otherRecordsUnchanged"] as? Bool, true)
        let readBackHash = try XCTUnwrap(readBack["sha256"] as? String)
        let resolved = try XCTUnwrap(readBack["consumerOf"] as? [String: [String]])
        XCTAssertEqual(resolved.count, 3)
        let regates = scenarios.filter { ($0["scenario"] as? String)?.contains("PUBLISHED") == true }
        XCTAssertEqual(regates.count, 2)
        var checkedNames = Set<String>()
        for scenario in regates {
            try Self.assertVerdict(scenario, exit: 0, severity: "safe", breakingConsumers: [])
            let consumers = try XCTUnwrap(scenario["consumers"] as? [String: [[String: Any]]])
            XCTAssertFalse(consumers.isEmpty)
            checkedNames.formUnion(consumers.keys)
            for (name, rows) in consumers {
                XCTAssertTrue(rows.allSatisfy { $0["coverage"] as? String == "registered-store" }, name)
                let keys = try rows.map { try XCTUnwrap($0["key"] as? String) }
                let expectedKeys = try XCTUnwrap(resolved[name], name)
                XCTAssertEqual(keys.sorted(), expectedKeys.sorted(), name)
                let ios = try XCTUnwrap(rows.first { $0["key"] as? String == "MSGR-6.5-IOS" }, name)
                XCTAssertEqual(ios["coverage"] as? String, "registered-store", name)
                XCTAssertEqual(ios["sha256"] as? String, readBackHash, name)
                XCTAssertEqual(ios["record"] as? String, readBack["record"] as? String, name)
            }
        }
        XCTAssertEqual(checkedNames, Set(resolved.keys))
    }

    func testPublishedConsumersMatchTheRegisteredStoreInventory() throws {
        let receipts = try Self.receipts()
        let store = try XCTUnwrap(receipts["isolatedStore"] as? [String: Any])
        let registered = try XCTUnwrap(store["publishedRecords"] as? [[String: Any]])
        let regates = try Self.scenarios().filter { ($0["scenario"] as? String)?.contains("PUBLISHED") == true }
        XCTAssertEqual(regates.count, 2)
        for scenario in regates {
            let consumers = try XCTUnwrap(scenario["consumers"] as? [String: [[String: Any]]])
            for (name, rows) in consumers {
                for row in rows where row["key"] as? String != "MSGR-6.5-IOS" {
                    let key = try XCTUnwrap(row["key"] as? String, name)
                    let record = try XCTUnwrap(registered.first { $0["key"] as? String == key }, key)
                    let path = try XCTUnwrap(record["file"] as? String, key)
                    let hash = try XCTUnwrap(record["sha256"] as? String, key)
                    XCTAssertEqual(row["coverage"] as? String, "registered-store", key)
                    XCTAssertEqual(row["record"] as? String, path, key)
                    XCTAssertEqual(row["sha256"] as? String, hash, key)
                }
            }
        }
    }
}
