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

## Test fixture: two-face photo (MSGR-31.8-IOS)

`Tests/Fixtures/two-faces.jpg` (528 x 400 JPEG, sRGB 8-bit, SHA-256
`c15c75b826d2847b1828451b39264af6f27c868e102706c3df6b2a2539adafeb`) is a test input only: it ships in no app or
extension target. It is the thumbnail of Wikimedia Commons'
[File:Celia Cruz y Pedro Knight (cropped).jpg](https://commons.wikimedia.org/wiki/File:Celia_Cruz_y_Pedro_Knight_(cropped).jpg),
a studio portrait of two people, marked **Public domain** on Commons (author unknown). macOS Vision's face detector
finds exactly two faces in it, which is why it was chosen: it is what proves Blur faces' detector, flatten and send
(`CameraFaceDetectorTests`, `CameraSendModelBlurTests`, `CameraSendBlurRoundTripTests`). No GPS, EXIF or other
metadata is added to it; the round-trip test rewrites a copy with synthetic GPS / EXIF / TIFF at run time.
**Human check requested:** the Commons licence is a "public domain" claim for an unknown author; confirm it, or swap in
another photo with exactly two clear frontal faces (the tests assert two) and update this entry.

## Emoji sequence data (MSGR-5.22-IOS)

MsgrCore uses the Unicode 17.0 `RGI_Emoji_ZWJ_Sequence` data from ICU 79.1, including forms with optional
U+FE0F selectors omitted. Message flag recognition uses ICU 79.1’s `RGI_Emoji_Flag_Sequence` data.
[Unicode emoji data](https://www.unicode.org/Public/17.0.0/emoji/)

```text
UNICODE LICENSE V3

COPYRIGHT AND PERMISSION NOTICE

Copyright © 1991-2026 Unicode, Inc.

NOTICE TO USER: Carefully read the following legal agreement. BY
DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.

Permission is hereby granted, free of charge, to any person obtaining a
copy of data files and any associated documentation (the "Data Files") or
software and any associated documentation (the "Software") to deal in the
Data Files or Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, and/or sell
copies of the Data Files or Software, and to permit persons to whom the
Data Files or Software are furnished to do so, provided that either (a)
this copyright and permission notice appear with all copies of the Data
Files or Software, or (b) this copyright and permission notice appear in
associated Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
FILES OR SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall
not be used in advertising or otherwise to promote the sale, use or other
dealings in these Data Files or Software without prior written
authorization of the copyright holder.
```
