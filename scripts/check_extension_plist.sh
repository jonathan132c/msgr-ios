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
#
# MSGR-28.4-IOS: the share extension's generated plist and entitlements likewise (4th / 5th argument): point
# com.apple.share-services, a principal class naming the ShareViewController shim, an NSExtensionActivationRule that is
# a dictionary accepting text, web links and images (never the TRUEPREDICATE string App Review rejects), the app's
# version keys, no ATS exception, the App Group, ONLY the shared keychain group (never the app's own).
# MSGR-28.1-IOS: and NSExtensionAttributes.IntentsSupported listing INSendMessageIntent (direct-share suggestions).
#
#   sh scripts/check_extension_plist.sh [nse plist] [nse entitlements] [app entitlements] [share plist] [share entitlements]
set -eu

plist=${1:-NotificationServiceExtension/Info.plist}
extension_entitlements=${2:-NotificationServiceExtension/NotificationService.entitlements}
app_entitlements=${3:-App/Msgr.entitlements}
share_plist=${4:-ShareExtension/Info.plist}
share_entitlements=${5:-ShareExtension/ShareExtension.entitlements}
fail() {
    echo "extension-plist-check: FAIL: $*" >&2
    exit 1
}

for file in "$plist" "$extension_entitlements" "$app_entitlements" "$share_plist" "$share_entitlements"; do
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

for file in "$extension_entitlements" "$app_entitlements" "$share_entitlements"; do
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

# MSGR-28.4-IOS: the share extension.
share_xml=$(plutil -convert xml1 -o - "$share_plist") || fail "$share_plist is not a readable plist"
case $share_xml in
*"<key>NSAllowsArbitraryLoads"* | *"<key>NSExceptionDomains</key>"*) fail "$share_plist weakens ATS" ;;
esac
share_point=$(plutil -extract NSExtension.NSExtensionPointIdentifier raw -o - "$share_plist" 2>/dev/null) ||
    fail "$share_plist has no NSExtension.NSExtensionPointIdentifier"
[ "$share_point" = com.apple.share-services ] ||
    fail "the share extension's NSExtensionPointIdentifier must be com.apple.share-services (got '$share_point')"
share_principal=$(plutil -extract NSExtension.NSExtensionPrincipalClass raw -o - "$share_plist" 2>/dev/null) ||
    fail "$share_plist has no NSExtension.NSExtensionPrincipalClass"
case $share_principal in
*.ShareViewController) ;;
*) fail "the share extension's NSExtensionPrincipalClass must name the ShareViewController shim (got '$share_principal')" ;;
esac
rule=NSExtension.NSExtensionAttributes.NSExtensionActivationRule
rule_type=$(plutil -type "$rule" "$share_plist" 2>/dev/null) || fail "$share_plist has no $rule"
[ "$rule_type" = dictionary ] || fail "$rule must be a dictionary of supported types, never a predicate string"
for key in NSExtensionActivationSupportsText NSExtensionActivationSupportsWebURLWithMaxCount \
    NSExtensionActivationSupportsImageWithMaxCount; do
    plutil -extract "$rule.$key" raw -o - "$share_plist" >/dev/null 2>&1 || fail "$rule has no $key"
done
# MSGR-28.1-IOS: the share extension declares the messaging intent, so iOS routes a tapped direct-share suggestion
# (a donated INSendMessageIntent's conversation) to it.
intents=NSExtension.NSExtensionAttributes.IntentsSupported
intents_xml=$(plutil -extract "$intents" xml1 -o - "$share_plist" 2>/dev/null) || fail "$share_plist has no $intents"
case $intents_xml in
*"<string>INSendMessageIntent</string>"*) ;;
*) fail "$intents must list INSendMessageIntent (direct-share suggestions)" ;;
esac
share_version=$(plutil -extract CFBundleVersion raw -o - "$share_plist" 2>/dev/null) ||
    fail "$share_plist has no CFBundleVersion"
[ "$share_version" = '$(CURRENT_PROJECT_VERSION)' ] ||
    fail "the share extension's CFBundleVersion must be \$(CURRENT_PROJECT_VERSION) (got '$share_version')"
share_short=$(plutil -extract CFBundleShortVersionString raw -o - "$share_plist" 2>/dev/null) ||
    fail "$share_plist has no CFBundleShortVersionString"
[ "$share_short" = '$(MARKETING_VERSION)' ] ||
    fail "the share extension's CFBundleShortVersionString must be \$(MARKETING_VERSION) (got '$share_short')"
share_groups=$(plutil -extract keychain-access-groups xml1 -o - "$share_entitlements") ||
    fail "$share_entitlements has no keychain-access-groups"
case $share_groups in
*"com.jonathanecole.msgr</string>"*) fail "$share_entitlements must not name the app's own keychain group" ;;
esac

echo "extension-plist-check: ok (usernotifications.service and share-services extensions, versions from the build" \
    "settings, App Group and shared keychain group on all three targets, the app's own keychain group app-only)"
