MSGR-9.5-IOS evidence. `proof-index.json` records each executed command, its terminal result and what is still
pending; nothing here is claimed from a fixture or a procedure alone.

Executed in the implementation round (lifecycle wrapper, cwd = this worktree):
- `swift build --build-tests`: green (after fixing two async/typed-throw test compile errors).
- Targeted `swift test` over MsgrStorageTests and every backup suite (BackupPaid*, BackupTierActivatorTests,
  BackupRunnerTests, BackupRunWiringTests, BackupSetup*, BackupNow*, BackupKeysVectorTests, BackupArchive*,
  AttachmentCipherTests, BackupEnroll*, BackupMediaStoreTests, BackupContractReceiptsTests): all passed.
- `python3 scripts/backup_paid_contract_receipts.py --kit <kit> --instance <MSGR board>`: exit 0, `allPass: true`,
  332 scenarios plus rejected no-ops and an isolated publication rehearsal; output `contract-receipts.json`.
- `swiftlint lint --strict` and `swiftformat --lint` over Sources/Tests/UITests: clean.
- `make xcodeproj`, then `xcodebuild test` on iPhone 15 / iOS 17.5 for BackupPaidUITests, BackupSetupUITests and
  BackupNowUITests: TEST SUCCEEDED, 10 tests, 0 failures (incl. testRelaunchSkipsCompletedMedia across a real
  terminate/relaunch). The xcresult stays local under .build and is not committed.

The retained paid archive JSONL is a structural counterpart fixture; its illustrative digest is not an encrypted
object vector. Crypto vectors and independent derivation checks are in BackupPaidMediaTests. Actual object/pointer
verification is in BackupPaidRunnerTests and BackupPaidRunWiringTests; the latter drives the production setup and
Back up now factories. The DEBUG persistent launch used by BackupPaidUITests drives those same factories and the
coordinator, with a dedicated test Keychain service and persistent object/request counts across terminate/relaunch.

Expectation fixtures for MSGR-9.6-IOS and MSGR-9.7-IOS establish expected compatibility only. They are not live
registrations and must never be published as implementations. The generator uses registered records when present,
resolves pairs with Lane readers and traces the consumers handed to the real registered checker. Compatible checks,
deliberate breaks, unverifiable assertions and rejected no-ops keep separate verdicts and coverage labels. The
isolated publication rehearsal verifies engine-canonical YAML record bytes and identical schema/vector bytes; it does
not publish to the real instance. Mock proves field/wire facts only; schema, crypto, signatures and runtime behavior
are proved by the Swift suites above.

Still pending: a runtime RED of the setup-to-run regression against baseline 315f6688 (production edits predated
this round, so no honest pre-fix run exists in this worktree); workflow publication and stored-record read-back;
live restore/lifecycle registration; Android restore execution; Jira Blocks merge ordering. Acknowledged upload
reuse does not establish distributed exactly-once delivery after a lost acknowledgement or a crash before local
accounting.
