# MSGR-7.6-IOS red-first proofs

Retained output of the two required pre-fix red runs (2026-10-27, macOS arm64, `swift test`, run through
`test_lifecycle.py --resource build`). Each mutation was applied to the production code, the named test was run and
went red, and the mutation was reverted; the same tests are green on the shipped tree.

Mutations:
1. `Sources/MsgrStorage/MessageStore+HistoryExport.swift` — the cutoff predicate `m.timestamp >= ?` replaced by
   `(m.timestamp >= ? OR 1 = 1)` (enumeration returns all media).
2. `Sources/MsgrProtocol/HistoryArchiver.swift` — `HistoryTransferSession.ensureFresh()` emptied and `consume()` made
   unconditional (the consumed one-time key is never refused).

Command:

```
swift test --filter "HistoryArchiverTests/testTheArchiveCarriesAllTextAndExactlyTheMediaBoundary|HistoryArchiverTests/testAConsumedOneTimeKeyIsNeverReused"
```

Output (ids are per-run UUIDs):

```
Test Case '-[MsgrProtocolTests.HistoryArchiverTests testAConsumedOneTimeKeyIsNeverReused]' started.
HistoryArchiverTests.swift:216: error: ... failed - a replay under the consumed key must be refused
HistoryArchiverTests.swift:221: error: ... XCTAssertThrowsError failed: did not throw an error
HistoryArchiverTests.swift:226: error: ... XCTAssertEqual failed: ("2") is not equal to ("1") - exactly one key ever left
Test Case '-[MsgrProtocolTests.HistoryArchiverTests testAConsumedOneTimeKeyIsNeverReused]' failed (1.536 seconds).
Test Case '-[MsgrProtocolTests.HistoryArchiverTests testTheArchiveCarriesAllTextAndExactlyTheMediaBoundary]' started.
HistoryArchiverTests.swift:55: error: ... XCTAssertEqual failed: ("[<tooOld>, <atCutoff>, <recent>]") is not equal to ("[<atCutoff>, <recent>]") - exactly >= cutoff, stored, not view-once
HistoryArchiverTests.swift:56: error: ... XCTAssertFalse failed - one millisecond before the cutoff stays
HistoryArchiverTests.swift:58: error: ... XCTAssertEqual failed: ("Optional(4096 bytes)") is not equal to ("Optional(4096 bytes)")
HistoryArchiverTests.swift:59: error: ... XCTAssertEqual failed: ("Optional(4096 bytes)") is not equal to ("Optional(1048593 bytes)") - a multi-chunk file
HistoryArchiverTests.swift:60: error: ... XCTAssertEqual failed: ("3") is not equal to ("2")
Test Case '-[MsgrProtocolTests.HistoryArchiverTests testTheArchiveCarriesAllTextAndExactlyTheMediaBoundary]' failed (0.686 seconds).
	 Executed 2 tests, with 8 failures (0 unexpected) in 2.223 (2.223) seconds
```
