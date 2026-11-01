# MSGR-2.15-IOS — driven two-client avatar proof (AC1 + AC2)

**Status: PASS** — run 2026-10-31T15:24:46Z by `scripts/profile-avatar-evidence.sh` against a local msgr-server
(`0956fcc0530e`), a throwaway Postgres and a TLS S3-compatible object store that verified every
presigned signature. Two clients, A and B, each composed like the app (`AppEnvironment`, `ProfileHub`,
`LiveProfileEditor`, `LiveConversationMessaging`, `makeDeliveryParts`, `makeChatList`, `makeConversation`), registered
with real verified sessions; `LiveProfileAvatarTwoClientTests` drives them and renders B's screens. Object-store
requests: {'PUT': 2, 'GET': 2, 'DELETE': 1, 'unsignedOrRefused': 0}. Full record: [run.json](run.json).

| Step | Observation | Result | Screenshot |
| --- | --- | --- | --- |
| 2 | A's save uploads the sealed avatar (presigned PUT, signature verified, no Authorization) and `PUT /v1/profile` carries its `avatarKey` | PASS |  |
| 4 | B's chat row for A draws P1 (`ConversationRowView` rendered) | PASS | [b-chat-row-p1.png](b-chat-row-p1.png) |
| 4 | B's conversation header draws P1 (`ConversationHeader` rendered) | PASS | [b-header-p1.png](b-header-p1.png) |
| 6 | After A changes to P2 and B's next fetch, the row draws P2, not P1 | PASS | [b-chat-row-p2.png](b-chat-row-p2.png) |
| 6 | After A changes to P2 and B's next fetch, the header draws P2, not P1 | PASS | [b-header-p2.png](b-header-p2.png) |
| 6 | No decrypted name or presigned URL in the relay log | PASS |  |

The step numbers are the procedure's in [docs/manual-tests.md](../../../manual-tests.md) ("MSGR-2.15-IOS — profile
picture shared and changed across two devices"). B's next fetch is the foreground profile refresh after the 6 h stale
window; the test moves B's last-fetch time back by that window instead of waiting it out.
