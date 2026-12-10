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
/// with `opensCamera`, New photo story offers the camera and the Photo composer. The camera's Photos control opens
/// that same composer after dismissing the camera cover.
public struct StoriesView: View {
    private let model: StoriesModel?
    private let opensCamera: Bool
    @State private var camera: CameraSession?
    @State private var composerAfterCamera = false
    @State private var cameraMediaSends = CameraMediaSends()

    public init(model: StoriesModel? = nil) {
        self.model = model
        opensCamera = false
    }

    init(model: StoriesModel?, opensCamera: Bool) {
        self.model = model
        self.opensCamera = opensCamera
    }

    public var body: some View {
        MsgrStoriesFeature.StoriesView(
            model: model,
            onPhotoStory: opensCamera ? openCamera : nil,
            onPhotoLibrary: opensCamera ? openPhotoComposer : nil
        )
        .overlay(alignment: .bottom) { CameraMediaSendStatus(sends: cameraMediaSends) }
        .modifier(CameraEntryCover(session: $camera, onDismiss: openComposerAfterCamera))
    }

    private func openCamera() {
        guard camera == nil else { return }
        let seams = CameraWiring.sendSeams(mediaSendUpdate: cameraMediaSends.observer())
        camera = CameraEntry.stories(seams: seams) {
            composerAfterCamera = true
            camera = nil
        }
    }

    /// Opens the composer once the camera's cover has finished leaving (a cover presented while another leaves is
    /// dropped).
    private func openComposerAfterCamera() {
        guard composerAfterCamera else { return }
        composerAfterCamera = false
        openPhotoComposer()
    }

    private func openPhotoComposer() {
        model?.openComposer(on: .photo)
    }
}

/// The camera sheet (MSGR-31.2-IOS): Close, a swipe down and Back-then-Close all end in `onDismiss`; however the sheet
/// goes away, its disappearance closes the model too, which deletes any capture not handed to a send
/// (`CameraModel.handOffReview`, MSGR-31.14-IOS) and stops the session.
///
/// MSGR-31.12-IOS: a msgr chip's tap opens its screen over the camera (`CameraQRActions.destination`); a `.text`
/// chip's Copy only copies. MSGR-11.218-IOS: `CameraQROpener` answers the tap; while it is answering, the chip (and
/// the "Add …?" sheet's Add) shows it is working and a second tap starts nothing. MSGR-31.10-IOS: the conversation and
/// Stories entries present it too (`CameraEntryCover`); the session's `pickerOverride` reaches the photo picker button.
struct CameraSheet: View {
    let session: CameraSession
    let actions: CameraQRActions?
    let onOpenConversation: @MainActor (String) -> Void
    let onDismiss: @MainActor () -> Void
    @State private var opener = CameraQROpener()

    var body: some View {
        CameraScreenView(
            model: session.model,
            preview: session.preview,
            onClose: onDismiss,
            onOpenSettings: CameraWiring.openSettings,
            onQRChip: { opener.open($0, with: actions) },
            onQRCopy: { actions?.copy($0) },
            qrOpening: opener.isOpening,
            pickerOverride: session.pickerOverride,
            photoLibraryOnly: session.photoLibraryOnly,
            review: session.review
        )
        #if DEBUG
        .overlay(alignment: .topLeading) {
            if let directory = session.storeProbeDirectory {
                UITestCameraStoreProbe(directory: directory)
            }
        }
        #endif
        .sheet(item: $opener.destination) { destination in
            CameraQRDestinationView(
                destination: destination,
                isOpening: opener.isOpening,
                onDone: { opener.destination = nil },
                onConfirmContact: { opener.confirmContact($0, with: actions) },
                onOpenConversation: onOpenConversation
            )
        }
    }
}
