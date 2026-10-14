#!/bin/sh
# Asserts the generated (source, not built) Info.plist keeps App Transport Security strict, an https://
# MSGR_BASE_URL, the two keys the TestFlight upload needs, the Face ID usage string App lock needs, the camera
# usage string the safety-number scanner needs, and the Contacts usage string Find contacts needs.
#
#   sh scripts/check_info_plist.sh [plist] [resolved MSGR_BASE_URL]
#
# Fails (exit 1) when the plist has NSAllowsArbitraryLoads (any variant) or NSExceptionDomains anywhere, or when
# MSGR_BASE_URL is missing or does not begin with https://, or when UISupportedInterfaceOrientations is absent
# or CFBundleVersion is not $(CURRENT_PROJECT_VERSION) (both break the TestFlight upload), or when
# NSFaceIDUsageDescription is missing or empty (App lock would never offer Face ID), or when
# NSCameraUsageDescription is missing or empty (scanning a safety number would terminate the app), or when
# NSContactsUsageDescription is missing or empty (Find contacts would terminate the app). A `$(SETTING)`
# MSGR_BASE_URL is resolved through `xcodebuild -showBuildSettings` on Msgr.xcodeproj unless the second argument
# supplies the resolved value.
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
        url=$(xcodebuild -project Msgr.xcodeproj -target Msgr -showBuildSettings 2>/dev/null |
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
version=$(plutil -extract CFBundleVersion raw -o - "$plist" 2>/dev/null) || fail "$plist has no CFBundleVersion"
[ "$version" = '$(CURRENT_PROJECT_VERSION)' ] ||
    fail "CFBundleVersion must be \$(CURRENT_PROJECT_VERSION) so each TestFlight build number rises (got '$version')"

# MSGR-11.17-IOS: App lock's LAContext evaluation offers Face ID only when the bundle states why it uses it.
faceid=$(plutil -extract NSFaceIDUsageDescription raw -o - "$plist" 2>/dev/null) ||
    fail "$plist has no NSFaceIDUsageDescription; App lock would never offer Face ID (passcode only)"
[ -n "$faceid" ] || fail "NSFaceIDUsageDescription is empty; App lock would never offer Face ID (passcode only)"

# MSGR-2.7-IOS: Verify safety number's Scan code opens the camera; iOS terminates an app that does so without a
# usage string.
camera=$(plutil -extract NSCameraUsageDescription raw -o - "$plist" 2>/dev/null) ||
    fail "$plist has no NSCameraUsageDescription; scanning a safety number would terminate the app"
[ -n "$camera" ] || fail "NSCameraUsageDescription is empty; scanning a safety number would terminate the app"

# MSGR-2.9-IOS: Find contacts reads the address book; iOS terminates an app that does so without a usage string.
contacts=$(plutil -extract NSContactsUsageDescription raw -o - "$plist" 2>/dev/null) ||
    fail "$plist has no NSContactsUsageDescription; Find contacts would terminate the app"
[ -n "$contacts" ] || fail "NSContactsUsageDescription is empty; Find contacts would terminate the app"

echo "plist-check: ok (no ATS exceptions, MSGR_BASE_URL=$url, orientations set, build number from the build setting," \
    "Face ID, camera and Contacts usage strings set)"
