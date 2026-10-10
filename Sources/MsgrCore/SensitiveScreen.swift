/// The screens that show message plaintext, keys or recovery material and must therefore block screenshots and screen
/// recording (CLAUDE.md security posture). A screen registers by applying MsgrDesign's `.msgrSensitiveScreen(_:)`;
/// MSGR-4.8-IOS's secure container reads this registry to do the actual blocking. Adding a case is a security review.
public enum SensitiveScreen: String, CaseIterable, Sendable {
    /// A 1:1 conversation (MSGR-4.6-IOS): message bodies, quotes and the composer.
    case conversation
}
