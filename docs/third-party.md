# Third-party assets

Assets msgr bundles that it did not create, where they came from and under what licence. The fonts' licences ship
beside the faces themselves (`App/Fonts/*-OFL.txt`); this file records everything else.

## Sounds (MSGR-20.7-IOS)

Source: [Mixkit](https://mixkit.co/free-sound-effects/).
Licence: the **Mixkit Sound Effects Free License** — https://mixkit.co/license/#sfxFree

The files were copied with `cp`, byte for byte (no re-encoding, no trimming), from the program's supplied asset folder
into `App/Sounds/`, which the app target bundles to the root of `Msgr.app` (as it does `App/Fonts/`). Their SHA-256
digests are pinned by the app-hosted `BundledSoundTests`, which checks the BUILT bundle.

| Bundled as | Original Mixkit file | Length | SHA-256 |
|---|---|---|---|
| `App/Sounds/notification.wav` | `mixkit-software-interface-start-2574.wav` | 2.3 s | `7323c6ced9605a9b8a406cd088550d06d1a39dc8d37c9abfe52b536482468ad5` |
| `App/Sounds/message_incoming.mp3` | `mixkit-message-pop-alert-2354.mp3` | 1.1 s | `a5bff45cc4ce9af02afc9a0eb3c9b70fa1b5c31b8f686d5483fb43ffb9440f91` |
| `App/Sounds/message_outgoing.wav` | `mixkit-long-pop-2358.wav` | 0.5 s | `551c9e9a322d29efb24582b7465d8c5605338bd263d5c84eb93c148cf0648d48` |

`notification.wav` is the sound of every sounding message notification: the app's own banner (`LocalMessageNotifier`)
and the alert the Notification Service Extension rewrites, both through `MessageNotificationSound`
(`UNNotificationSound(named: "notification.wav")`, resolved by iOS against the main app bundle — so the file lives in
the app, never in the extension). `message_incoming.mp3` and `message_outgoing.wav` are bundled for the in-app
message sounds; nothing plays them yet.
