/// The screens that show message plaintext, keys or recovery material and must therefore block screenshots and screen
/// recording (CLAUDE.md security posture). A screen registers by applying MsgrDesign's `.msgrSensitiveScreen(_:)`,
/// which also wraps it in the secure container (MSGR-4.8-IOS) while Block screenshots is on. Adding a case is a
/// security review; removing one weakens the posture and is never a code-review call.
public enum SensitiveScreen: String, CaseIterable, Sendable {
    /// A 1:1 conversation (MSGR-4.6-IOS): message bodies, quotes and the composer.
    case conversation
    /// The chat list (MSGR-4.5-IOS, registered by MSGR-11.13-IOS): each row's preview is the latest decrypted body or
    /// the draft.
    case chatList
    /// The username QR code and link (MSGR-4.9-IOS).
    case usernameQR
    /// Linking a new device: the provisioning QR and the linking code (MSGR-7.3-IOS).
    case deviceLinking
    /// The secure-backup recovery key (MSGR-9.3-IOS).
    case recoveryKey
    /// A 1:1 call in progress (MSGR-8.3-IOS): the peer's name, the call state and its relay / direct status.
    case call
    /// The full-screen story viewer (MSGR-23.12-IOS): a contact's decrypted story text, photo or video and its caption.
    case storyViewer
    /// The story composer (MSGR-23.14-IOS, registered by MSGR-11.174-IOS): an unsent story's text, link, photo or video
    /// and caption, the same plaintext the viewer protects once it is posted.
    case storyComposer
    /// The full-screen camera (MSGR-31.2-IOS, design/msgr/Camera.dc.html): the live viewfinder of whatever is in
    /// front of the lens, before anything is sent.
    case camera
    /// The camera's review of a capture (MSGR-31.2-IOS's placeholder, replaced by MSGR-31.6-IOS): the unsent photo.
    case cameraReview
}
