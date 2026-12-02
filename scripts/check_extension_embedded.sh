#!/bin/sh
# MSGR-4.21-IOS: asserts a BUILT Msgr.app embeds the Notification Service Extension — an embedding check, not mere target
# presence: the .appex under PlugIns/, its executable, and its point identifier in the built plist. MSGR-28.4-IOS: the
# same for the share extension (PlugIns/ShareExtension.appex, point com.apple.share-services).
#
#   sh scripts/check_extension_embedded.sh <path/to/Msgr.app>
#
# `make gate` runs it on the simulator build (`make extension-check`); the TestFlight workflow runs it on the archived
# app (Products/Applications/Msgr.app).
set -eu

app=${1:?usage: check_extension_embedded.sh <path/to/Msgr.app>}
fail() {
    echo "extension-check: FAIL: $*" >&2
    exit 1
}

[ -d "$app" ] || fail "$app not found"

# check_appex <name> <point identifier> <what it is>: prints the executable's name once the appex checks out.
check_appex() {
    appex="$app/PlugIns/$1.appex"
    [ -d "$appex" ] || fail "$app does not embed PlugIns/$1.appex"
    executable=$(plutil -extract CFBundleExecutable raw -o - "$appex/Info.plist" 2>/dev/null) ||
        fail "$appex has no built Info.plist with CFBundleExecutable"
    [ -f "$appex/$executable" ] || fail "$appex has no executable '$executable'"
    point=$(plutil -extract NSExtension.NSExtensionPointIdentifier raw -o - "$appex/Info.plist" 2>/dev/null) ||
        fail "$appex/Info.plist has no NSExtensionPointIdentifier"
    [ "$point" = "$2" ] || fail "$appex is not a $3 ('$point')"
    echo "$executable"
}

nse=$(check_appex NotificationService com.apple.usernotifications.service "notification service extension")
share=$(check_appex ShareExtension com.apple.share-services "share extension")
echo "extension-check: ok ($app/PlugIns/NotificationService.appex embedded, executable $nse;" \
    "$app/PlugIns/ShareExtension.appex embedded, executable $share)"
