#!/bin/sh
# MSGR-32.1-IOS: asserts an Info.plist's orientations for an iPhone + iPad app with full iPad multitasking.
#
#   sh scripts/check_plist_orientations.sh <plist>
#
# Fails (exit 1) unless UISupportedInterfaceOrientations is exactly [UIInterfaceOrientationPortrait] (iPhone stays
# portrait only), UISupportedInterfaceOrientations~ipad is exactly the four orientations (iPad multitasking requires
# them all), and UIRequiresFullScreen is absent or false (Split View / Slide Over stay available). Shared by
# check_info_plist.sh (the generated source plist) and check_built_plist.sh (the built Msgr.app's plist).
set -eu

plist=${1:?usage: check_plist_orientations.sh <plist>}
fail() {
    echo "plist-check: FAIL: $*" >&2
    exit 1
}

[ -f "$plist" ] || fail "$plist not found"

# The array's elements, one per line, from the plist's XML form (absent key: empty).
orientations() {
    plutil -extract "$1" xml1 -o - "$plist" 2>/dev/null |
        sed -n 's:.*<string>\(.*\)</string>.*:\1:p' || true
}

iphone=$(orientations UISupportedInterfaceOrientations)
[ "$iphone" = "UIInterfaceOrientationPortrait" ] ||
    fail "UISupportedInterfaceOrientations must be exactly [UIInterfaceOrientationPortrait] (iPhone is portrait" \
        "only); got [$(echo "$iphone" | tr '\n' ' ')]"

ipad=$(orientations 'UISupportedInterfaceOrientations~ipad' | sort)
expected=$(printf '%s\n' UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight \
    UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown)
[ "$ipad" = "$expected" ] ||
    fail "UISupportedInterfaceOrientations~ipad must list all four orientations (iPad multitasking); got" \
        "[$(echo "$ipad" | tr '\n' ' ')]"

fullscreen=$(plutil -extract UIRequiresFullScreen raw -o - "$plist" 2>/dev/null || true)
case $fullscreen in
'' | false | 0) ;;
*) fail "$plist sets UIRequiresFullScreen; iPad multitasking (Split View, Slide Over) must stay available" ;;
esac

echo "plist-check: ok ($plist: iPhone portrait only, all four iPad orientations, no UIRequiresFullScreen)"
