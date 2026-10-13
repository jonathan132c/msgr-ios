import Foundation
import MsgrAPI
import MsgrConversationFeature
import MsgrProtocol

/// The attachment parts of the composition root (MSGR-5.5-IOS): ONE encrypted attachment store, ONE object transport
/// and, on iOS, the live voice recorder.
extension AppEnvironment {
    /// `Application Support/attachments`, or a fresh temporary directory in a DEBUG UI-test launch.
    static func makeAttachmentStore() -> EncryptedAttachmentStore {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return EncryptedAttachmentStore(root: UITestLaunchMode.attachmentRoot)
            }
        #endif
        return EncryptedAttachmentStore()
    }

    /// The background session on iOS (uploads and downloads finish while the app is backgrounded); `.shared` elsewhere.
    static func makeAttachmentTransport() -> any AttachmentObjectTransport {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                // A UI-test launch never reaches the network; it needs no background session either.
                return URLSessionAttachmentTransport()
            }
        #endif
        #if os(iOS)
            return BackgroundAttachmentTransport.shared
        #else
            return URLSessionAttachmentTransport()
        #endif
    }

    static func makeRecorder() -> (any VoiceRecording)? {
        #if os(iOS)
            AudioVoiceRecorder()
        #else
            nil
        #endif
    }
}
