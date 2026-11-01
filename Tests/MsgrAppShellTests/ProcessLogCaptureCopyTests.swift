import Foundation
import XCTest

/// Pins the two `ProcessLogCapture` copies together (MSGR-7.4-IOS): every "nothing logs" proof in MsgrAppShellTests
/// and MsgrProtocolTests trusts that helper's canary and redirects, and the two test targets cannot share one file
/// (see its doc comment), so a fix that reaches only one copy fails here instead of silently weakening the other.
final class ProcessLogCaptureCopyTests: XCTestCase {
    func testBothTestTargetsCarryTheSameProcessLogCapture() throws {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let shell = try Data(contentsOf: tests.appendingPathComponent("MsgrAppShellTests/ProcessLogCapture.swift"))
        let protocolCopy = try Data(
            contentsOf: tests.appendingPathComponent("MsgrProtocolTests/ProcessLogCapture.swift")
        )
        XCTAssertFalse(shell.isEmpty, "the MsgrAppShellTests copy was not read")
        XCTAssertEqual(shell, protocolCopy, "the two ProcessLogCapture copies differ; apply the fix to both")
    }
}
