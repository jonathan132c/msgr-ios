# MSGR-6.8-IOS: Add members render tests now check the element each case should draw

These are macOS XCTest results from `swift test`. They do not come from a simulator or a device.

## What changed

`Tests/MsgrConversationFeatureTests/AddMembersRenderTests.swift` (MSGR-6.5-IOS) used to compare two renders' TIFF
bytes with `XCTAssertNotEqual`. A change that only affected styling could keep two renders different even when the
chip, the button label or the error line was missing, so the test stayed green.

Every case still renders the real `AddMembersView(model:onBack:)` in an `NSHostingView` inside a 390 x 844 borderless
`NSWindow`, lays it out and draws it. It still fails with "the view did not draw" if nothing drew. Each case then
reads the element it expects from that hosting view's accessibility tree, by identifier, and checks its exact text
against the copy in `AddMembersPresenter` or the model. The tree is read the same way `FolderChipActionTests` reads
it: an `AXEnhancedUserInterface` request, then a breadth-first walk through Objective-C dynamic dispatch
(`AddMembersRender` in `AddMembersRenderInspector.swift`). `AXUIElement` is not used, because it needs an OS
accessibility permission. A present element is awaited for at most 5 s, and the walk stops as soon as the element
appears. Absence checks run only after an element that is present in the same render shows the tree has been built.

| Case | Asserted |
|---|---|
| idle | `add-members-add` reads "Select people to add"; no `add-members-chips`; no `add-members-confirm` |
| picked (Mara, Jonas) | `add-members-chip-mara` "Remove Mara", `add-members-chip-jonas` "Remove Jonas", `add-members-add` "Add 2 people" |
| Add | `add-members-confirm` present; `add-members-confirm-title` "Add Mara and Jonas to Tenants Union?"; `add-members-confirm-add` "Add to group" |
| success | `add-members-done-title` "2 people added"; `add-members-done-body` `The group now shows "You added Mara and Jonas".`; no sheet |
| Contacts, denied | `add-members-find-contacts`, the denied explanation, "Open Settings", the footnote; no `add-members-row-mara` |
| search "jon" | `add-members-row-jonas` present; `add-members-row-mara` and `add-members-row-dad` absent |
| 403 | `add-members-failure` "Only admins can add members now"; `add-members-chip-mara` kept; no `add-members-retry`; label "Add 1 person" |

## The mutation proof

```bash
python3 <kit>/.claude/hooks/test_lifecycle.py run --workspace msgr-ios --cwd <checkout> --mode mutate \
    --phase render-proof --timeout 7200 --resource device -- bash scripts/add-members-render-proof.sh
```

`scripts/add-members-render-proof.sh [BASE]` copies the checkout into `.build/add-members-render-proof/tree`. It
changes only that copy's `AddMembersView.swift`, one mutation at a time. Each replacement must match exactly once,
otherwise the script stops. The diffs it applied are kept in `docs/evidence/msgr-6-8-ios/mutations.diff`.

- **A: picking is reverted to a no-op.** The chip row is never drawn and the Add button always reads "Select people
  to add". The footer divider's fill also changes with the selection (`surface2` becomes `muted`). This is the
  unrelated styling change the story describes: it touches no chip, no button label and no copy, but it keeps the
  picked render's bytes different from the idle render's.
- **B: the 403 line is never drawn.** The footer divider's fill changes with the failure (`surface2` becomes
  `warn`), which keeps the refused render's bytes different from the picked render's.

Under each mutation the script runs the PRE-FIX test file (taken from `BASE`, default `origin/main`) and then the new
one. Afterwards it runs the new tests on the checkout itself. Each run builds first, and a build failure stops the
proof, so a red result is always a test failure and never a compile error.

| Run | Expected |
|---|---|
| mutation A, pre-fix assertions | PASS: byte inequality hides the missing chips and the unchanged label |
| mutation A, new assertions | `testPickingDrawsEachChipAndRelabelsTheButton` FAILS: R1 "picking Mara drew no Mara chip", R2 "picking two people did not relabel the Add button" |
| mutation B, new assertions | `testAForbiddenAddDrawsItsLineAndKeepsTheSelection` FAILS: R3 "the 403 line did not draw" |
| mutation B, pre-fix assertions | PASS: byte inequality hides the missing error line |
| this checkout, new assertions | all 7 PASS |

The script exits 0 only if every row holds. The executed runs are recorded in `docs/evidence/msgr-6-8-ios/`. The
committed evidence is one `<run>.exit` per run, `mutations.diff` and `summary.txt`. The script also writes one
`<run>.log` (swift test output) per run there, but the repo's `.gitignore` excludes `*.log`, so those logs stay
local to the checkout that ran the script. Build logs stay under `.build/`.
