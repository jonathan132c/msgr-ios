import CoreFoundation
import Foundation
import MsgrProtocol
import XCTest

final class BackupPaidContractFixtureTests: XCTestCase {
    func testSchemaVectorsAndRetainedCounterpartUseProductionPointerNames() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let fixtures = root.appendingPathComponent("Tests/Fixtures")
        XCTAssertEqual(
            try Data(contentsOf: fixtures.appendingPathComponent("backup-paid-media-v1.json")),
            try Data(contentsOf: root.appendingPathComponent("contracts/vectors/backup-paid-media-v1.json"))
        )
        let schema = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf:
            root.appendingPathComponent("contracts/schemas/backup-paid-media-v1.json"))) as? [String: Any])
        XCTAssertEqual(schema["type"] as? String, "object")
        XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
        let required = try XCTUnwrap(schema["required"] as? [String])
        let properties = try XCTUnwrap(schema["properties"] as? [String: [String: Any]])
        let text = try String(
            contentsOf: fixtures.appendingPathComponent("backup-paid-archive-v1.jsonl"), encoding: .utf8
        )
        let lines = text.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 2)
        for line in lines {
            let record = try XCTUnwrap(BackupArchiveRecord(line: line))
            XCTAssertEqual(BackupArchiveRecord(line: record.line), record)
        }
        let emitted = try XCTUnwrap(BackupArchiveRecord(line: lines[1])).line
        let message = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(emitted.utf8)) as? [String: Any])
        let pointer = try XCTUnwrap((message["attachments"] as? [[String: Any]])?.first)
        XCTAssertTrue(Set(required).isSubset(of: pointer.keys))
        XCTAssertEqual(Set(pointer.keys), Set(properties.keys), "fixture must exercise every declared pointer field")
        try assertProperties(pointer, properties: properties)
        try assertRequiredFields(pointer, message: message, required: required)
        try assertInvalidValues(pointer, message: message)
        try assertOptionalOmissions(pointer, message: message)
    }

    private func assertProperties(_ pointer: [String: Any], properties: [String: [String: Any]]) throws {
        for (name, value) in pointer {
            XCTAssertFalse(value is NSNull, "schema refuses null: \(name)")
            let property = try XCTUnwrap(properties[name])
            if let count = property["x-decodedBytes"] as? Int {
                XCTAssertEqual((value as? String).flatMap { Data(base64Encoded: $0) }?.count, count)
            }
            if let type = property["type"] as? String, type == "string" {
                XCTAssertTrue(value is String)
            }
            if property["format"] as? String == "uuid" {
                XCTAssertNotNil((value as? String).flatMap(UUID.init(uuidString:)))
            }
            if property["type"] as? String == "integer" {
                let number = try XCTUnwrap(value as? NSNumber)
                XCTAssertNotEqual(CFGetTypeID(number), CFBooleanGetTypeID(), name)
                XCTAssertEqual(number.doubleValue.rounded(.towardZero), number.doubleValue, name)
                if let minimum = property["minimum"] as? NSNumber {
                    XCTAssertGreaterThanOrEqual(number.doubleValue, minimum.doubleValue, name)
                }
            }
            if let minimum = property["minLength"] as? Int {
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(value as? String).count, minimum, name)
            }
            if let constant = property["const"] as? Bool {
                let number = try XCTUnwrap(value as? NSNumber)
                XCTAssertEqual(CFGetTypeID(number), CFBooleanGetTypeID(), name)
                XCTAssertEqual(number.boolValue, constant, name)
            }
        }
    }

    private func assertRequiredFields(_ pointer: [String: Any], message: [String: Any], required: [String]) throws {
        // Both absent and null required fields must be refused by the production parser.
        for field in required {
            for null in [false, true] {
                var broken = pointer
                if null {
                    broken[field] = NSNull()
                } else {
                    broken.removeValue(forKey: field)
                }
                var body = message
                body["attachments"] = [broken]
                let data = try JSONSerialization.data(withJSONObject: body)
                XCTAssertNil(try BackupArchiveRecord(line: XCTUnwrap(String(data: data, encoding: .utf8))), field)
            }
        }
    }

    private func assertInvalidValues(_ pointer: [String: Any], message: [String: Any]) throws {
        let invalid: [(String, Any)] = [
            ("attachmentId", "not-a-uuid"), ("key", Data(count: 31).base64EncodedString()),
            ("nonce", Data(count: 11).base64EncodedString()), ("digest", Data(count: 31).base64EncodedString()),
            ("contentType", ""), ("size", -1), ("duration", -1), ("unexpected", "field"),
        ]
        for (field, value) in invalid {
            var broken = pointer
            broken[field] = value
            var body = message
            body["attachments"] = [broken]
            let data = try JSONSerialization.data(withJSONObject: body)
            XCTAssertNil(try BackupArchiveRecord(line: XCTUnwrap(String(data: data, encoding: .utf8))), field)
        }
    }

    private func assertOptionalOmissions(_ pointer: [String: Any], message: [String: Any]) throws {
        // The serializer implements the published omission rule, including optional metadata absent in the fixture.
        for field in ["fileName", "duration", "width", "height"] {
            var absent = pointer
            absent.removeValue(forKey: field)
            var body = message
            body["attachments"] = [absent]
            let data = try JSONSerialization.data(withJSONObject: body)
            let record = try XCTUnwrap(BackupArchiveRecord(line: XCTUnwrap(String(data: data, encoding: .utf8))))
            let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(record.line.utf8)) as? [String: Any])
            let encodedPointer = try XCTUnwrap((encoded["attachments"] as? [[String: Any]])?.first)
            XCTAssertNil(encodedPointer[field], "absent optional metadata was serialized, possibly as null")
        }
    }
}
