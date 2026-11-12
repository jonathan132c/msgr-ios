# Add members contract receipts

MSGR-6.7-IOS updates the MSGR-6.5-IOS consumer record to describe the existing response mapping in
`GroupManager.refresh` and `GroupManager.permissions(_:)`. An unknown `members.role` drops that roster row,
which is lossy: the caller's own row then saves the group as `.left`, and a known member reads as departed
(sender keys forgotten, dropped from later fan-out). So `members.role` stays strict and a role expansion is
breaking for MSGR-6.5-IOS. An unknown value in any of `permissions.addMembers`, `permissions.sendMessages`,
`permissions.editInfo`, or `permissions.pinMessages` keeps the entire stored permissions object. Those four
fields declare `coercesUnknown: true` as an accepted risk, not as a safe fallback: a server tightening such as
`addMembers: owners` leaves the older, looser stored value, so client-side gates may offer an action the server
then refuses with 403. PATCH request assertions and required/non-null response fields remain strict.

`scripts/contract_receipts.py` checks both stored producers on isolated copies of the complete registered
store, then exercises each response enum independently. Expected verdicts are:

| Mutation | Exit | Severity | Breaking consumers |
| --- | --- | --- | --- |
| Response role gains `owner` | 1 | breaking | MSGR-6.5-IOS |
| Any response permission gains `owners` | 1 | breaking | MSGR-6.4-ANDROID only (iOS: accepted risk) |
| Response role loses `pending`, or any response permission loses `members` | 0 | dangerous | none |
| PATCH permission gains `owners`, or candidate PATCH role loses `pending` | 1 | breaking | MSGR-6.5-IOS |
| Missing or malformed groupKey wire entry | 2 | unknown | none; assertion could not run |

The publication rehearsal uses a second isolated store, reads the candidate back through `Lane.contract`,
and rechecks both producers. Consumer coverage labels are `registered-store`,
`implemented-candidate-proposal`, or `expectation-fixture`. After publication every resolved consumer is
`registered-store`; the published iOS record uses its read-back hash. The rehearsal context remains in the
scenario title and `readBack` data. The regression tests require both distinct stored producers, and compare
the other consumers' paths and hashes with the registered-store inventory after the rehearsal.

The receipts exercise declarations against the contract checker. They do not execute Swift decoding or
persistence and do not establish runtime, UI, or device observations.

## Regenerating

From this checkout:

```bash
python3 scripts/contract_receipts.py --kit <gantry checkout> --instance <MSGR board>
swift test --filter GroupContractReceiptsTests
```

The generator must exit 0 with every scenario `ok` and `allPass: true` in `contract-receipts.json`; the tests
pin the receipts to the current candidate and generator bytes. Before the regeneration,
`testEveryScenarioConsumerUsesAnAllowedCoverageLabel` failed with three invalid `registered-store (rehearsal
publish)` labels across the two post-publication re-gates.
