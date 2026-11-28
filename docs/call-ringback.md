# Outgoing call ringback (MSGR-8.10-IOS)

`CallCoordinator` requests local progress audio only after submitting an outgoing offer. Both voice and video use
the same generated 440/480 Hz PCM cadence: two seconds of tone, four seconds of silence, repeated by AVAudioPlayer.
The iOS-only MsgrCalls target owns playback. MsgrCallFeature still depends only on MsgrCore and MsgrDesign.

Waiting for an answer is independent of WebRTC's early `connecting` callback. A valid answer invalidates the waiting
intent and awaits the callId's native stop before applying the remote SDP. A connected callback also stops the tone
defensively. Hangup, decline, busy, received timeout, failure and account shutdown stop before publishing `ended`;
shutdown also awaits cleanup before removing its screen. Duplicate answers and obsolete callbacks cannot restart
an answered call or stop a replacement call's player.

The native player holds a lease on the existing call audio session. Voice defaults to the receiver (`voiceChat`),
video to speaker (`videoChat`, `defaultToSpeaker`), with Bluetooth allowed and no output-port override. The player
does not change system volume. With CallKit installed, it waits for `didActivate`, stops during `didDeactivate` or
an interruption, and resumes only if the outgoing request is still waiting. Releasing its lease leaves the live
peer's lease intact. The media factory and ringback adapter are resolved at use time, including push-built stacks.

Actual playback notifications, including refusal and interruption, flow through `CallEvent.ringback` to
`CallScreenUpdate.ringback` and `CallModel.isRingbackPlaying`. A request alone never claims playback. Minimize and
restore retain the same model and player. History and CallKit ignore playback events.

## MSGR-8.11-IOS: silent ringback on the caller

With CallKit installed the tone can play only after CallKit's `didActivate` for the outgoing call, and CallKit
activates whatever session it finds once the `CXStartCallAction` is fulfilled. Before this fix nothing configured
that session first: the call's `playAndRecord` / `voiceChat` configuration ran only when the coordinator created the
peer connection (and again in the player's start), on its own task, racing the start transaction. From a launch or
after an in-app cue the category was the `.ambient` that MSGR-4.28-IOS sets, so the session CallKit activated for
the call was not a call session. `CallKitBridge` now calls `CallAudioSessionControlling.prepareCallAudio(video:)`
(category, mode and options only, never activation; `WebRTCAudio.configure`) BEFORE it requests the start
transaction, as CallKit expects. The incoming / answer path is unchanged.

This is the best reading of the code, not a reproduction: the inaudibility is a device-only CallKit observation that
no host or simulator check can show. The red-then-green signal is the ordering itself
(`CallKitActionTests.testOutgoingStartConfiguresCallAudioBeforeFulfill`, red on the pre-fix bridge). Audibility
stays pending until docs/manual-tests.md's MSGR-8.11-IOS section has been run.

## Verification

Automated coverage (`swift test` unless noted):

- Waiting, answer ordering, exits and races: `CallRingbackTests` and `CallRingbackRaceTests` (MsgrProtocolTests),
  plus the Signal-encrypted answer through `EnvelopeProcessor` in `CallRoundTripTests`.
- Presentation and system consumers: `CallModelTests`; `CallWiringTests` (the native stop completes before the
  screen and banner are dismissed, for decline, busy, received timeout, caller hangup and account shutdown);
  `CallKitActionTests` (CallKit End, provider reset, received timeout, and the MSGR-8.11-IOS configure-before-start
  order for voice and video); `CallHistoryRecordingTests`.
- Native player (app-hosted, iOS simulator, after regenerating the project from project.yml):
  `MsgrAppTests/NativeRingbackPlayerTests`. Its controlled backend covers activation, interruption, refusal, callback
  scoping, route configuration and ownership, and `prepareCallAudio` replacing an `.ambient` session; the isolated
  AVAudioPlayer smoke test plays and stops the real generated WAV buffer.

All physical observations are pending. Follow the MSGR-8.10-IOS procedure in [manual-tests.md](manual-tests.md).
Automated state assertions cannot establish audibility, physical routing, system-volume behavior or acoustic
handoff. Timeout tests inject the existing production `hangup(reason: timeout)` receive path; there is no local
unanswered-call deadline in this coordinator. Automatic deadline generation and live timer expiry remain pending,
as do the existing MSGR-8.3/8.4/8.5 device observations.
