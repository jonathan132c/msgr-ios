import CoreGraphics
import CoreML
import Foundation
import ImageIO
import Vision

/// Why the on-device face detector could not run (MSGR-31.8-IOS). Payload-free: nothing of the image is carried.
public enum CameraFaceDetectionError: Error, Equatable, Sendable {
    /// ImageIO could not decode the capture as an image.
    case undecodable
    /// Vision could not run the request.
    case detectionFailed
}

/// Blur faces' detector (MSGR-31.8-IOS): Vision's `VNDetectFaceRectanglesRequest`, run on the device over the capture's
/// own bytes. The frame, the image and the result never leave the process: this file loads no URL, imports no
/// networking framework, logs nothing and writes no file (pinned by CameraFaceDetectorNetworkTests, which fails any
/// request made while detection runs and sweeps this file's source).
///
/// - The capture is decoded with its EXIF orientation applied and at most `maxPixel` on its long side (a face is found
///   at that size as well as at full resolution, and the work stays bounded).
/// - The request is pinned to the CPU compute device where Vision offers it: the result is deterministic, and it runs
///   in a VM, which has no Neural Engine.
/// - Each box is returned in unit coordinates of the UPRIGHT picture, origin top-left (Vision's own origin is the
///   bottom left), sorted left to right so an area's index is deterministic.
public enum CameraFaceDetector {
    /// The longest side the detector decodes the capture at.
    static let maxPixel = 1600

    /// `detect(in:)` off the main actor: the seam's production value (`CameraSendSeams.detectFaces`).
    public static let live: @Sendable (Data) async throws -> [CGRect] = { data in
        try await Task.detached(priority: .userInitiated) { try CameraFaceDetector.detect(in: data) }.value
    }

    /// The faces Vision finds in `data`, as unit rectangles of the upright picture (origin top-left), left to right.
    public static func detect(in data: Data) throws(CameraFaceDetectionError) -> [CGRect] {
        let image = try decode(data)
        let request = VNDetectFaceRectanglesRequest()
        pinToCPU(request)
        do {
            try VNImageRequestHandler(cgImage: image, orientation: .up, options: [:]).perform([request])
        } catch {
            throw .detectionFailed
        }
        let boxes = (request.results ?? []).map { face -> CGRect in
            let box = face.boundingBox
            return CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
        }
        return boxes.sorted { $0.minX < $1.minX }
    }

    /// `data` decoded with the EXIF orientation baked in, capped at `maxPixel`.
    private static func decode(_ data: Data) throws(CameraFaceDetectionError) -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { throw .undecodable }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), maxPixel),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw .undecodable
        }
        return image
    }

    /// Runs every stage of `request` on the CPU where Vision lists one for it.
    private static func pinToCPU(_ request: VNRequest) {
        guard let supported = try? request.supportedComputeStageDevices else { return }
        for (stage, devices) in supported {
            guard let cpu = devices.first(where: { device in
                if case .cpu = device {
                    true
                } else {
                    false
                }
            }) else { continue }
            request.setComputeDevice(cpu, for: stage)
        }
    }
}
