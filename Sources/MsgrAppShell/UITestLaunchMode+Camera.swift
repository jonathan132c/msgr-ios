#if DEBUG
    import CoreGraphics
    import Foundation
    import ImageIO
    import MsgrCameraFeature
    import SwiftUI
    import UniformTypeIdentifiers

    /// DEBUG builds only (MSGR-31.2-IOS): `-msgr-ui-test-camera fixture|denied|lenses-wide-tele` replaces the camera's
    /// device with a scripted one, because the simulator has no camera (MSGR-31.12-IOS adds `qr-link|qr-username|
    /// qr-group|qr-group-expired|qr-safety|qr-url`: `fixture` plus one scripted QR code,
    /// UITestLaunchMode+CameraQR.swift). `fixture` grants access and offers the ultra-wide, wide and telephoto lenses;
    /// `lenses-wide-tele` offers only wide + telephoto (no `.5` pill); `denied`
    /// answers camera access as denied without any system prompt. A shutter tap returns `UITestCameraFixture.photo`
    /// (`photoWidth` × `photoHeight` pixels), so the review can be checked for exactly that image. Compiled out of
    /// Release; never touches a real camera or the photo library.
    struct UITestCameraFixture {
        static let argument = "-msgr-ui-test-camera"
        /// The fixture photo's size: odd on purpose, so the review's `width×height` value names this image.
        static let photoWidth = 30
        static let photoHeight = 40

        let capture: any CameraCapturing
        let authorization: any CameraAuthorizing
        let preview: CameraPreviewSurface?

        /// The fixture the launch arguments ask for, or nil (the live camera).
        static func requested(arguments: [String] = ProcessInfo.processInfo.arguments) -> UITestCameraFixture? {
            guard UITestLaunchMode.isActive(arguments: arguments),
                  let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1)
            else { return nil }
            let value = arguments[index + 1]
            if let qr = UITestCameraQRFixture(rawValue: value) {
                let frame = UITestCameraQRFrame.png(for: qr.code)
                return granted(lenses: [.ultraWide, .wide, .telephoto], qrFrame: frame)
            }
            switch value {
            case "fixture":
                return granted(lenses: [.ultraWide, .wide, .telephoto])
            case "lenses-wide-tele":
                return granted(lenses: [.wide, .telephoto])
            case "denied":
                return UITestCameraFixture(
                    capture: FixtureCameraCapture(backLenses: []),
                    authorization: FixtureCameraAuthorization(permission: .denied),
                    preview: nil
                )
            default:
                return nil
            }
        }

        /// MSGR-31.14-IOS: `-msgr-ui-test-camera-capture video` makes the fixture's shutter capture a clip, so the
        /// review shows its muted looping player and asks "Discard video?" (no live recording until MSGR-31.4-IOS).
        static let captureArgument = "-msgr-ui-test-camera-capture"

        static func captureKind(arguments: [String] = ProcessInfo.processInfo.arguments) -> CameraCaptureKind {
            guard let index = arguments.firstIndex(of: captureArgument), arguments.indices.contains(index + 1),
                  let kind = CameraCaptureKind(rawValue: arguments[index + 1])
            else { return .photo }
            return kind
        }

        private static func granted(lenses: [CameraLens], qrFrame: Data? = nil) -> UITestCameraFixture {
            UITestCameraFixture(
                capture: FixtureCameraCapture(backLenses: lenses, qrFrame: qrFrame),
                authorization: FixtureCameraAuthorization(permission: .authorized),
                // The fixture "preview" is the artboard's scene alone (the viewfinder draws it under any preview).
                preview: CameraPreviewSurface { AnyView(EmptyView()) }
            )
        }

        /// A `photoWidth` × `photoHeight` PNG, drawn here so no fixture file ships in the app.
        static let photo: Data = {
            let data = NSMutableData()
            guard let context = CGContext(
                data: nil, width: photoWidth, height: photoHeight, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return Data() }
            context.setFillColor(gray: 0.5, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: photoWidth, height: photoHeight))
            guard let image = context.makeImage(),
                  let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
            else { return Data() }
            CGImageDestinationAddImage(destination, image, nil)
            CGImageDestinationFinalize(destination)
            return data as Data
        }()
    }

    /// The scripted capture device: the lenses it was given, configure / zoom / focus accepted, every photo the fixture
    /// PNG. MSGR-31.12-IOS: with a `qrFrame` (a QR image, UITestCameraQRFrame) it is the fixture frame source — the
    /// image is decoded as soon as the camera asks for codes, each code read out of it is yielded, and the stream then
    /// stays open until the camera stops reading it.
    struct FixtureCameraCapture: CameraCapturing {
        let backLenses: [CameraLens]
        var qrFrame: Data?

        func qrCodes() -> AsyncStream<String> {
            let codes = qrFrame.map(UITestCameraQRFrame.codes(in:)) ?? []
            return AsyncStream { continuation in
                for code in codes {
                    continuation.yield(code)
                }
            }
        }

        func lenses(at position: CameraPosition) async -> [CameraLens] {
            position == .back ? backLenses : [.wide]
        }

        func configure(_: CameraConfiguration) async throws {}
        func setZoom(_: Double) async {}
        func focus(at _: CGPoint, locked _: Bool) async {}
        func isLowLight() async -> Bool {
            false
        }

        func capturePhoto(flash _: CameraFlash) async throws -> Data {
            UITestCameraFixture.photo
        }

        func stop() async {}
    }

    /// The scripted permission: answers `permission` and never shows the system prompt.
    struct FixtureCameraAuthorization: CameraAuthorizing {
        let permission: CameraPermission

        func status() -> CameraPermission {
            permission
        }

        func request() async -> Bool {
            permission == .authorized
        }
    }
#endif
