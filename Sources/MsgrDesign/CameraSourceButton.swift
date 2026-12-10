import SwiftUI

/// The shared camera menu shown by the Chats and Stories headers.
public struct CameraSourceButton<Trigger: View>: View {
    private let onCamera: @MainActor () -> Void
    private let onPhotos: (@MainActor () -> Void)?
    private let trigger: Trigger

    public init(
        onCamera: @escaping @MainActor () -> Void,
        onPhotos: (@MainActor () -> Void)?,
        @ViewBuilder trigger: () -> Trigger
    ) {
        self.onCamera = onCamera
        self.onPhotos = onPhotos
        self.trigger = trigger()
    }

    public var body: some View {
        if let onPhotos {
            MsgrPressMenu(paintsLabel: false) {
                Button(action: onCamera) { Label("Camera", systemImage: "camera") }
                    .accessibilityIdentifier("media-source-camera")
                Button(action: onPhotos) { Label("Photos", systemImage: "photo.on.rectangle") }
                    .accessibilityIdentifier("media-source-photos")
            } label: {
                trigger
            }
            .menuOrder(.fixed)
        } else {
            Button(action: onCamera) { trigger }
                .buttonStyle(MsgrPressStyle(paintsLabel: false))
        }
    }
}
