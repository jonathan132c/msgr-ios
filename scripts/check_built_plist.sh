#!/bin/sh
# MSGR-32.1-IOS: asserts the BUILT Msgr.app's Info.plist — the bundle that installs — runs on iPhone and iPad.
#
#   sh scripts/check_built_plist.sh <Msgr.app/Info.plist>
#
# Fails (exit 1) when the plist is missing (build first: `make uitest-build`), when UIDeviceFamily is not exactly
# [1, 2] (iPhone and iPad; TARGETED_DEVICE_FAMILY is a build setting xcodegen never writes into the source plist, so
# only the built product carries it), or when check_plist_orientations.sh refuses its orientations.
set -eu

plist=${1:?usage: check_built_plist.sh <Msgr.app/Info.plist>}
fail() {
    echo "built-plist-check: FAIL: $*" >&2
    exit 1
}

[ -f "$plist" ] || fail "$plist not found (build the app first: make uitest-build)"

family=$(plutil -extract UIDeviceFamily xml1 -o - "$plist" 2>/dev/null |
    sed -n 's:.*<integer>\(.*\)</integer>.*:\1:p' | tr '\n' ' ' || true)
[ "$family" = "1 2 " ] || fail "UIDeviceFamily must be exactly [1, 2] (iPhone and iPad); got [${family% }]"

sh "$(dirname "$0")/check_plist_orientations.sh" "$plist"
echo "built-plist-check: ok ($plist: UIDeviceFamily [1, 2])"
