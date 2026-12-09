import Foundation
import MsgrCameraFeature
import MsgrStoriesFeature
import SwiftUI

/// MSGR-31.10-IOS: the camera's two entries besides the chat list — a conversation's composer Camera button and the
/// Stories tab's New photo story. Both open the SAME camera through the one entry factory
/// (`CameraWiring.makeSession(destination:)`) and present it with the chat list's `CameraSheet`, so capture, edit and
/// privacy (the sensitive `.camera` / `.cameraReview` screens, the capture store and its sweep) are shared; only the
/// destination differs. These entries wire no QR chip action, so they read no QR code and draw no chip
/// (`detectsQR: false`) — never a chip whose control does nothing.
@MainActor
enum CameraEntry {
    /// A conversation's camera: its review has no Send to sheet and Send posts to `conversationID` only. `seams` nil
    /// is this launch's send seams.
    static func conversation(
        _ conversationID: String,
        arguments: [String] = ProcessInfo.processInfo.arguments,
        seams: CameraSendSeams? = nil
    ) -> CameraSession {
        CameraWiring.makeSession(
            arguments: arguments, detectsQR: false, destination: .conversation(id: conversationID), seams: seams
        )
    }

    /// The Stories tab's camera: My story preselected; `onPicker` replaces the photo picker button (it hands over to
    /// the story composer's own picker).
    static func stories(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        seams: CameraSendSeams? = nil,
        onPicker: @escaping @MainActor () -> Void
    ) -> CameraSession {
        CameraWiring.makeSession(
            arguments: arguments, detectsQR: false, destination: .stories, pickerOverride: onPicker, seams: seams
        )
    }
}

/// Presents an entry's camera session full screen (a sheet on macOS, as the chat list does). Closing it — Close, a
/// swipe down, Discard or Send — sets the session to nil, which lands back on the screen that opened it; `onDismiss`
/// runs once the cover has finished leaving.
struct CameraEntryCover: ViewModifier {
    @Binding var session: CameraSession?
    var onDismiss: @MainActor () -> Void = {}

    func body(content: Content) -> some View {
        #if os(iOS)
            content.fullScreenCover(item: $session, onDismiss: onDismiss) { open in
                sheet(open)
            }
        #else
            content.sheet(item: $session, onDismiss: onDismiss) { open in
                sheet(open)
            }
        #endif
    }

    private func sheet(_ open: CameraSession) -> some View {
        CameraSheet(
            session: open, actions: nil, onOpenConversation: { _ in session = nil }, onDismiss: { session = nil }
        )
    }
}

/// Source-compatible shell export; the implementation lives in MsgrStoriesFeature. MSGR-31.10-IOS: built by the tab bar
/// with `opensCamera`, New photo story opens the camera (My story preselected, back here after Send); its photo picker
/// button closes the camera and opens the story composer on Photo, so the composer's own picker stays reachable. The
/// public `init` keeps the composer.
public struct StoriesView: View {
    private let model: StoriesModel?
    private let opensCamera: Bool
    @State private var camera: CameraSession?
    @State private var composerAfterCamera = false

    public init(model: StoriesModel? = nil) {
        self.model = model
        opensCamera = false
    }

    init(model: StoriesModel?, opensCamera: Bool) {
        self.model = model
        self.opensCamera = opensCamera
    }

    public var body: some View {
        MsgrStoriesFeature.StoriesView(model: model, onPhotoStory: opensCamera ? openCamera : nil)
            .modifier(CameraEntryCover(session: $camera, onDismiss: openComposerAfterCamera))
    }

    private func openCamera() {
        guard camera == nil else { return }
        camera = CameraEntry.stories {
            composerAfterCamera = true
            camera = nil
        }
    }

    /// Opens the composer once the camera's cover has finished leaving (a cover presented while another leaves is
    /// dropped).
    private func openComposerAfterCamera() {
        guard composerAfterCamera else { return }
        composerAfterCamera = false
        model?.openComposer(on: .photo)
    }
}
