# MSGR-4.29-IOS: opening a conversation lands at the bottom

Opening a conversation from the chat list must land scrolled to the bottom, with the newest message visible, including
when message content (photos) sizes in asynchronously after the first layout. This records the red / green pair for
the UI test that pins it. This is simulator evidence, not a trial on a physical device.

## Cause

`AttachmentImageView` lays a stored photo out as its 44 pt placeholder first, then decrypts it in `.task(id:)` and
swaps in the scaled photo (up to `ConversationStyle.attachmentImageMaxHeight`). Those rows grow AFTER the open's
follow (`ConversationBottomFollow`'s `.task(id: lastMessageID)`) has scrolled. The growth pushes the end of the
messages below the viewport with no viewport resize and no entrance (`MessageEntranceModifier` never runs on open), so
`ConversationScrollState.observe(_:)` read the sample as the reader leaving the bottom (`isAtBottom = false`) and
issued no follow: the newest message was left under the composer or off screen.

## Fix

`ConversationScrollCoordinator.conversationOpened()` (once per screen, from `ConversationBottomFollow`'s `onAppear`)
begins `ConversationScrollState.beginOpenSettle()`. While the open settles every sample that finds the end of the
messages below the viewport answers `.followToBottom` through the existing follow machinery (row id first, then the
sentinel on iOS 17 / the `ScrollPosition` edge on iOS 18+), coalesced while a follow is in flight. The settle ends at
the reader's first drag (`dragChanged(true)`, so MSGR-4.12/4.13-IOS's "never under a finger, never force the newest on
a reader of history" hold) or after `openSettleWindow` (5 s, so a pan-less VoiceOver scroll is never pulled back for
long and a follow that cannot reach an estimated edge cannot repeat for ever).

## Reproduction

```bash
make uitest UITEST_ARGS='-only-testing:MsgrUITests/ConversationOpenScrollingUITests/testOpeningAConversationWithAsyncSizingImagesLandsAtTheBottom'
```

The fixture is `-msgr-ui-test-scroll images` (`UITestConversationMessaging+ScrollImages`): the 84-message scroll
history with a STORED photo (sealed into the launch's encrypted attachment store, marked stored) after rows 78, 80
and 82, so the photos really decrypt and size in after the open. The test waits until every laid-out
`attachment-photo` frame is taller than the placeholder, then asserts, from the settled layout, that
`scroll-history-83` is fully visible above the composer and that no new-messages pill is shown.

The pre-fix run is the same tree with the one call that begins the settle disabled
(`.onAppear { coordinator.conversationOpened() }` in `ConversationBottomFollow`), which leaves every scroll path exactly
as it was before the fix.

## Result

| | Pre-fix | Fixed |
|---|---|---|
| `testOpeningAConversationWithAsyncSizingImagesLandsAtTheBottom` (iPhone 15, iOS 17.5) | not yet run | not yet run |
| `ConversationScrollOpenSettleTests` / `ConversationScrollCoordinatorOpenTests` (`swift test`, macOS) | n/a (new API) | Passed |

The device pair has not been captured yet: the implementation round's pre-fix run waited more than 13 minutes on the
shared simulator queue without being admitted and was stopped. At the policy level the mechanism is pinned by
`testWithoutTheSettleTheSameGrowthIsReadAsLeavingTheBottom`: without the settle the same growth sample flips
`isAtBottom` false and answers `.none` — no follow, which is the reported behavior. Record the device pair here (and
the `xcrun xcresulttool get test-results tests` JSON under `docs/evidence/msgr-4-29-ios/`) once it has run.
