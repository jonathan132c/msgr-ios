# MSGR-18.5-IOS implementation handoff

The effective ticket was read through `spec_quality.py --effective-story`. The MSGR configuration has no
`scopeForbidden.IOS` entry. Changes stay inside this ticket's worktree; the workflow owns staging, commits and the
real contract publication.

## What is implemented

The encrypted nickname store and v20 migration, nickname-first shared name resolution (chat list, header, profile,
notification and call titles through `conversations.title`; group member rows through `GroupStore`), strictly newer
receive ordering, the ticket-ordered codec and vectors, own-device outbox publication, the nickname sheet and
safety-number copy, counterpart tests and the structured contract proposal. Secure backups, the initial-state snapshot
and history transfer go through `ExportableTitle`, so no exporter carries a nickname.

## Checks executed in the implement phase (lifecycle wrapper)

- `swift build --build-tests`: green after fixing one test compile error (`NicknameExportTests` called the internal
  `MsgrDatabase.close()` without `@testable`).
- `swift test` on ContactNicknameTests, DisplayNameRuleTests, MsgrMigrationNicknameTests, PeerProfileNicknameTests,
  PeerProfileNicknameGroupTests, NicknameExportTests, GroupInfoNameReadTests, GroupStoreTests, ConversationMuteTests,
  AccountStateSyncVectorTests, NicknameSyncCodecTests, NicknameSyncDeliveryTests, AccountStateSyncAuthorizationTests,
  ContactProfileModelTests, ContactProfilePresenterTests, ContactProfileNickname{Model,Presenter}Tests,
  SafetyNumberModelTests and NicknameContractReceiptsTests: all passed.
- `run_contract_gate_receipts.py`: the first run went red. Every scenario's gate exit was the expected one, but each
  was rejected as a no-op because the checker-input hash it computed from the Lane-resolved pair did not match what
  the registered `mock` checker received. `contract_gate.py` hands the checker `dict(spec)` with
  `spec.setdefault("name", name)`, and the producer had hashed the spec without that key. With the producer mirroring
  the gate exactly, all 11 scenarios pass: green, five deliberate breaks/boundaries (exit 1, the consumer named),
  unverifiable assertion (exit 2), the upstream consumer-role runs, and the isolated publish + read-back.
  `contract-receipts.json` is regenerated from that run.
- `swiftlint lint --strict`: four findings in touched files, now fixed (an over-long `GroupStore.info`, split into
  `rosterMembers`; one doc line over 120; a 4-tuple in `GroupInfoNameReadTests`; `PeerProfileNicknameTests` over the
  type-body limit, with its two group tests moved to `PeerProfileNicknameGroupTests`). Re-run clean.
- `make format-check` (`swiftformat --lint`): 0 files need formatting. `source_size.py`: no warning or error.
- `make uitest` with the repo's focused selection: `scripts/ci/ui-tests.py` refuses caller-supplied
  `-only-testing` selectors, so the run used the runner's own selection of 30 classes. Result: 158 passed, 0 failed
  on the iOS 17.5 iPhone 15 simulator (`.build/ui-gate.xcresult`). That includes all three
  ContactProfileNicknameUITests cases (AC2 save/remove retitling, AC3 the 32-character cap and blank Save, and the
  unknown contact's row). The runner reports a pre-existing `test-inventory-needs-policy-update` gap, so a full suite
  is still pending. The new class matches the policy's `MsgrUITests/ContactProfile*` patterns.

## Still pending

The plan's three pre-fix reds were not observed in this phase. Those are the byte order against the sorted encoder,
the equal-timestamp/larger-value rejection against the older tie-break, and exporter exclusion after a nickname
becomes the stored title. `NicknameSyncCodecTests.testTheSortedKeysEncoderWouldNotWriteTheContractOrder` shows that
the sorted encoder writes different bytes, but that is a comparison test, not an observed red. Visual comparison with
the claude.ai artboard, cross-client byte agreement with MSGR-18.4-ANDROID, live downstream contract coverage (the
expectation fixture proves expected compatibility only) and `make gate` also remain unverified. MSGR-18.2-IOS remains
the merge-order prerequisite.
