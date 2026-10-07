import Foundation

/// The credential one registered device presents on every device-auth route: HTTP Basic with username
/// `<aci>.<deviceId>` and the device password minted at registration (wire contract, P0).
///
/// It is a value in memory only — persisting it is the Keychain's job (ThisDeviceOnly), never this type's.
/// `description` is redacted so an accidental `print` or string interpolation cannot leak the password or
/// the aci into a log line.
public struct DeviceCredential: Equatable, Hashable, Sendable {
    /// The account identifier (a UUID string) the server assigned at registration.
    public let aci: String
    /// The device number on the account; 1 is the primary device.
    public let deviceId: Int
    /// The device password minted at registration.
    public let password: String

    public init(aci: String, deviceId: Int, password: String) {
        self.aci = aci
        self.deviceId = deviceId
        self.password = password
    }

    /// The `Authorization` header value: `Basic base64("<aci>.<deviceId>:<password>")`.
    public var authorizationHeaderValue: String {
        let userPass = "\(aci).\(deviceId):\(password)"
        return "Basic " + Data(userPass.utf8).base64EncodedString()
    }
}

extension DeviceCredential: CustomStringConvertible, CustomDebugStringConvertible {
    public var description: String {
        "DeviceCredential(<redacted>)"
    }

    public var debugDescription: String {
        description
    }
}
