# MSGR-25.4-IOS — light theme that follows the device appearance

## Mechanism

- `MsgrDesign/MsgrAppearance.swift`: `MsgrAppearanceChoice` (`system` / `light` / `dark`, default `system`) and
  `MsgrAppearance.resolvedScheme(for:)`, the ONE resolved-appearance entry point (nil = follow the device). With no
  choice stored, fresh installs and installs upgraded from the dark-only build are the same storage state.
- `ShellView` applies `.preferredColorScheme(MsgrAppearance.resolvedScheme(for: AppearanceSettingModel.shared.choice))` at the root
  (System → nil; ShellView+Appearance.swift). The forced `.preferredColorScheme(.dark)` is gone.
- `MsgrColor` tokens are adaptive (`Color(lightHex:darkHex:)`, a UIKit / AppKit dynamic provider); every dark
  variant is the pre-ticket hex. No light artboard exists: the light hexes cite this ticket and are held to WCAG
  4.5:1 for text, and the non-text controls (`waveformRest`, `timerInactiveRing`, `reorderHandle`) to WCAG 1.4.11's
  3:1 on `background` / `surface` / `surface2` (MSGR-11.190-IOS), by `TokensAppearanceTests`. A design pass may
  adjust them.
- UIKit bridges (`TabBarStyle`, `MsgrScreenTitle`, `PhoneNumberField`) use `MsgrColor.dynamicUIColor`, so a live
  switch re-resolves them without re-installing.
- Deliberate dark stages: the story viewer (unchanged, StoryViewer.dc.html) and the call screen
  (`CallScreenView` pins `\.colorScheme` to dark, Call.dc.html). Neither is in AC3's surface list.
- DEBUG-only `-msgr-ui-test-attachment-pick` (`UITestLaunchMode+AttachmentPick.swift` →
  `AttachmentMenuUITestPick.file`): XCUITest cannot drive the out-of-process file importer, so Add attachment's File
  picks a fixture text document through the real `pickAttachment` → `AttachmentPreviewSheet` path. Never in Release.

## Proof

| AC | Producer | Assertion |
| --- | --- | --- |
| 1 | `AppearanceUITests` fresh light / dark + existing-store relaunch | probe `ui-test-appearance` value AND measured tab bar + chat list luminance (> 0.5 light, < 0.3 dark) |
| 2 | `AppearanceUITests.testMidSessionAppearanceToggleSwitchesThemeLive` | `XCUIDevice.shared.appearance` flipped in-session; bounded waits on the probe and on the measured chat list and tab bar luminance; `app.state` stays foreground |
| 3 | `AppearanceWalkthroughUITests` (three launches: the conversation fixture, `folders`, the in-app banner relay) | Settings, chat list, conversation, contact profile, New message, the attachment menu, the attachment preview, the folder chip menu, Delete folder, the Nickname sheet, the Block confirmation and the in-app banner (plus Privacy and Disappearing messages): each judged screenshot attached, and each measured light across its WHOLE surface — the window for a screen, the sheet / card / dialog's own frame for an overlay (the folder scrims are appearance-independent dimming) — as ≥ 50 % light pixels (luminance ≥ 0.55) over the surface AND ≥ 20 % in every cell of a ≈ 90 pt grid (at most 3 × 6), so no region can stay dark under a light average |
| all | `TokensAppearanceTests`, `AppearanceResolverTests`, `AppearanceWiringTests` (swift test, macOS) | dark = legacy hex, light differs, dark stages invariant, text contrast ≥ 4.5:1, control contrast ≥ 3:1, resolver default System |

Run from the repo root (device resource; the lane's wrapper):

```bash
bash scripts/appearance-evidence.sh
```

It writes `docs/evidence/msgr-25-4-ios/` (`swift-tests.txt`, `ui-tests.json`, `screenshots/*.png`, `summary.txt`)
and exits 0 only when every required case ran and passed and every walkthrough screenshot was exported. The
token-layer pre-fix red is `docs/evidence/msgr-25-4-ios/prefix-red.txt`.

## MSGR-25.1-IOS — the stored Appearance choice

- The Settings tab's Appearance control (`SettingsTab+Appearance.swift`: System / Light / Dark) drives the SAME
  root modifier through `AppearanceSettingModel` (`AppearanceSetting.swift`); no second resolution path exists.
- The choice is per device: the raw `MsgrAppearanceChoice` in standard defaults (`msgr.appearance.choice`), read before
  the first frame by `ShellView.launchAppearanceChoice(reading:)`. Nothing saved, or an unknown value, is System.
- A DEBUG UI-test launch never touches the defaults: with `-msgr-ui-test-store <name>` the choice is a file in that
  pinned throwaway directory (so a relaunch restores it), otherwise it lasts the session — the MSGR-25.4 suites
  above always start on System.
- Proof: `AppearanceSettingModelTests` + `AppearanceWiringTests` (swift test) and `AppearanceSettingUITests`
  (`make uitest UITEST_ARGS=-only-testing:MsgrUITests/AppearanceSettingUITests`): exactly three options with System
  selected on a fresh and a reopened store (AC1), Light / Dark applied at once against the device (AC2), System
  following `XCUIDevice.shared.appearance` live, also after returning from Light (AC3), and Light / Dark restored
  after terminate + relaunch (AC4) — each by the probe and measured Settings / tab bar luminance.
