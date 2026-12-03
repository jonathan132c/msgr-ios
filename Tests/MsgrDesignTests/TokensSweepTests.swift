import Foundation
import XCTest

/// MSGR-27.13-IOS AC4: a source sweep over the app's code (Sources/ and App/). No leftover blue or green accent hex
/// survives anywhere — the theme token source included — and no file outside the theme token source
/// (Sources/MsgrDesign/Tokens*.swift, Tokens+Hex.swift holding the hex initializers) spells a raw colour: no
/// `Color(hex:)` / `Color(lightHex:darkHex:)` / `Color(red:)` / `UIColor(red:)` / `#colorLiteral`, and no `"#RRGGBB"`
/// string — except the ONE declaration of the six text-story background wire ids, MsgrCore's
/// `StoryRules.backgroundIDs` (the cross-client content-schema values MsgrStorage and MsgrProtocol validate, which
/// cannot import SwiftUI's MsgrDesign); every other module names them through that constant. Red against the
/// pre-change tree, whose Tokens.swift still spelled the blue family.
final class TokensSweepTests: XCTestCase {
    /// The MSGR-27.7-IOS blue family and the pre-27.7 green accent, each as a colour hex.
    static let banned = ["7DBDF8", "A3D1FA", "509BE6", "185A98", "8CC4F7", "4C99E6", "C8F169", "4A6A00"]

    /// The one wire-id declaration the hex-string leg admits: this file, this declaration, nothing else in it.
    static let wireIDDeclaration = (file: "Sources/MsgrCore/Story.swift", line: "public static let backgroundIDs")

    func testNoLeftoverBlueOrGreenAccentHexAnywhereInTheAppSource() throws {
        let pattern = try NSRegularExpression(
            pattern: "(0x|#)(\(Self.banned.joined(separator: "|")))(?![0-9A-Fa-f])",
            options: [.caseInsensitive]
        )
        let hits = try Self.sourceFiles().flatMap { Self.matches(of: pattern, in: $0) }
        XCTAssertEqual(hits, [], "leftover accent hexes:\n\(hits.joined(separator: "\n"))")
    }

    func testNoRawColourOutsideTheThemeTokenSource() throws {
        let initializer = try NSRegularExpression(pattern: Self.rawColourPattern)
        let hexString = try NSRegularExpression(pattern: "\"#[0-9A-Fa-f]{6}\"")
        var hits: [String] = []
        for file in try Self.sourceFiles() where !Self.isThemeSource(file) {
            hits += Self.matches(of: initializer, in: file)
            let isWireIDFile = file.path.hasSuffix(Self.wireIDDeclaration.file)
            hits += Self.matches(of: hexString, in: file) { line in
                !(isWireIDFile && line.trimmingCharacters(in: .whitespaces).hasPrefix(Self.wireIDDeclaration.line))
            }
        }
        let report = hits.joined(separator: "\n")
        XCTAssertEqual(hits, [], "raw colours outside Sources/MsgrDesign/Tokens*.swift:\n\(report)")
    }

    /// The sweep is not a no-op: it finds files, and both patterns flag the forms they exist to catch.
    func testTheSweepSeesTheTreeAndFlagsEachForm() throws {
        let files = try Self.sourceFiles()
        XCTAssertTrue(files.contains { $0.path.hasSuffix("Sources/MsgrDesign/Tokens.swift") })
        XCTAssertTrue(files.contains { $0.path.hasSuffix("App/MsgrApp.swift") })
        let initializer = try NSRegularExpression(pattern: Self.rawColourPattern)
        for form in [
            "Color(hex: 0x123456)", "Color(lightHex: 0x1, darkHex: 0x2)", "Color(red: 1, green: 0, blue: 0)",
            "UIColor(red: 1, green: 0, blue: 0, alpha: 1)", "#colorLiteral(red: 1)", "Color(.sRGB, red: 1)",
        ] {
            XCTAssertEqual(Self.count(initializer, in: form), 1, form)
        }
        for allowed in ["context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)", "MsgrColor.dynamicUIColor(x)"] {
            XCTAssertEqual(Self.count(initializer, in: allowed), 0, allowed)
        }
    }

    // MARK: Helpers

    static let rawColourPattern = "(?<![A-Za-z0-9_.])(Color\\((hex|lightHex|red|white|light|\\.sRGB)"
        + "|UIColor\\((red|white|hue|displayP3Red|hex)|NSColor\\((red|white|calibratedRed|srgbRed)|#colorLiteral)"

    static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func sourceFiles() throws -> [URL] {
        var files: [URL] = []
        for folder in ["Sources", "App"] {
            let root = repositoryRoot.appendingPathComponent(folder)
            let walker = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
            for case let url as URL in walker where url.pathExtension == "swift" {
                files.append(url)
            }
        }
        return files.sorted { $0.path < $1.path }
    }

    static func isThemeSource(_ file: URL) -> Bool {
        let name = file.lastPathComponent
        return file.deletingLastPathComponent().lastPathComponent == "MsgrDesign"
            && (name == "Tokens.swift" || name.hasPrefix("Tokens+"))
    }

    static func matches(
        of pattern: NSRegularExpression,
        in file: URL,
        where keep: (String) -> Bool = { _ in true }
    ) -> [String] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return ["\(file.path): unreadable"] }
        let relative = file.path.replacingOccurrences(of: repositoryRoot.path + "/", with: "")
        return text.components(separatedBy: "\n").enumerated().compactMap { index, line in
            count(pattern, in: line) > 0 && keep(line) ? "\(relative):\(index + 1): \(line)" : nil
        }
    }

    static func count(_ pattern: NSRegularExpression, in line: String) -> Int {
        pattern.numberOfMatches(in: line, range: NSRange(line.startIndex..., in: line))
    }
}
