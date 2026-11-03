#!/bin/sh
# MSGR-4.21-IOS: asserts a BUILT Msgr.app embeds the Notification Service Extension — an embedding check, not mere target
# presence: the .appex under PlugIns/, its executable, and its point identifier in the built plist.
#
#   sh scripts/check_extension_embedded.sh <path/to/Msgr.app>
#
# `make gate` runs it on the simulator build (`make extension-check`); the TestFlight workflow runs it on the archived
# app (Products/Applications/Msgr.app).
set -eu

app=${1:?usage: check_extension_embedded.sh <path/to/Msgr.app>}
appex="$app/PlugIns/NotificationService.appex"
fail() {
    echo "extension-check: FAIL: $*" >&2
    exit 1
}

[ -d "$app" ] || fail "$app not found"
[ -d "$appex" ] || fail "$app does not embed PlugIns/NotificationService.appex"
executable=$(plutil -extract CFBundleExecutable raw -o - "$appex/Info.plist" 2>/dev/null) ||
    fail "$appex has no built Info.plist with CFBundleExecutable"
[ -f "$appex/$executable" ] || fail "$appex has no executable '$executable'"
point=$(plutil -extract NSExtension.NSExtensionPointIdentifier raw -o - "$appex/Info.plist" 2>/dev/null) ||
    fail "$appex/Info.plist has no NSExtensionPointIdentifier"
[ "$point" = com.apple.usernotifications.service ] || fail "$appex is not a notification service extension ('$point')"
echo "extension-check: ok ($appex embedded, executable $executable)"
