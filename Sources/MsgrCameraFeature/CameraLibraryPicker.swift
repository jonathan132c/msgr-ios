#if os(iOS)
    import MsgrDesign
    import PhotosUI
    import SwiftUI
    import UniformTypeIdentifiers

    /// Hosts the private system grid in the camera's view hierarchy, so it can be replaced by Send to in one update.
    struct CameraLibraryScreen: View {
        let isPresented: Bool
        let onSelection: @MainActor (CameraLibraryPhoto?) -> Void

        var body: some View {
            VStack(spacing: 0) {
                if isPresented {
                    HStack {
                        Spacer()
                        Button { onSelection(nil) } label: {
                            Text("Cancel")
                                .font(CameraStyle.statusFont)
                                .foregroundStyle(CameraStyle.ink)
                                .frame(minWidth: CameraStyle.minHitTarget, minHeight: CameraStyle.minHitTarget)
                                .contentShape(Rectangle())
                        }
                        // Gate fix carried by MSGR-11.238-IOS: unstyled at the fork point, this Button
                        // failed `make press-style-check` (scripts/press_style_audit.py, MSGR-27.1-IOS);
                        // the shared press style is the only style that audit admits.
                        .buttonStyle(MsgrPressStyle(paintsLabel: false))
                        .buttonStyle(MsgrPressStyle())
                        .accessibilityIdentifier("camera-library-cancel")
                    }
                    .padding(.horizontal, CameraStyle.edgeInset)
                } else {
                    Color.clear.frame(height: CameraStyle.minHitTarget)
                }
                CameraLibraryPicker(isPresented: isPresented, onSelection: onSelection)
                    .ignoresSafeArea(edges: .bottom)
            }
            .background(CameraStyle.background.ignoresSafeArea())
            .accessibilityAction(.escape) { onSelection(nil) }
        }
    }

    /// Receives the selection handle separately from its data so Messenger can dismiss the picker
    /// and show Send to while Photos retrieves the image.
    struct CameraLibraryPicker: UIViewControllerRepresentable {
        let isPresented: Bool
        let onSelection: @MainActor (CameraLibraryPhoto?) -> Void

        func makeUIViewController(context: Context) -> PHPickerViewController {
            var configuration = PHPickerConfiguration()
            configuration.filter = .images
            configuration.selectionLimit = 1
            configuration.selection = .continuous
            configuration.disabledCapabilities = [.selectionActions]
            configuration.preferredAssetRepresentationMode = .current
            let picker = PHPickerViewController(configuration: configuration)
            picker.delegate = context.coordinator
            return picker
        }

        func updateUIViewController(_ picker: PHPickerViewController, context _: Context) {
            picker.view.accessibilityElementsHidden = !isPresented
        }

        func makeCoordinator() -> Coordinator {
            Coordinator(onSelection: onSelection)
        }

        final class Coordinator: NSObject, PHPickerViewControllerDelegate {
            private let onSelection: @MainActor (CameraLibraryPhoto?) -> Void

            init(onSelection: @escaping @MainActor (CameraLibraryPhoto?) -> Void) {
                self.onSelection = onSelection
            }

            func picker(_: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
                onSelection(results.first.map { CameraLibraryPhoto(provider: $0.itemProvider) })
            }
        }
    }

    /// Owns one selected provider and uses it only for a background read, after the picker dismisses.
    struct CameraLibraryPhoto: @unchecked Sendable {
        private let provider: NSItemProvider

        init(provider: NSItemProvider) {
            self.provider = provider
        }

        func loadImage() async throws -> Data? {
            let readTask = Task.detached(priority: .userInitiated) { try await readImage() }
            return try await withTaskCancellationHandler {
                try await readTask.value
            } onCancel: {
                readTask.cancel()
            }
        }

        private func readImage() async throws -> Data? {
            let transfer = AsyncThrowingStream<Data, Error> { continuation in
                let progress = provider
                    .loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
                        if let error {
                            continuation.finish(throwing: error)
                        } else {
                            if let data {
                                continuation.yield(data)
                            }
                            continuation.finish()
                        }
                    }
                continuation.onTermination = { state in
                    if case .cancelled = state {
                        progress.cancel()
                    }
                }
            }
            for try await data in transfer {
                return data
            }
            return nil
        }
    }
#endif
