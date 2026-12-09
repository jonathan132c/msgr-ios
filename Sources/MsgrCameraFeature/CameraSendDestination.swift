/// Where the camera was opened from, and so where its capture goes (MSGR-31.10-IOS). The chat list, a conversation and
/// the Stories tab all open the SAME camera (`CameraScreenView.sendReview(seams:destination:)`), so the three entries
/// share the capture, edit and privacy code; only the review's recipients differ.
///
/// - `chatList`: the full Send to sheet, nothing picked, back to the chat list (MSGR-31.14-IOS, unchanged).
/// - `conversation(id:)`: no Send to sheet — the options row and a "Send" button; Send posts to that one chat only
///   and the camera closes back onto it.
/// - `stories`: the full Send to sheet with My story preselected ("Send to 1"); after Send, back to the Stories tab.
///
/// Every consumer takes it explicitly (no default), so an entry can never silently fall back to the chat list's
/// behaviour.
public enum CameraSendDestination: Sendable, Equatable {
    case chatList
    case conversation(id: String)
    case stories

    /// Whether the review shows the Send to sheet (every destination but a conversation).
    public var showsSendToSheet: Bool {
        if case .conversation = self {
            return false
        }
        return true
    }
}
