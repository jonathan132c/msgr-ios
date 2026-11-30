# Safety numbers (MSGR-2.7-IOS)

What both clients must compute identically so two people can compare a 60-digit safety number, or scan each other's
QR code, across iOS and Android (MSGR-2.6-ANDROID). Pinned by `Tests/MsgrStorageTests/SafetyNumberTests.swift`;
changing anything here changes every user's safety number.

## The fingerprint

- LibSignalClient's `NumericFingerprintGenerator(iterations: 5200).create(version: 2, …)`: iterated SHA-512 over each
  side's identity public key and stable identifier (`SafetyNumberGenerator` in MsgrStorage).
- **Stable identifier**: the 16 raw bytes of the account's ACI UUID (big-endian, as `UUID.uuid` lays them out), never
  the UUID's text and never a phone number. An ACI is matched case-insensitively.
- **Keys**: the remote key is the peer's stored identity key (the lowest device id's `identity_keys` row; identity is
  per account); the local key is the Keychain identity key pair's public key.
- **Displayable**: 60 ASCII digits, the same whichever side computes it; shown as 12 groups of 5 (3 lines of 4,
  falling back to 3/2/1 groups per line when 4 do not fit at large Dynamic Type) in JetBrains Mono
  (`SafetyNumberDigits`).

## The QR code

- The payload is the **scannable fingerprint** (`ScannableFingerprint.encoding`, a version-2 protobuf of both sides'
  fingerprints) as **standard base64 with padding** (`SafetyNumberQRPayload`). Text, because an iOS scan
  (`AVMetadataMachineReadableCodeObject.stringValue`) only returns a string.
- Rendered with CoreImage `CIQRCodeGenerator`, error correction `M`.
- Comparing: decode the scanned text, then `ScannableFingerprint.compare(againstEncoding:)` of OUR fingerprint
  against it. Undecodable text, a parse error, a version mismatch and `false` are all a **mismatch**. A comparison
  never writes the verified flag; only "Mark as verified" does.

## Vectors

Upstream libsignal's version-2 vector (rust/protocol/src/fingerprint.rs, phone-number identifiers `+14152222222` /
`+14153333333`) — proves the wiring:

| | |
| --- | --- |
| Alice identity key | `0506863bc66d02b40d27b8d49ca7c09e9239236f9d7d25d6fcca5ce13c7064d868` |
| Bob identity key | `05f781b6fb32fed9ba1cf2de978d4d5da28dc34046ae814402b5c0dbd96fda907b` |
| Displayable | `300354477692869396892869876765458257569162576843440918079131` |
| Alice scannable (hex) | `080212220a201e301a0353dce3dbe7684cb8336e85136cdc0ee96219494ada305d62a7bd61df1a220a20d62cbf73a11592015b6b9f1682ac306fea3aaf3885b84d12bca631e9d4fb3a4d` |

msgr's vector — the same two keys with ACI identifiers:

| | |
| --- | --- |
| Alice ACI | `3f2c6a3e-1b7d-4c39-9a51-2d8e7f6b4c10` |
| Bob ACI | `9d0652a3-dcc3-4d11-975f-74d61598733f` |
| Displayable (either side) | `392684688912706985634899866593617386288076254896458206571583` |
| Alice's QR payload | `CAISIgogDSfciQRBY/MLyb7pPxjij0i10aOL7wIjxo2Eja7hvH0aIgogoHDwRIrM56ZIwIB4STAejf9gS63EnEt5sa4vIIu/xxc=` |

## Verified contact badge (MSGR-30.1-IOS)

Chats, Find contacts and Add members show the seal on the bottom-trailing corner of a verified contact’s avatar.
VoiceOver reads “safety number verified” in the row label when the seal is visible. Both pickers also expose
“Marked by you” in the button’s value, so an address-book name cannot supply that value. Add members includes
the selection state in the same value. Find contacts reports “Safety number status unavailable” until the store
supplies a snapshot and after a read failure. The conversation header, contact profile and Verify screen use the
same seal beside their text.

Both pickers observe verification for their candidate ACIs. A contact with at least one known device
qualifies when every stored device key is verified, including before the first chat. Clearing verification or receiving
a changed key removes the seal while the picker is open. Group and Note to Self avatars are always plain.

- **AC1** `LiveContactDiscoveryTests/testBothPickersShowVerifiedAvatarsAndLabelsWithoutAnExistingChat`
  checks the rendered seal and accessibility attributes in both pickers before a direct chat exists. Its keyless
  contact’s name is “Mara, initials, safety number verified”. The test checks that both pickers announce
  “Safety number verified” or “No verification mark” before introducing the contact name, and that Add members
  reports selection in the button value. `FindContactsModelTests/testVerificationWaitsForResultsAndRecoversFromAReadFailure`
  checks that Find contacts clears the last verification result on a read error and restores it after retry.
  [Swift test results](evidence/msgr-30-1-ios/swift-tests.txt)
- **AC2** `ContactProfileUITests/testVerificationToggleUpdatesChatAvatarWithoutRelaunch` checks that the badge
  appears and disappears in one launch. `IdentityVerificationTests/testChatListEmitsUnverifiedWhenVerifiedKeyIsReplaced`
  checks that replacing a verified key clears the badge in the live chat list and adds one change notice.
  [Toggle result](evidence/msgr-30-1-ios/ui-tests.txt) · [Key-replacement result](evidence/msgr-30-1-ios/swift-tests.txt)
- **AC5** `ChatListUITests/testVerifiedAvatarSpokenOnceForPhotoAndInitials` checks both a photo and an initials
  avatar. The unverified row label omits “verified”. After verification, each label includes “safety number verified” once.
  [VoiceOver label result](evidence/msgr-30-1-ios/ui-tests.txt)

### Legacy verification glyph audit

The pre-change source had four verification uses of the exact SF Symbol `checkmark` in the chat row, conversation
header, contact profile and Verify toggle. A search of the candidate's production source found three uses, all for
other controls.

```text
$ rg -n --sort path -F '"checkmark"' Sources App NotificationServiceExtension
Sources/MsgrAppShell/SettingsTab+Appearance.swift:61:                    Image(systemName: "checkmark")
Sources/MsgrConversationFeature/AddMembersView+Overlays.swift:69:                Image(systemName: "checkmark")
Sources/MsgrConversationFeature/AddMembersView+Parts.swift:153:                Image(systemName: "checkmark")
```

The results are the appearance selection, Add members completion and Add members selection indicators, respectively.
The broader `checkmark` search also found the shield icons for QR matching and safety-number change notices and
the checkbox for backup setup.

## Identity changes

A peer's identity key changing (re-registration) is recorded in the same transaction that replaces the key: the row
becomes `changedUnverified` (the verified flag is cleared), and one "Your safety number with X has changed" system row
(`system_type = 'identityChanged'`) is inserted per new key. Sending is refused until the user taps **Accept new
safety number**, which trusts the key without verifying it; if that write fails, the banner stays and says "Could not
save. Try again.". The badge (conversation header, chat-list row) shows only while every device row of the peer is
verified. **Mark as verified** verifies only the device rows holding the key the screen displayed (the lowest device
id's), so a device with a different or changed key keeps the contact unverified (or blocked) until that key is
accepted or compared.

## Local contact verification (MSGR-30.4-IOS)

Pickers can match contact ACIs against `MsgrSignalProtocolStore.verifiedContactACIs()`. The stream reads the
encrypted identity store and observes the initial set and subsequent membership changes after commits. If the
consumer falls behind, it receives the latest pending set. An ACI is included when it has at least one stored
device and every stored device is verified. The lookup is read-only and works even when the contact has never
had a conversation. Clearing verification or replacing a verified device key removes the contact from the set
while the same subscription is open.
