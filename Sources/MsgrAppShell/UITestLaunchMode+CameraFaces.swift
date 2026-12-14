#if DEBUG
    import CoreGraphics
    import Foundation

    /// DEBUG builds only (MSGR-31.8-IOS): `-msgr-ui-test-camera-faces two` replaces Blur faces' on-device detector
    /// with a scripted one that finds two faces, because the simulator's fixture photo is a 30 x 40 grey PNG with no
    /// face and no fixture file ships in the app. Vision itself is proven by the macOS XCTests over a real two-face
    /// photo and by the manual device pass (docs/manual-tests.md). Compiled out of Release; a launch without the
    /// argument (or not a UI-test launch) keeps `CameraFaceDetector.live`.
    enum UITestCameraFaces {
        static let argument = "-msgr-ui-test-camera-faces"

        /// The two scripted faces, as unit rectangles of the upright picture (origin top-left), left to right: far
        /// enough apart that their areas do not overlap.
        static let two: [CGRect] = [
            CGRect(x: 0.10, y: 0.20, width: 0.32, height: 0.26),
            CGRect(x: 0.56, y: 0.24, width: 0.32, height: 0.26),
        ]

        /// The scripted detector the launch arguments ask for, or nil (the production detector).
        static func requested(
            arguments: [String] = ProcessInfo.processInfo.arguments
        ) -> (@Sendable (Data) async throws -> [CGRect])? {
            guard UITestLaunchMode.isActive(arguments: arguments),
                  let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1),
                  arguments[index + 1] == "two"
            else { return nil }
            return { _ in two }
        }
    }
#endif
