# Call runtime packaging

The standalone iOS app crashed before showing its first screen because MsgrCalls
required `@rpath/WebRTC.framework/WebRTC`, but WebRTC existed only beside the app
in the build products. The app bundle itself did not contain it. The simulator
test suites had passed without detecting this standalone launch failure.

The application now directly depends on the pinned WebRTC package product.
Xcode copies the binary package's selected XCFramework slice into the app and
signs the embedded simulator framework. MsgrCalls remains the only source target
that imports WebRTC; the host SwiftPM graph remains independent of WebRTC.

Do not force `embed: true` on this package dependency. With XcodeGen 2.46.0 that
also generated a manual copy of a product called `WebRTC`, without `.framework`,
and the build failed after Xcode had already copied the actual framework.
Change canonical `project.yml`, then regenerate; do not edit the generated project.

## Required product checks

`check_call_frameworks.py` reads the actual product's Info.plist, architectures,
Mach-O required loads and runpaths. It checks the known chain from the app to
MsgrCalls and WebRTC, including Xcode's optional app-local `.debug.dylib` intermediary.
Weak loads and dylib identity commands cannot satisfy a required edge. Each app
architecture must exist in the embedded images. Resolved files must remain inside
the app bundle; a build-products directory or escaping symlink cannot satisfy it.
Unsupported or ambiguous runtime shapes fail explicitly.

This is a bounded check of the call-runtime chain, not validation of every dynamic
library, code signature, deployment target, real call, or App Store submission.

The check runs on the exact product selected by each build:

- `make uitest`, and therefore `make gate`: the specified DerivedData simulator app.
- CI's `app-build` job: its explicit `build/SimulatorDerivedData` app after `build-for-testing` (no simulator boot).
- TestFlight: the archived app before export and upload.

To check a built product directly:

```sh
python3 .github/testflight/check_call_frameworks.py PATH/TO/Msgr.app
python3 -m unittest discover -s .github/testflight -p 'test_*.py'
```

The recovery controls included the original missing-framework bundle (failure),
a fresh corrected simulator build (pass), a copied app with only WebRTC removed
(failure), and the actual product of an unsigned Release archive (pass). The
corrected simulator app was also launched without XCTest and remained alive
while its fixture chat and conversation were inspected through native accessibility.
The unsigned archive proves packaging; it does not prove distribution signing.

See Apple's [framework packaging guidance](https://developer.apple.com/library/archive/technotes/tn2435/_index.html)
and the [XcodeGen dependency specification](https://github.com/yonaskolb/XcodeGen/blob/master/Docs/ProjectSpec.md#dependency).
