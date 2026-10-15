@testable import MsgrCore
import XCTest

final class BuildInfoTests: XCTestCase {
    func testVersionIsDottedTriple() {
        let parts = BuildInfo.version.split(separator: ".")
        XCTAssertEqual(parts.count, 3)
        XCTAssertTrue(parts.allSatisfy { Int($0) != nil }, BuildInfo.version)
    }

    func testInstalledAppVersionAndToolHostIsolation() throws {
        for (identifier, version, expected) in [
            ("com.jonathanecole.msgr", "0.15.2", "0.15.2"),
            ("com.apple.dt.xctest.tool", "26.6", "0.1.0"),
            ("com.jonathanecole.msgr", nil, "0.1.0"),
        ] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle")
            let contents = root.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            var info = ["CFBundleIdentifier": identifier, "CFBundlePackageType": "BNDL"]
            info["CFBundleShortVersionString"] = version
            let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            let bundle = try XCTUnwrap(Bundle(url: root))
            XCTAssertEqual(BuildInfo.version(in: bundle), expected)
        }
    }
}
