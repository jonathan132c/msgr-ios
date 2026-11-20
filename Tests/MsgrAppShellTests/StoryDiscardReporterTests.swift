@testable import MsgrAppShell
import MsgrCore
import XCTest

final class StoryDiscardReporterTests: XCTestCase {
    func testOnlyContentFreeReasonVocabularyCanReachDiagnosticOutput() {
        let reasons: [StoryDiscardReason] = [
            .disabled, .unauthorized, .malformed, .expired, .duplicate, .decryptionRefused,
        ]
        var lines: [String] = []
        for reason in reasons {
            StoryDiscardReporter.report(reason) { lines.append($0) }
        }
        XCTAssertEqual(lines, [
            "Story discarded: disabled", "Story discarded: unauthorized", "Story discarded: malformed",
            "Story discarded: expired", "Story discarded: duplicate", "Story discarded: decryptionRefused",
        ])
        XCTAssertFalse(lines.contains { $0.contains("https:") || $0.contains("attachment") || $0.contains("guid") })
    }
}
