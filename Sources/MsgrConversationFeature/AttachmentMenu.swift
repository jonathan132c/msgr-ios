#if os(iOS)
    import MsgrCore
    import MsgrDesign
    import PhotosUI
    import SwiftUI
    import UIKit
    import UniformTypeIdentifiers

    /// Picks photos, camera captures and files for the attachment preview, or sends a selected video directly.
    /// Video and file drafts own protected temporary copies. Photo drafts stay in memory.
    struct AttachmentMenu<Label: View>: View {
        @Bindable var model: ConversationModel
        @ViewBuilder let label: () -> Label

        @State private var showsLibrary = false
        @State private var showsVideos = false
        @State private var videoItem: PhotosPickerItem?
        @State private var showsCamera = false
        @State private var showsFiles = false
        @State private var libraryItem: PhotosPickerItem?

        var body: some View {
            MsgrPressMenu(paintsLabel: false) {
                Button("Photo Library", systemImage: "photo.on.rectangle") { showsLibrary = true }
                    .accessibilityIdentifier("msgr-menu-library")
                Button(ConversationPresenter.sendVideoTitle, systemImage: "video") { showsVideos = true }
                    .accessibilityIdentifier("msgr-menu-video")
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button("Camera", systemImage: "camera") { showsCamera = true }
                        .accessibilityIdentifier("msgr-menu-camera")
                }
                Button("File", systemImage: "doc", action: chooseFile)
                    .accessibilityIdentifier("msgr-menu-file")
            } label: {
                label()
            }
            .photosPicker(
                isPresented: $showsVideos,
                selection: $videoItem,
                matching: .videos,
                preferredItemEncoding: .current
            )
            .task(id: videoItem) {
                guard let item = videoItem else { return }
                model.attachmentActivity.isPreparingVideo = true
                model.attachmentNotice = nil
                await pickVideo(item)
                if videoItem == item {
                    model.attachmentActivity.isPreparingVideo = false
                    videoItem = nil
                }
            }
            .photosPicker(isPresented: $showsLibrary, selection: $libraryItem, matching: .images)
            .task(id: libraryItem) {
                guard let item = libraryItem else { return }
                model.attachmentActivity.isPreparingPhoto = true
                await pickLibrary(item)
                if libraryItem == item {
                    model.attachmentActivity.isPreparingPhoto = false
                    libraryItem = nil
                }
            }
            .fullScreenCover(isPresented: $showsCamera) {
                CameraPicker { image in
                    showsCamera = false
                    guard let data = image?.jpegData(compressionQuality: 1) else { return }
                    model.pickAttachment(
                        AttachmentDraft(
                            content: .data(data),
                            contentType: "image/jpeg",
                            fileName: nil,
                            byteCount: Int64(data.count)
                        )
                    )
                }
                .ignoresSafeArea()
            }
            .fileImporter(isPresented: $showsFiles, allowedContentTypes: [.item]) { result in
                guard case let .success(url) = result else { return }
                pickFile(url)
            }
        }

        /// Presents the file importer — or, in a DEBUG UI-test launch that installed one, picks
        /// `AttachmentMenuUITestPick.file` directly.
        private func chooseFile() {
            #if DEBUG
                if let fixture = AttachmentMenuUITestPick.file {
                    model.pickAttachment(fixture)
                    return
                }
            #endif
            showsFiles = true
        }

        private func pickVideo(_ item: PhotosPickerItem) async {
            do {
                guard let picked = try await item.loadTransferable(type: PickedConversationVideo.self) else {
                    if !Task.isCancelled {
                        model.attachmentNotice = ConversationPresenter.videoLoadFailedText
                    }
                    return
                }
                guard !Task.isCancelled, item == videoItem else {
                    picked.draft.discardOwnedFile()
                    return
                }
                model.sendPickedVideo(picked.draft)
            } catch {
                guard !Task.isCancelled, item == videoItem else { return }
                model.attachmentNotice = error as? AttachmentSendRefusal == .tooLarge
                    ? ConversationPresenter.tooLargeText : ConversationPresenter.videoLoadFailedText
            }
        }

        private func pickLibrary(_ item: PhotosPickerItem) async {
            model.attachmentNotice = nil
            let data = try? await item.loadTransferable(type: Data.self)
            guard !Task.isCancelled else { return }
            guard let data else {
                model.attachmentNotice = ConversationPresenter.imageLoadFailedText
                return
            }
            // MSGR-5.15-IOS: an animated GIF is offered as image/gif when Photos has it, so it is sent as a GIF (the
            // send path also recognises a GIF by its bytes, whatever the declared type).
            let type = item.supportedContentTypes.first { $0.conforms(to: .gif) }
                ?? item.supportedContentTypes.first { $0.conforms(to: .image) }
            model.pickAttachment(
                AttachmentDraft(
                    content: .data(data),
                    contentType: type?.preferredMIMEType ?? "image/jpeg",
                    fileName: nil,
                    byteCount: Int64(data.count)
                )
            )
        }

        private func pickFile(_ url: URL) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            let type = UTType(filenameExtension: url.pathExtension)
            let contentType = type?.preferredMIMEType ?? "application/octet-stream"
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap(\.self).map(Int64.init) ?? 0
            guard AttachmentLimits.fits(plaintextCount: size), let copy = Self.privateCopy(of: url) else {
                // Too large (or unreadable): the draft carries the size, and sending it shows the refusal.
                model.pickAttachment(
                    AttachmentDraft(
                        content: .file(url),
                        contentType: contentType,
                        fileName: url.lastPathComponent,
                        byteCount: max(size, AttachmentLimits.maxCiphertextBytes + 1)
                    )
                )
                return
            }
            model.pickAttachment(
                AttachmentDraft(
                    content: .file(copy),
                    contentType: contentType,
                    fileName: url.lastPathComponent,
                    byteCount: size,
                    ownsFile: true
                )
            )
        }

        /// A copy of `url` in `tmp/msgr-outgoing/` (created with `.complete` protection), or nil.
        private static func privateCopy(of url: URL) -> URL? {
            let directory = AttachmentScratch.directory(AttachmentScratch.outgoingName)
            do {
                try FileManager.default.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: [.protectionKey: FileProtectionType.complete]
                )
                let copy = directory.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: false)
                try FileManager.default.copyItem(at: url, to: copy)
                return copy
            } catch {
                return nil
            }
        }
    }

    /// The camera, as a `UIImagePickerController`: hands back the shot (nil when cancelled).
    private struct CameraPicker: UIViewControllerRepresentable {
        let onFinish: (UIImage?) -> Void

        func makeCoordinator() -> Coordinator {
            Coordinator(onFinish: onFinish)
        }

        func makeUIViewController(context: Context) -> UIImagePickerController {
            let picker = UIImagePickerController()
            picker.sourceType = .camera
            picker.delegate = context.coordinator
            return picker
        }

        func updateUIViewController(_: UIImagePickerController, context _: Context) {}

        final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
            let onFinish: (UIImage?) -> Void

            init(onFinish: @escaping (UIImage?) -> Void) {
                self.onFinish = onFinish
            }

            func imagePickerController(
                _: UIImagePickerController,
                didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
            ) {
                onFinish(info[.originalImage] as? UIImage)
            }

            func imagePickerControllerDidCancel(_: UIImagePickerController) {
                onFinish(nil)
            }
        }
    }
#endif
