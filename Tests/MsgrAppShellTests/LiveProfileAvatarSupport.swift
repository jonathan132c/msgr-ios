import CoreGraphics
import Foundation
import ImageIO
import LibSignalClient
import MsgrAPI
@testable import MsgrAppShell
import MsgrProtocol
import MsgrSecurity
@testable import MsgrStorage
import Security
import SwiftUI
import UniformTypeIdentifiers

/// The configuration `scripts/profile-avatar-evidence.sh` hands `LiveProfileAvatarTwoClientTests` (MSGR-2.15-IOS):
/// a local msgr-server, the TLS object store's one certificate, its request log, two verified registration sessions
/// and where the screenshots go. Nothing in it is a secret that outlives the run.
struct LiveAvatarConfig: Decodable {
    let baseURL: String
    let certificateDER: String
    let objectLog: String
    let sessionA: String
    let sessionB: String
    let evidenceDir: String

    static func load(_ directory: String) throws -> LiveAvatarConfig {
        let url = URL(fileURLWithPath: directory).appendingPathComponent("config.json")
        return try JSONDecoder().decode(LiveAvatarConfig.self, from: Data(contentsOf: url))
    }
}

/// A URLSession that trusts exactly ONE certificate: the harness's self-signed object store, compared byte for byte.
/// Every other server-trust challenge gets the system's default handling, so the relay and anything else are untouched.
/// Test-only: the app's own sessions never pin anything.
final class PinnedCertificateDelegate: NSObject, URLSessionDelegate, Sendable {
    private let pinned: Data

    init(pinned: Data) {
        self.pinned = pinned
    }

    func urlSession(
        _: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
              SecCertificateCopyData(leaf) as Data == pinned
        else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    static func session(pinning der: Data) -> URLSession {
        URLSession(
            configuration: .ephemeral,
            delegate: PinnedCertificateDelegate(pinned: der),
            delegateQueue: nil
        )
    }
}

/// One registered client against the live relay, composed exactly like the app: the shell's `AppEnvironment` over an
/// encrypted database, with the ONE `ProfileHub` whose client reaches the object store through `session`.
struct LiveAvatarParty {
    let name: String
    let database: MsgrDatabase
    let credential: DeviceCredential
    let environment: AppEnvironment

    static func register(
        name: String,
        sessionId: String,
        baseURL: URL,
        session: URLSession,
        root: URL
    ) async throws -> LiveAvatarParty {
        let identity = IdentityKeyPair.generate()
        let registrationId = Int.random(in: 1 ... 16380)
        let keychain = InMemoryKeychain(seed: [
            KeychainItem.identityKeyPair.rawValue: identity.serialize(),
            KeychainItem.registrationId.rawValue: Data(String(registrationId).utf8),
        ])
        let directory = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try MsgrDatabase.open(
            at: directory.appendingPathComponent(MsgrDatabase.fileName),
            keychain: keychain
        )
        let launch = LaunchDatabase { () throws(MsgrStorageError) in database }
        let password = UUID().uuidString + UUID().uuidString
        let response = try await MsgrClient(baseURL: baseURL).register(RegistrationRequest(
            sessionId: sessionId,
            identityKey: identity.publicKey.serialize(),
            registrationId: registrationId,
            device: .init(name: "MSGR-2.15-IOS proof \(name)", password: password)
        ))
        let credential = DeviceCredential(aci: response.aci, deviceId: response.deviceId, password: password)
        try await PreKeyManager(
            store: MsgrSignalProtocolStore(database: database, keychain: keychain),
            client: MsgrClient(baseURL: baseURL, credential: credential)
        ).generateInitialBatch()
        let environment = AppEnvironment(
            baseURL: baseURL,
            keychain: keychain,
            database: launch,
            preferences: PrivacyPreferencesCache(database: launch),
            profiles: ProfileHub(database: launch, baseURL: baseURL, session: session),
            attachmentStore: EncryptedAttachmentStore(root: directory.appendingPathComponent("attachments")),
            attachmentTransport: URLSessionAttachmentTransport()
        )
        return LiveAvatarParty(name: name, database: database, credential: credential, environment: environment)
    }
}

/// One line of the harness object store's request log: method, object key, status, whether an `Authorization` header
/// was sent and whether the SigV4 presigned signature verified. It never carries bytes or URLs.
struct ObjectStoreRequest: Decodable, Equatable {
    let method: String
    let key: String
    let status: Int
    let authorization: Bool
    let signature: String

    static func read(_ path: String) throws -> [ObjectStoreRequest] {
        let text = try String(contentsOfFile: path, encoding: .utf8)
        return try text.split(separator: "\n").map {
            try JSONDecoder().decode(ObjectStoreRequest.self, from: Data($0.utf8))
        }
    }
}

/// Recognisable test pictures and the pixel checks that tell them apart on a rendered screen.
enum AvatarPicture {
    /// P1: pure green. P2: pure magenta. Neither is a msgr palette color, so a match is the picture, never chrome.
    static let p1 = RGB(red: 0, green: 255, blue: 0)
    static let p2 = RGB(red: 255, green: 0, blue: 255)

    struct RGB: Equatable {
        let red: UInt8
        let green: UInt8
        let blue: UInt8

        /// Within JPEG and resampling tolerance of this color.
        func matches(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> Bool {
            abs(Int(red) - Int(self.red)) < 60 && abs(Int(green) - Int(self.green)) < 60
                && abs(Int(blue) - Int(self.blue)) < 60
        }
    }

    /// A 96 x 96 JPEG of one solid `color`.
    static func jpeg(_ color: RGB) throws -> Data {
        let side = 96
        guard let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw CocoaError(.featureUnsupported) }
        context.setFillColor(
            red: CGFloat(color.red) / 255, green: CGFloat(color.green) / 255, blue: CGFloat(color.blue) / 255, alpha: 1
        )
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        guard let image = context.makeImage() else { throw CocoaError(.featureUnsupported) }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw CocoaError(.featureUnsupported) }
        let options = [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.featureUnsupported) }
        return data as Data
    }

    /// How many pixels of `image` are `color`.
    static func count(_ color: RGB, in image: CGImage) -> Int {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return 0 }
        var matches = 0
        for offset in stride(from: 0, to: pixels.count, by: 4) where pixels[offset + 3] > 200 {
            if color.matches(pixels[offset], pixels[offset + 1], pixels[offset + 2]) {
                matches += 1
            }
        }
        return matches
    }

    /// Renders `view` as the screen would draw it (SwiftUI's own renderer, 2x) and writes it to `url` as a PNG.
    @MainActor
    static func render(_ view: some View, width: CGFloat, to url: URL) throws -> CGImage {
        let renderer = ImageRenderer(content: view.frame(width: width))
        renderer.scale = 2
        guard let image = renderer.cgImage,
              let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return image
    }
}

/// Waits for `probe` to return a value, polling the observed model (never a fixed sleep before an assertion); fails
/// after `timeout` naming what never happened.
@MainActor
func eventually<T>(
    _ what: String,
    timeout: Duration = .seconds(30),
    _ probe: @MainActor () throws -> T?
) async throws -> T {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while clock.now < deadline {
        if let value = try probe() {
            return value
        }
        try await Task.sleep(for: .milliseconds(50))
    }
    throw LiveAvatarTimeout(what: what)
}

struct LiveAvatarTimeout: Error, CustomStringConvertible {
    let what: String

    var description: String {
        "timed out waiting for: \(what)"
    }
}
