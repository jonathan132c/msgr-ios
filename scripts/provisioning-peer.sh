#!/usr/bin/env bash
# MSGR-7.3-IOS desktop-link mock: plays the NEW device of the device-linking contract (docs/provisioning.md) against a
# local msgr-server, so the phone's Link new device can be exercised by hand (docs/manual-tests.md,
# "MSGR-7.3-IOS — link via the desktop-link mock"). It is a test tool on the developer's Mac, never part of the app.
#
#   MSGR_SERVER=http://127.0.0.1:8080 DEVICE_NAME="Desktop mock" bash scripts/provisioning-peer.sh
#
# 1. opens the provisioning socket (WS /v1/provisioning/address) and reads its first frame, {"address": "…"};
# 2. prints msgr://link?address=…&key=… and the same text as a QR code in the terminal (scan it with the phone);
# 3. decrypts the envelope the phone relays (X25519 + HKDF-SHA256 "msgr-provisioning" + AES-256-GCM) and prints the
#    link code and aci — never the identity key pair, only its length;
# 4. calls PUT /v1/devices/link with the link code, so the phone's poll of GET /devices sees the new device and shows
#    "Linked: <DEVICE_NAME>".
#
# The mock uses CryptoKit's X25519 directly (the libsignal public key is 0x05 followed by these 32 bytes); the app
# itself seals with LibSignalClient + CryptoKit (MsgrProtocol's ProvisioningEnvelope). Needs a Mac with Swift 5.9+.
set -euo pipefail

export MSGR_SERVER="${MSGR_SERVER:-http://127.0.0.1:8080}"
export DEVICE_NAME="${DEVICE_NAME:-Desktop mock}"

exec swift - <<'SWIFT'
import CoreImage
import CryptoKit
import Foundation

let environment = ProcessInfo.processInfo.environment
guard let server = environment["MSGR_SERVER"].flatMap(URL.init(string:)) else {
    fatalError("MSGR_SERVER is not a URL")
}
let deviceName = environment["DEVICE_NAME"] ?? "Desktop mock"

func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

/// The QR code of `text`, drawn with half-block characters (two modules per character row), dark on light.
func printQR(_ text: String) {
    guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return print("(no QR generator)") }
    filter.setValue(Data(text.utf8), forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")
    guard let image = filter.outputImage,
          let cgImage = CIContext().createCGImage(image, from: image.extent)
    else { return print("(QR generation failed)") }
    let width = cgImage.width
    let height = cgImage.height
    var pixels = [UInt8](repeating: 0, count: width * height)
    guard let context = CGContext(
        data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
    ) else { return print("(QR rendering failed)") }
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
    func dark(_ x: Int, _ y: Int) -> Bool {
        x >= 0 && y >= 0 && x < width && y < height && pixels[y * width + x] < 128
    }
    let quiet = 2
    var y = -quiet
    while y < height + quiet {
        var line = ""
        for x in -quiet ..< width + quiet {
            switch (dark(x, y), dark(x, y + 1)) {
            case (false, false): line += "\u{2588}"
            case (false, true): line += "\u{2580}"
            case (true, false): line += "\u{2584}"
            case (true, true): line += " "
            }
        }
        print(line)
        y += 2
    }
}

struct Envelope: Decodable {
    let ephemeralPublicKey: String
    let nonce: String
    let ciphertext: String
}

struct Plaintext: Decodable {
    let v: Int
    let aci: String
    let identityKeyPair: String
    let linkCode: String
}

let privateKey = Curve25519.KeyAgreement.PrivateKey()
let publicKey = Data([0x05]) + privateKey.publicKey.rawRepresentation

var components = URLComponents(url: server.appending(path: "v1/provisioning/address"), resolvingAgainstBaseURL: false)
components?.scheme = server.scheme == "https" ? "wss" : "ws"
guard let socketURL = components?.url else { fatalError("cannot form the provisioning socket URL") }
let socket = URLSession.shared.webSocketTask(with: socketURL)
socket.resume()

func frame() async throws -> Data {
    switch try await socket.receive() {
    case let .string(text): Data(text.utf8)
    case let .data(data): data
    @unknown default: Data()
    }
}

let addressFrame = try await frame()
guard let address = (try JSONSerialization.jsonObject(with: addressFrame) as? [String: Any])?["address"] as? String else {
    fatalError("the first frame carried no address")
}
let link = "msgr://link?address=\(address)&key=\(base64URL(publicKey))"
print("Scan this with the phone (Settings > Privacy > Linked devices > Link new device):\n")
printQR(link)
print("\n\(link)\n\nWaiting for the phone's envelope…")

let envelope = try JSONDecoder().decode(Envelope.self, from: try await frame())
guard let ephemeral = Data(base64Encoded: envelope.ephemeralPublicKey), ephemeral.count == 33, ephemeral.first == 0x05,
      let nonce = Data(base64Encoded: envelope.nonce), nonce.count == 12,
      let sealed = Data(base64Encoded: envelope.ciphertext), sealed.count >= 16
else { fatalError("the envelope does not have the contract's shape") }
let theirs = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: ephemeral.dropFirst())
let key = try privateKey.sharedSecretFromKeyAgreement(with: theirs).hkdfDerivedSymmetricKey(
    using: SHA256.self, salt: Data(), sharedInfo: Data("msgr-provisioning".utf8), outputByteCount: 32
)
let box = try AES.GCM.SealedBox(
    nonce: AES.GCM.Nonce(data: nonce), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16)
)
let plaintext = try JSONDecoder().decode(Plaintext.self, from: try AES.GCM.open(box, using: key))
let identityLength = Data(base64Encoded: plaintext.identityKeyPair)?.count ?? 0
print("Decrypted: linkCode=\(plaintext.linkCode) aci=\(plaintext.aci) (identity key pair: \(identityLength) bytes)")

var request = URLRequest(url: server.appending(path: "v1/devices/link"))
request.httpMethod = "PUT"
request.setValue("application/json", forHTTPHeaderField: "Content-Type")
let password = base64URL(Data((0 ..< 24).map { _ in UInt8.random(in: 0 ... 255) }))
request.httpBody = try JSONSerialization.data(withJSONObject: [
    "linkCode": plaintext.linkCode,
    "registrationId": Int.random(in: 1 ... 16383),
    "device": ["name": deviceName, "password": password],
])
let (body, response) = try await URLSession.shared.data(for: request)
let status = (response as? HTTPURLResponse)?.statusCode ?? 0
print("PUT /v1/devices/link -> \(status) \(String(bytes: body, encoding: .utf8) ?? "")")
SWIFT
