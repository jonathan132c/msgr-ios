# MSGR-23.3-IOS Stories proof map

Task-11 parity: msgr-desktop's MSGR-23.4-DESKTOP landed its story vectors (`docs/content-schema.md`, commit
`7d06d2969d3b00ac04e54f2f74c522c62c9f55d5` on its main). All four story vector lines (story-text,
story-photo-group, story-text-and-attachment, story-http-link) are byte-identical to this repo's
docs/content-schema.md, which carries msgr-android's MSGR-23.2-ANDROID bytes, so the three clients commit the
same vectors. The declared upstream compatibility check (contract_gate.py) belongs to the controller.

Status (implementation step, 2026-11-19): `swift build --build-tests` and the simulator
`xcodebuild build-for-testing` (app, MsgrAppTests, MsgrUITests) compile; the targeted host selection of every
new/changed story, privacy, migration and envelope-path test class (125 cases) passed; `swiftlint --strict` and the
pinned SwiftFormat lint are clean on every changed file; the nonpublishing contract_gate.py check reported no
breaking consumers. 2026-11-20: on the iPhone 15 / iOS 17.5 simulator, every StoriesUITests case (seeded sections,
chrome and measured tap targets, loading, initial / live failure and retry, disable-clear-reject-restore, relaunch
persistence), PrivacyUITests, TabBarUITests and MsgrAppTests' StoriesRenderTests passed (`xcodebuild
test-without-building -only-testing` of those four classes). Not run here: the plan's pre-fix red UI run and the
full lane gate — the controller owns those.

- AC1: StoriesUITests.testSeededSectionsMetadataAndAccessibility and StoriesModelTests
  use StoriesFixture's encrypted database and shared injected clock.
- AC2: StoriesModelTests.testExpiredIndividualStoryIsDeletedAndMaraRetainsTwoUpdates proves the physical row
  deletion and retained count; the presenter filters expired individuals even before a successful deletion.
- AC3: StoryEnvelopeTests uses real PreKeySignalMessage/SignalMessage ciphertext and asserts guid-only refusal,
  no added conversations/messages/stories, and delivery ACK. Group membership is authoritative for groupId.
- AC4: StoryCodecTests/ContentDocumentVectorTests pin Android's literal bytes and padding; StoryEnvelopeTests
  verifies persisted fields and pointer-only storage through the real decrypt/transaction path.
- AC5: StoriesUITests.testDisablingClearsRejectsAndRestoresEmptyTab reads database-backed probes and injects a
  genuine encrypted story after Off; a pinned throwaway store proves relaunch persistence.
  StoryPrivacyRaceTests coordinates both receive/disable orderings using transaction barriers.
  StoriesModelTests.testStoppedObservationCannotReshowStoriesClearedWhileTheTabWasHidden covers a stopped
  tab's cached snapshot across Off/On, before its new observation emits.
- AC6: StoriesUITests.testChromeAndMeasuredTapTargets measures both 44-point controls; StoriesStyleTests pins
  the artboard dimensions; StoriesRenderTests attaches a 390 × 844 window to the host app's scene, waits for the
  seeded observation's rendered hierarchy, checks the registered display font and retains a render of all five rows.
- Source-readiness performance repair: StoryStore now appends into mutable per-group accumulators before
  constructing immutable rows; it uses the query's newest-first ordering when sorting the resulting rows.
  StoryStoreTests.testSnapshotAccumulatesALargeGroupAcrossAuthorsWithoutLosingUpdates supplies 512 surviving
  updates across authors, timestamp ties and viewed states, plus an expired row and a separate direct row.
- Source-readiness loading/error repair: StoriesView renders loading, failure with Try again, and successful
  content separately. An observation failure clears stale rows. StoriesModelTests covers delayed empty success,
  failed opening, live observation failure and retry into the real store. StoriesUITests adds loading,
  initial-read failure/retry, and live-failure/retry cases; DEBUG probes release/fail observations explicitly.
  Only successful empty snapshots show No stories yet. These new tests have not been executed here.
- Expiry: StoryExpiryJobTests independently covers cold-launch deletion, nearest timer, exact boundary,
  earlier-insert rescheduling and cancellation without deletion. Tab appearance is StoriesModel.appear.
  The production launch open (`AppEnvironment.openSharedStore`) runs StoryExpiryJob.purge on the stories clock;
  StoryLaunchPurgeTests drives that real open and keeps only the unexpired story.
  StoryWiringTests injects a failed physical deletion and proves model invalidation and the next distinct deadline.
  StoryExpiryJobTests.testFailedStoreOpenRetriesObservationOnNextActivation covers recovery from an unreadable
  store and live rescheduling after recovery; stale observation tasks cannot replace a later activation's observer.
- Attachment cleanup: StoryAttachmentCleanupTests covers actual sealed-file deletion, rollback preservation,
  atomic disabling and orphan retry/preservation. Remote attachmentId is never used as a local file id.
- Atomicity: StoryEnvelopeTests aborts story/guid/session writes independently, checks session rollback, retries
  the same ciphertext, and replays an already committed guid with unreadable bytes to prove pre-decrypt dedup.
  StoryStoreTests also pins viewed-state preservation when a new guid repeats the author/timestamp key.
- Boundary/diagnostic: StoryDeliveryTests asserts zero object/download callbacks, guid-only cryptographic
  refusal with diagnostics after commit, and a mailbox transport failure that remains a network failure.
- Contract: contracts/msgr-23-3-ios.yaml declares real server and Android dependencies and the receive schema.
  StoryContractTests binds its vector identifiers/schema to actual production codec results. The controller must
  also run the nonpublishing contract compatibility check; no contract receipt is claimed here.

No full suite, staging, commit or push was run. Only the ticket's changed/new test files should execute outside CI.
Existing migration inventory assertions were updated alongside v21_stories; their changed files join the controller's
targeted selection. Identity replacement through a story follows the playbook invariant like every other envelope:
changedUnverified trust plus the one identityChanged notice in an existing conversation; only the story is dropped
(StoryEnvelopeTests.testRefusedStoryIdentityChangeKeepsUnverifiedTrustAndTheSafetyNumberNotice).
For this repair the controller's targeted selection is StoryStoreTests, StoriesModelTests and StoriesUITests,
plus touched-module/test compilation and lint/format checks. The nonpublishing upstream compatibility check
remains required; local StoryCodecTests/StoryContractTests do not replace it.
The source-only whitespace check (`git diff --check`) passed; it is not a runtime or compatibility proof.

The required plan-context read succeeded for digest
`3227c5a385c2eb8610431b59035aa54a684dc71a5187487fe2a9a9b72f648c03`; its authoritative feedback field was empty.
The group-title/receipt model test waits for the combined title, newest metadata and update count before asserting,
so a title-only observation cannot satisfy its receipt wait.
