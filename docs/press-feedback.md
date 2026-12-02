# Press feedback

The design source is `design/msgr/DesignSystem.dc.html`. `MsgrPressStyle` paints the `MsgrColor.raised` token on
ghost controls during a press. A filled button places `msgrPressFill` at its existing paint boundary and uses
`MsgrPressStyle(paintsLabel: false)` to pass the press state through its label. The background path grows 1 pt
on each edge and 1 pt at each corner. The paint uses a 0.20 s spring with 0.15 bounce. Reduce Motion applies the
paint changes immediately on both touch-down and release. A ghost control on a `surface2` host (the folder menu card,
the folder Undo toast) passes `MsgrPressStyle(raised: ChatListStyle.surface2PressFill)`, because dark `raised` and
`surface2` are the same colour.

| Control | Press state and paint |
| --- | --- |
| Registration primary and other filled buttons | SwiftUI's `ButtonStyle.Configuration.isPressed` and the existing fill, including `MsgrColor.accentFade` |
| Icon buttons, tappable rows and cards | `MsgrPressStyle` paints the label boundary for ghost controls. Filled controls, including message link-preview cards, place `msgrPressFill` at their original background boundary |
| Folder chips | The capsule paints within the original 36 pt visual boundary. The 44 pt interaction frame, 0.5 s options gesture and menu anchor stay on the existing control |
| Outlined Edit folders chip | The raised circle grows from the 36 pt dashed outline inside the 44 pt target |
| Add members, story composer and backup setup | Member capsules and color swatches grow their own fill. Unselected segments, unselected tiers and quiet actions supply an absent fill so the painter uses the raised color during a press |
| Active-call banner | The shared painter grows the existing accent gradient inside the protected banner |
| Folder-menu, folder-delete and Add members dismissal | The scrim buttons send press state to the shared painter at their existing boundaries |
| Create folder | The transparent dashed button gains a raised press fill that follows the outline's 18 pt corner radius before expansion |
| Accent and Privacy switches | The capsule track receives the button's press state at the track boundary. The track, knob and row keep their existing layout |
| Conversation profile and microphone | The existing tap and recording gestures supply state to the same painter |
| Native tab bar | `TabBarIdentifiers` installs a passive observer. The UIKit hit hierarchy supplies the paint bounds. When accessibility metadata is unavailable, the observer resolves the touched item from its laid-out siblings. Each item retains its own paint during release and UIKit handles selection |
| Country code, attachment, Chats More, conversation More and story viewer More | `MenuTriggerContact` observes contact with the trigger. For a direct press the window observer resolves the action from the touched cell, including labels beside the hit view. It hit-tests movement only during an action press or an active native menu interaction. When UIKit takes over a continuous drag, the observer follows the native menu pan |
| Chat-row and message long press | `msgrPressContextMenu` supplies actions to the native context menu on demand. The native reaction palette allocates its own cells. On iOS 26 the observer resolves an unidentified palette cell from the nested collection inside the message menu |
| Contact profile, group actions, linked devices, username, Privacy and story confirmations | The original native confirmation dialogs supply action frames, hit targets, dismissal and modal accessibility. The window observer paints their identified actions |
| Story link entry | The native Add link alert keeps its system layout. The window observer paints its action bounds |
| Share sheet picker | Cancel, Done and each conversation row use the shared style. A row grows its own rounded fill |
| Discard this story? and Turn off backups? | UIKit lays out the cancel and destructive buttons. The window observer paints their native action bounds |
| Safety-number scanner Cancel | The shared style forwards the label's press state to the full-width background outside the button |
| Linked-device swipe | A swipe toward the leading edge shifts the full-width row content and reveals the styled, full-height Unlink button at the trailing edge. VoiceOver can request the same confirmation through the row's Unlink action |
| New folder and New message toolbars | The toolbar items contain `MsgrPressStyle` buttons |
| Profile and story media, group invite and username share | App-owned buttons use the shared style and present the system chooser or share sheet |

The [source search and ownership map](evidence/msgr-27-1-ios/press-source-audit.tsv) covers `App` and
`Sources`. Each row records the source location, matched text, and its route to the shared painter or the
reason the match needs no app-owned press paint. The base search found plain button styles and a separate
folder-chip scale style. Button entries cite the style on their own modifier chain or name the enclosing
container that supplies it. Entries that forward press state to a separate fill also cite its paint site.

- `TabBarIdentifiers` and `TabBarPressObserver` connect the native tab items to the shared painter.
- `MsgrNativePressPaint` draws the same `MsgrPressOutline` in a shape layer and evaluates the spring used
  by `MsgrPressStyle`. UIKit can lay out menu items without re-entering SwiftUI layout.
- When UIKit cancels a touch, the observer collects menu interactions at the finger's location. It watches their
  appearance as the main run loop processes events, then attaches to the native pan when the actions appear.
  A stationary finger can begin sliding after presentation. Hiding the window or deactivating the scene clears tracking.
- `ConversationHeader` and `VoiceRecorderButton` supply touch state to the painter without changing their existing
  activation gestures. The accent and Privacy toggle styles render their own app-owned buttons.
- The duration wheels in `TimerScreenView`, the system photo picker, share sheet, keyboard and permission prompts
  have system-owned controls. Their app-owned buttons open them.
- The backup alert requires an explicit choice. Story navigation gestures, quote and reorder drags,
  image zoom, inline text links and text-entry focus are gestures or text interactions.
- DEBUG `UITest*` probe buttons are not exempt: they use `MsgrPressStyle`, and the in-app banner probe's UIKit
  button drives `MsgrNativePressPaint` from its own touch events. Search hits for toolbar visibility configure
  navigation chrome.

`scripts/press_style_audit.py` checks every SwiftUI `Button` in `App` and `Sources`, including a button with no
style applied. A button passes when the first `.buttonStyle` on its own modifier chain or an enclosing container
is `MsgrPressStyle`, or when it is content of a native menu, context menu, confirmation dialog, alert or VoiceOver
action list. Any other style, or no style, fails. A `UIButton` passes only in a file that attaches
`MsgrNativePressPaint`. `--self-test` proves the audit fails on unstyled, plain and unpainted UIKit buttons.

The renderer’s DEBUG fixture records press state transitions, evaluated fill paths and opacity, layout rectangles
and window crops. It publishes a bounded trace after restoration. A menu action can disappear on selection,
so its held samples are retained and published when the selection gesture ends.
`PressFeedbackUITests` attaches the traces for registration, timer, tab, folder chip and invite share touches. The
primary-button test samples the accent gradient at one-quarter and three-quarters of the button width. At each
position it checks that the held paint carries the original color into the 1 pt strip above the button and that
release restores both the interior and the exposed background. The timer
color check selects Light and Dark in the app’s Appearance control and waits for the resolved scheme before pressing.
With Reduce Motion, the test captures screen-updated crops of both the primary and timer on the first refresh after
each transition and compares their pixels with independently captured held and restored crops. The primary fixture
evaluates the shape passed to `contentShape(.interaction, …)` using its current local bounds at rest and on
each press transition. Its independent gesture count ties the held path to the current touch. The test checks
the path bounds, samples just inside and outside each edge midpoint, and checks all four rounded corners. Holds
half a point inside and outside the edge check which action fires. The tab test disables the metadata lookup
and requires an intermediate frame before the first touch reaches full expansion. The mention test holds the
padded area of a suggestion and checks the completed draft. The invite share test checks that a drag off the
trigger cancels sharing and a tap submits the expected URL.
`MsgrPressStyleTests` pins the spring and shape math. `TokensAppearanceTests` pins the raised color in both
appearances.

`NativeMenuPressUITests` compares the held paint with the target exposed by the system palette. The country-menu
tests check the trigger’s painted bounds at accessibility text size and press the trailing padding of a country row
to measure the held fill and confirm selection. The discard-alert test holds both actions and compares their
paint with the frames UIKit exposes. A continuous drag from a message to Reply checks that the held fill spans
the action’s measured width and height and that release opens the quote bar. The delayed variant withholds
the native menu appearance from the observer for 1.5 seconds after cancellation and repeats the same gesture.
The selected Reply action's trace recorded a 1.505 s handoff on iOS 17.5 and a 1.514 s handoff on iOS 26.5.
Its 250 pt native width painted at 252 pt on both.
`MenuPressObserverTests` exercises two paths through the same cell. A tap can hit padding beside the identified
label, and a continuous drag can land directly over the label. Both must paint the full cell content view.
`TabBarPressObserverTests` checks layer opacity and path growth when a tap ends before the first display callback,
waits for restoration, and checks that successive presses retain a separate paint view on each item.
It also holds a native tab through an appearance change and checks the settled layer against the raised color
for each appearance.
`BackupOffUITests` holds both native alert actions, compares their painted bounds with their resting targets,
and taps outside the alert before cancelling. On iPhone 15 with iOS 17.5, each 270 × 44 pt action painted
272 × 46 pt while held. On iPhone 17 Pro with iOS 26.5, each 288 × 48 pt action painted 290 × 50 pt.
Both returned to their measured resting bounds on release.

`LinkedDevicesUITests` measures a partial row offset during an active swipe, checks the trailing action in
both layout directions, and samples the rendered Unlink tint beyond all four edges during a hold. It also
presses inside the native confirmation action's padding and checks the shared paint against its measured
frame. On iPhone 15 with iOS 17.5, Unlink and Cancel each measured 377 × 57 pt and painted 379 × 59 pt.
On iPhone 17 Pro with iOS 26.5, Unlink measured 208 × 48 pt and painted 210 × 50 pt. Tapping outside
cancelled that confirmation and kept the device. Pressing Unlink in the reopened confirmation removed it.

The initial negative control kept the primary button's held paint at 240 × 44 pt. The test rejected those bounds
against the expected 242 × 46 pt. The worktree records that result in `.build/press-red-17-case-verdicts.json`.

The Reply regression used a 60 × 44 pt label inside a 220 × 44 pt action cell. Before the fix, dragging over
the label selected the correct action but painted only 60 pt of its width. The app-hosted test checks the 220 pt
paint target, and the simulator test measures the system’s Reply row before dragging onto it.
