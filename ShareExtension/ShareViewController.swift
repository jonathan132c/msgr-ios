import MsgrShareExtension

/// The share extension's principal class (MSGR-28.4-IOS; `NSExtensionPrincipalClass` in the generated Info.plist). A
/// thin shim, like NotificationServiceExtension/NotificationService.swift: every behaviour lives in
/// MsgrShareExtension's `ShareExtensionCore` (the picker, `ShareFlow` and the one `ShareOutbox`), which `swift test`
/// drives.
final class ShareViewController: ShareExtensionCore {}
