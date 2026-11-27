# TestFlight release versions

Every new upload uses marketing version `<epoch>.<workflow run>.<attempt>` and build
`<workflow run>.<attempt>`. For example, run 15 attempt 1 is `0.15.1 (15.1)`; rerunning it
archives `0.15.2 (15.2)`. The upload job computes its own current attempt even when
GitHub reuses a successful version-planning job during “Re-run failed jobs.” Each upload gets its own beta review train, so an older build
waiting for review does not block the next upload's submission. Apple still reviews new
versions before external testers can install them.

The epoch is the major component of `MARKETING_VERSION` in `project.yml`. Its other
components are the local development version; CI overrides both Xcode version settings.
The app reads its installed version from the bundle. CI verifies both archive metadata
and the application plist before uploading, and passes that exact version/build pair to
the external distribution lane. ExportOptions disables Apple's automatic renumbering.

Run numbers must be 1–9999 and attempts 1–99. Before recreating/resetting the TestFlight
workflow, changing its identity, or exhausting the run range, increment the project version's
major component (epoch). Never reuse an epoch with a reset run counter. This deliberately
fails closed rather than wrapping or silently colliding with an existing release.

To retry distribution of an uploaded build, dispatch TestFlight with **both** `app_version`
and `build_number`, copied from its successful upload. That path skips archive/upload and
keeps the tuple unchanged, including legacy integer builds such as `0.1.0 (14)`.
Leaving both inputs empty creates a new release. Supplying only one is an error before
signing. Rerunning the entire workflow instead creates a new version using the new attempt.

## Nightly job graph (MSGR-17.9-IOS)

The scheduled run (02:00 Pacific) and a dispatch with empty inputs run
`version` → `unit-tests`, `release-checks` and `archive-check` (all on the self-hosted Mac) and
`release-config` (ubuntu) → `upload` → `distribute`. `unit-tests` (`swift build` + `make test`, the unit suite and its
coverage floor) is the nightly's only test gate: no job runs UI tests (XCUITest) on any
simulator. `release-checks` runs the quality gate's non-UI security-posture legs (strict
SwiftLint + its self-test, SwiftFormat, format portability, the Info.plist and extension
plist checks). `release-config` runs the gate's release-config leg (`python3 -m unittest
discover -s .github/testflight -p 'test_*.py'` and `ruby .github/testflight/check.rb`), kept
here because `upload` no longer calls the gate. `upload` needs all three with no status
function in its condition, so a red unit-test, release-check or release-config night skips the upload (and with it `distribute`). On success the "Upload to TestFlight" step
logs `Uploaded build <build> (version <version>) to TestFlight` after the export completes.
`.github/testflight/test_schedule.py` and `test_version.py` pin this graph.

## Release notes (What to Test, MSGR-26.1-IOS)

`distribute` checks out the full history (`fetch-depth: 0`). Its "Derive release notes for this build" step then runs
`python3 .github/testflight/release_notes.py derive`, which writes `RELEASE_NOTES` to `$GITHUB_ENV`. `fastlane
external` passes that text to `upload_to_testflight(changelog:)` as the build's What to Test. The step needs
`actions: read`, and only `distribute` gets it, with `contents` kept at read. No job was added and no `needs` changed.

- **Previous build marker.** This is the most recent earlier run of this workflow whose `upload` job succeeded, in any
  attempt. It is never just run N-1: a red night uploads nothing, and a distribute-mode dispatch only redistributes.
  The tool looks back at most 500 runs.
- **Bullets.** The notes get one `- <subject>` line per first-parent commit in `<marker>..HEAD`, oldest first. On `main`
  each such commit is a squash-merged PR title. The header names the build and the marker commit.
- **Nothing changed.** If the range is empty, the notes say `No changes since the previously uploaded build (<sha>).`
  They are never left empty.
- **Cannot be derived.** If there is no previous upload, the Actions API cannot be read, or the marker commit is not in
  this build's history, the notes say `Release notes could not be derived: <reason>.`
- **TestFlight's 4000-character limit.** A longer list is cut at a whole bullet and ends with
  `... list truncated (N more changes)`.
- **Distribute mode.** A redistributed `<run>.<attempt>` build gets the changes of the run that uploaded it (that
  run's commit is the end of the range). A legacy integer build, or a build whose run did not upload, gets the
  could-not-derive line.
- **Fail loudly.** The lane refuses a missing or blank `RELEASE_NOTES` (`Missing RELEASE_NOTES`) and one over 4000
  characters. It never submits empty notes.
- **Known limitation.** Rerunning a whole workflow whose earlier attempt already uploaded lists the changes since the
  previous run that uploaded. It does not treat that earlier attempt as the previous build.

The step always prints the exact text it set to the `distribute` log, under `TestFlight What to Test notes for this
build:`. Checking a live run is a post-publication observation, done after a nightly or dispatched run: read that log
section, and compare it with the build's What to Test field in App Store Connect. `test_release_notes.py` and
`check.rb` pin everything up to the string handed to fastlane. The live steps for both acceptance criteria are in
docs/manual-tests.md ("MSGR-26.1-IOS — AC1" and "MSGR-26.1-IOS — AC2") and are pending until someone runs them.

Local release checks (also required in pull-request CI):

```sh
python3 -m unittest discover -s .github/testflight -p 'test_*.py'
ruby .github/testflight/check.rb
```

Apple documents the [one-build-per-version review limit and external testing process](https://developer.apple.com/help/app-store-connect/test-a-beta-version/invite-external-testers).
