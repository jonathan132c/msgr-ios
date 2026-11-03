#!/bin/sh
# MSGR-4.21-IOS: asserts the generated (source, not built) Notification Service Extension plist and both targets'
# entitlements carry what the extension needs to run at all.
#
#   sh scripts/check_extension_plist.sh [extension plist] [extension entitlements] [app entitlements]
#
# Fails (exit 1) when the extension plist is missing NSExtensionPointIdentifier com.apple.usernotifications.service or
# an NSExtensionPrincipalClass naming NotificationService (iOS would never run it), when its CFBundleVersion /
# CFBundleShortVersionString are not the app's build settings (App Store Connect rejects an extension whose version
# differs from its app's), when it has no MSGR_BASE_URL or any ATS exception, or when either entitlements file lacks the
# App Group group.com.jonathanecole.msgr or the shared keychain access group com.jonathanecole.msgr.shared (the
# extension could not open the store or read the dbKey), when the app's first keychain group is not its own
# com.jonathanecole.msgr, or when the extension names that app-only group (it could read the secure-backup keys).
set -eu

plist=${1:-NotificationServiceExtension/Info.plist}
extension_entitlements=${2:-NotificationServiceExtension/NotificationService.entitlements}
app_entitlements=${3:-App/Msgr.entitlements}
fail() {
    echo "extension-plist-check: FAIL: $*" >&2
    exit 1
}

for file in "$plist" "$extension_entitlements" "$app_entitlements"; do
    [ -f "$file" ] || fail "$file not found (run make xcodeproj)"
done
xml=$(plutil -convert xml1 -o - "$plist") || fail "$plist is not a readable plist"
case $xml in
*"<key>NSAllowsArbitraryLoads"* | *"<key>NSExceptionDomains</key>"*) fail "$plist weakens ATS" ;;
esac

point=$(plutil -extract NSExtension.NSExtensionPointIdentifier raw -o - "$plist" 2>/dev/null) ||
    fail "$plist has no NSExtension.NSExtensionPointIdentifier"
[ "$point" = com.apple.usernotifications.service ] ||
    fail "NSExtensionPointIdentifier must be com.apple.usernotifications.service (got '$point')"
principal=$(plutil -extract NSExtension.NSExtensionPrincipalClass raw -o - "$plist" 2>/dev/null) ||
    fail "$plist has no NSExtension.NSExtensionPrincipalClass"
case $principal in
*.NotificationService) ;;
*) fail "NSExtensionPrincipalClass must name the NotificationService shim (got '$principal')" ;;
esac

version=$(plutil -extract CFBundleVersion raw -o - "$plist" 2>/dev/null) || fail "$plist has no CFBundleVersion"
[ "$version" = '$(CURRENT_PROJECT_VERSION)' ] || fail "CFBundleVersion must be \$(CURRENT_PROJECT_VERSION) (got '$version')"
short=$(plutil -extract CFBundleShortVersionString raw -o - "$plist" 2>/dev/null) ||
    fail "$plist has no CFBundleShortVersionString"
[ "$short" = '$(MARKETING_VERSION)' ] || fail "CFBundleShortVersionString must be \$(MARKETING_VERSION) (got '$short')"
plutil -extract MSGR_BASE_URL raw -o - "$plist" >/dev/null 2>&1 || fail "$plist has no MSGR_BASE_URL"

for file in "$extension_entitlements" "$app_entitlements"; do
    entitlements=$(plutil -convert xml1 -o - "$file") || fail "$file is not a readable plist"
    case $entitlements in
    *"<string>group.com.jonathanecole.msgr</string>"*) ;;
    *) fail "$file lacks the App Group group.com.jonathanecole.msgr" ;;
    esac
    case $entitlements in
    *"<key>keychain-access-groups</key>"*"com.jonathanecole.msgr.shared</string>"*) ;;
    *) fail "$file lacks the shared keychain access group" ;;
    esac
done

# The app's own keychain group (where the secure-backup keys live) comes FIRST in the app's list, so it stays the app's
# default group, and never appears in the extension's.
app_groups=$(plutil -extract keychain-access-groups xml1 -o - "$app_entitlements") ||
    fail "$app_entitlements has no keychain-access-groups"
first=$(printf '%s\n' "$app_groups" | sed -n 's:.*<string>\(.*\)</string>.*:\1:p' | head -n 1)
case $first in
*com.jonathanecole.msgr) ;;
*) fail "the app's first keychain access group must be its own com.jonathanecole.msgr (got '$first')" ;;
esac
extension_groups=$(plutil -extract keychain-access-groups xml1 -o - "$extension_entitlements") ||
    fail "$extension_entitlements has no keychain-access-groups"
case $extension_groups in
*"com.jonathanecole.msgr</string>"*) fail "$extension_entitlements must not name the app's own keychain group" ;;
esac

echo "extension-plist-check: ok (usernotifications.service extension, versions from the build settings," \
    "App Group and shared keychain group on both targets, the app's own keychain group app-only)"
