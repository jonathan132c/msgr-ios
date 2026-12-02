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

    /// MSGR-11.207-IOS (MSGR-28.4-IOS review nit): a `//` inside a string literal (a URL) is not a comment, so a
    /// forbidden call later on the same line is still found — and a comment is still skipped.
    func testTheScanFlagsATransportAfterAStringLiteral() {
        let planted = """
        let a = "https://x"; let s = URLSession.shared
        let b = "a \\" // b"; let c = MsgrClient()
        let d = 1 // URLSession in a comment
        """

        XCTAssertEqual(Self.findings(in: planted, name: "Plant.swift"), [
            "Plant.swift:1: URLSession", "Plant.swift:2: MsgrClient",
        ])
    }

    /// Code lines only: `///` and `//` comments may name what the module must never do.
    private static func findings(in source: String, name: String) -> [String] {
        var found: [String] = []
        for (index, line) in source.components(separatedBy: "\n").enumerated() {
            let code = codeBeforeComment(line)
            for token in forbidden where code.contains(token) {
                found.append("\(name):\(index + 1): \(token)")
            }
        }
        return found
    }

    /// The line up to its first `//` outside a string literal (MSGR-11.207-IOS: a URL literal no longer hides the rest
    /// of its line). Tracks `"` strings with `\` escapes on one line; a multi-line `"""` literal's inner lines are
    /// scanned as code, which can only add findings, never hide one.
    private static func codeBeforeComment(_ line: String) -> String {
        var inString = false
        var escaped = false
        var previous: Character?
        var code = ""
        for character in line {
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else if character == "\"" {
                inString = true
            } else if character == "/", previous == "/" {
                return String(code.dropLast())
            }
            code.append(character)
            previous = inString ? nil : character
        }
        return code
    }
}
