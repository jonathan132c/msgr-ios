#!/bin/sh
# Asserts the generated (source, not built) Info.plist keeps App Transport Security strict, an https://
# MSGR_BASE_URL, TestFlight upload keys, and Face ID, camera, microphone and Contacts usage strings.
#
#   sh scripts/check_info_plist.sh [plist] [resolved MSGR_BASE_URL]
#
# Fails (exit 1) when the plist has NSAllowsArbitraryLoads (any variant) or NSExceptionDomains anywhere, or when
# MSGR_BASE_URL is missing or does not begin with https://, or when UISupportedInterfaceOrientations is absent
# or CFBundleVersion is not $(CURRENT_PROJECT_VERSION) (both break the TestFlight upload), or when the iPhone list is not
# portrait only / the ~ipad list lacks an orientation / UIRequiresFullScreen is set (MSGR-32.1-IOS,
# check_plist_orientations.sh; UIDeviceFamily exists only on the built product: check_built_plist.sh), or when
# Face ID, camera, microphone or Contacts usage strings are missing or empty (first use would fail), or when
# UIBackgroundModes lacks remote-notification or voip (MSGR-8.5-IOS: the push would never wake the app), or lacks
# processing / BGTaskSchedulerPermittedIdentifiers lacks app.msgr.backup (MSGR-9.7-IOS: the daily backup never runs).
# A `$(SETTING)` MSGR_BASE_URL is resolved through xcodebuild unless the second argument supplies it.
set -eu

plist=${1:-App/Info.plist}
fail() {
    echo "plist-check: FAIL: $*" >&2
    exit 1
}

[ -f "$plist" ] || fail "$plist not found (run make xcodeproj)"
xml=$(plutil -convert xml1 -o - "$plist") || fail "$plist is not a readable plist"

case $xml in
*"<key>NSAllowsArbitraryLoads"*) fail "$plist contains NSAllowsArbitraryLoads; ATS must stay strict" ;;
esac
case $xml in
*"<key>NSExceptionDomains</key>"*) fail "$plist contains NSExceptionDomains; ATS must stay strict" ;;
esac

url=$(plutil -extract MSGR_BASE_URL raw -o - "$plist" 2>/dev/null) || fail "$plist has no MSGR_BASE_URL key"
case $url in
'$('*')')
    setting=${url#'$('}
    setting=${setting%')'}
    if [ $# -ge 2 ]; then
        url=$2
    else
        url=$(xcodebuild -workspace xcode/Msgr.xcworkspace -scheme Msgr -showBuildSettings 2>/dev/null |
            sed -n "s/^ *$setting = //p" | head -n 1)
    fi
    ;;
esac
case $url in
https://?*) ;;
*) fail "MSGR_BASE_URL must begin with https:// (resolved to '$url')" ;;
esac

# What the nightly TestFlight upload needs from this plist: App Store Connect rejects a bundle with no
# orientations, and a literal build number makes every upload after the first a duplicate.
plutil -extract UISupportedInterfaceOrientations.0 raw -o - "$plist" >/dev/null 2>&1 ||
    fail "$plist has no UISupportedInterfaceOrientations; TestFlight upload validation rejects the bundle"
# MSGR-32.1-IOS: iPhone portrait only, all four iPad orientations, no UIRequiresFullScreen.
sh "$(dirname "$0")/check_plist_orientations.sh" "$plist"
version=$(plutil -extract CFBundleVersion raw -o - "$plist" 2>/dev/null) || fail "$plist has no CFBundleVersion"
[ "$version" = '$(CURRENT_PROJECT_VERSION)' ] ||
    fail "CFBundleVersion must be \$(CURRENT_PROJECT_VERSION) so each TestFlight build number rises (got '$version')"

# MSGR-11.17-IOS: App lock's LAContext evaluation offers Face ID only when the bundle states why it uses it.
faceid=$(plutil -extract NSFaceIDUsageDescription raw -o - "$plist" 2>/dev/null) ||
    fail "$plist has no NSFaceIDUsageDescription; App lock would never offer Face ID (passcode only)"
[ -n "$faceid" ] || fail "NSFaceIDUsageDescription is empty; App lock would never offer Face ID (passcode only)"

# MSGR-2.7-IOS: Verify safety number's Scan code and MSGR-5.5-IOS: Add attachment's Camera open the camera, and Record
# voice message the microphone; iOS terminates an app that does so without a usage string.
for key in NSCameraUsageDescription NSMicrophoneUsageDescription; do
    usage=$(plutil -extract "$key" raw -o - "$plist" 2>/dev/null) || fail "$plist has no $key; the app would crash on first use"
    [ -n "$usage" ] || fail "$key is empty; the app would crash on first use"
done

# MSGR-2.9-IOS: Find contacts reads the address book; iOS terminates an app that does so without a usage string.
contacts=$(plutil -extract NSContactsUsageDescription raw -o - "$plist" 2>/dev/null) ||
    fail "$plist has no NSContactsUsageDescription; Find contacts would terminate the app"
[ -n "$contacts" ] || fail "NSContactsUsageDescription is empty; Find contacts would terminate the app"

# MSGR-4.7-IOS: a content-available push wakes the app only with remote-notification; MSGR-8.5-IOS: a PushKit VoIP push
# wakes it (to report the call to CallKit) only with voip.
modes=$(plutil -extract UIBackgroundModes xml1 -o - "$plist" 2>/dev/null) || fail "$plist has no UIBackgroundModes"
for mode in remote-notification voip; do
    case $modes in
    *"<string>$mode</string>"*) ;;
    *) fail "UIBackgroundModes lacks $mode; that push would never wake the app" ;;
    esac
done

# MSGR-9.7-IOS: BGTaskScheduler runs the daily secure backup (a BGProcessingTask) only with the processing mode, and
# registers its launch handler only for an identifier listed in BGTaskSchedulerPermittedIdentifiers.
case $modes in
*"<string>processing</string>"*) ;;
*) fail "UIBackgroundModes lacks processing; the daily secure backup (app.msgr.backup) would never run" ;;
esac
permitted=$(plutil -extract BGTaskSchedulerPermittedIdentifiers xml1 -o - "$plist" 2>/dev/null) ||
    fail "$plist has no BGTaskSchedulerPermittedIdentifiers; registering app.msgr.backup would fail"
case $permitted in
*"<string>app.msgr.backup</string>"*) ;;
*) fail "BGTaskSchedulerPermittedIdentifiers lacks app.msgr.backup; registering the backup task would fail" ;;
esac

echo "plist-check: ok (no ATS exceptions, MSGR_BASE_URL=$url, orientations set, build number from the build setting," \
    "Face ID, camera, microphone and Contacts usage strings set, remote-notification, voip and processing background" \
    "modes, app.msgr.backup permitted)"
