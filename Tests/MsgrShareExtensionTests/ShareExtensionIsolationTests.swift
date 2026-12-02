import Foundation
import XCTest

/// MSGR-28.4-IOS AC2 ("transmitted only through the existing envelopes"): the share extension's library can reach the
/// network only through modules linked below it (MsgrProtocol links MsgrAPI), so this pins that none of its sources
/// imports MsgrAPI or touches a transport or the message sender, and that none writes a file other than through the
/// encrypted attachment store. The scan is proven able to fail on a planted line.
final class ShareExtensionIsolationTests: XCTestCase {
    private static let forbidden = [
        "import MsgrAPI", "URLSession", "MsgrClient", "MessageSender", "MessageSocket", "UserDefaults",
        ".write(to:", "createFile(", "FileHandle(forWriting",
    ]

    private static var sourceDirectory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/MsgrShareExtension", isDirectory: true)
    }

    func testNoSourceTransmitsOrWritesOutsideTheEncryptedStores() throws {
        let files = try FileManager.default.contentsOfDirectory(
            at: Self.sourceDirectory, includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "swift" }
        XCTAssertTrue(files.contains { $0.lastPathComponent == "ShareOutbox.swift" }, "wrong source directory")

        var findings: [String] = []
        for file in files {
            findings += try Self.findings(in: String(contentsOf: file, encoding: .utf8), name: file.lastPathComponent)
        }

        XCTAssertEqual(findings, [])
    }

    func testTheScanFlagsAPlantedTransport() {
        let planted = "import Foundation\nimport MsgrAPI\nlet s = URLSession.shared\n"

        XCTAssertEqual(Self.findings(in: planted, name: "Plant.swift"), [
            "Plant.swift:2: import MsgrAPI", "Plant.swift:3: URLSession",
        ])
    }

    /// Code lines only: `///` and `//` comments may name what the module must never do.
    private static func findings(in source: String, name: String) -> [String] {
        var found: [String] = []
        for (index, line) in source.components(separatedBy: "\n").enumerated() {
            let code = line.components(separatedBy: "//").first ?? ""
            for token in forbidden where code.contains(token) {
                found.append("\(name):\(index + 1): \(token)")
            }
        }
        return found
    }
}
