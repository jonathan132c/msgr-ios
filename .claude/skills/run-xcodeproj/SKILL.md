---
name: run-xcodeproj
description: Use when regenerating the Xcode project (Msgr.xcodeproj) and App/Info.plist from project.yml with xcodegen.
disable-model-invocation: true
---

!`command -v xcodegen || echo 'xcodegen not installed'`

Regenerate the app project from its manifest:

```sh
make xcodeproj
```

This overwrites Msgr.xcodeproj and App/Info.plist. Both are generated and gitignored: never commit them and never hand-edit them; change project.yml instead and rerun this.

After running, confirm `git status --short` shows no Msgr.xcodeproj or App/Info.plist entries. If it does, .gitignore has drifted; report it to build-gate-specialist.

---

Generated output is never committed or hand-edited; edit project.yml.
