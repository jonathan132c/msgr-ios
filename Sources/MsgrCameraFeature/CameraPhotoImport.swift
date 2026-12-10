import Foundation
import ImageIO

enum CameraPhotoImport {
    case idle
    case loading
    case failed
}

enum CameraReviewIdentity: Hashable {
    case picked(UUID)
    case capture(URL)
}

extension CameraModel {
    /// A picked photo keeps one review identity from the start of transfer until the page closes.
    var reviewIdentity: CameraReviewIdentity? {
        if let photoImportID {
            return .picked(photoImportID)
        }
        return review.map { .capture($0.fileURL) }
    }

    /// Prepares Send to before the selected provider starts loading.
    func preparePhotoImport() -> UUID? {
        guard isOpen, reviewIdentity == nil, !isCapturing, !isWriting, recordingPhase == .idle else { return nil }
        clearCaptureFailure()
        let id = UUID()
        photoImportID = id
        photoImport = .loading
        clearQRChip()
        return id
    }

    /// The review starts the provider read after replacing the picker.
    func loadPhotoImport(id: UUID, load: @escaping @Sendable () async throws -> Data?) {
        guard photoImportID == id, photoImport == .loading, photoImportTask == nil else { return }
        photoImportTask = Task { [weak self] in
            let data = try? await load()
            guard let self, photoImportID == id, !Task.isCancelled else { return }
            await finishPhotoImport(data, id: id)
        }
    }

    func cancelPhotoImport() {
        photoImportTask?.cancel()
        photoImportTask = nil
        photoImportID = nil
        photoImportPreview = nil
        photoImport = .idle
    }

    private func finishPhotoImport(_ data: Data?, id: UUID) async {
        if let data, let image = await CameraReviewImage.decodeOffMain(data) {
            guard photoImportID == id, !Task.isCancelled else { return }
            photoImportPreview = image
            let prepared = await Task.detached(priority: .userInitiated) { Self.removingPhotoGPS(data) }.value
            guard photoImportID == id, !Task.isCancelled else { return }
            try? await toReview(prepared, pickedPhoto: true)
        }
        guard photoImportID == id, !Task.isCancelled else { return }
        if review == nil {
            photoImportPreview = nil
        }
        photoImport = review == nil ? .failed : .idle
        photoImportTask = nil
    }

    /// Removes standard GPS tags without re-encoding the pixels. Formats ImageIO can't rewrite stay in the
    /// protected store in their original form. The upload encoder still removes metadata from the outgoing image.
    private nonisolated static func removingPhotoGPS(_ data: Data) -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyGPSDictionary] != nil
        else { return data }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, type, CGImageSourceGetCount(source), nil)
        else { return data }
        let options: [CFString: Any] = [
            kCGImageDestinationMetadata: CGImageMetadataCreateMutable(),
            kCGImageDestinationMergeMetadata: true,
            kCGImageMetadataShouldExcludeGPS: true,
        ]
        guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, nil),
              let copy = CGImageSourceCreateWithData(output, nil),
              let copied = CGImageSourceCopyPropertiesAtIndex(copy, 0, nil) as? [CFString: Any],
              copied[kCGImagePropertyGPSDictionary] == nil,
              (copied[kCGImagePropertyOrientation] as? Int ?? 1) ==
              (properties[kCGImagePropertyOrientation] as? Int ?? 1)
        else { return data }
        return output as Data
    }
}

extension CameraPresenter {
    static let preparingPhoto = "Preparing photo"
    static let removingPhotoMetadata = "Removing meta data"
    static let photoPreviewFailed = "Couldn't show this photo. Go back to choose another."
}
