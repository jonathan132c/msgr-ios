import Foundation
import MsgrAPI
import MsgrProtocol
import MsgrRegistration
import MsgrStorage

/// The live provisioning socket (MSGR-32.2-IOS): `WS /v1/provisioning/address` on the unauthenticated client.
struct LiveProvisioningConnector: ProvisioningConnecting {
    let client: MsgrClient
    let connector: any WebSocketConnecting

    func connect() async throws(ProvisioningSocketFailure) -> any ProvisioningChannel {
        try await ProvisioningSocket.open(client: client, connector: connector)
    }
}

/// The live exchange (MSGR-32.2-IOS): MsgrRegistration's `DeviceLinkExchange` over the validated envelope, adopting
/// the phone's profile key into the shared database's `local_profile` (the store `prepareProfiles` and the linker read
/// it from) before the credential commit, and restoring the key it replaced if that commit fails (a failed restore
/// throws, so the exchange reports `.couldNotRollBack` instead of a clean refusal).
struct LiveDeviceLinkExchange: DeviceLinkExchanging {
    let exchange: DeviceLinkExchange
    let database: LaunchDatabase

    func link(_ provisioning: ValidatedProvisioning) async throws(DeviceLinkExchangeFailure) -> DeviceCredential {
        let account = LinkedAccount(
            aci: provisioning.aci,
            identityKeyPair: provisioning.identityKeyPair,
            linkCode: provisioning.linkCode,
            profileKey: provisioning.profileKey
        )
        let launchDatabase = database
        return try await exchange.link(
            account,
            saveProfileKey: { key in try ProfileStore(database: launchDatabase.database()).adoptLinkedProfileKey(key) },
            restoreProfileKey: { previous in
                try ProfileStore(database: launchDatabase.database()).restoreLinkedProfileKey(previous)
            }
        )
    }
}

@MainActor
extension AppEnvironment {
    /// The iPad's link flow (MSGR-32.2-IOS): the provisioning socket and `PUT /devices/link` on the unauthenticated
    /// client, a fresh in-memory `NewDeviceProvisioner`, the registration's own `CredentialStore` and device name.
    /// `onLinked` is the shell's ONE registration install. A DEBUG UI-test launch gets the scripted, network-free stub
    /// (`UITestDeviceLink`), never `MSGR_BASE_URL`.
    func makeDeviceLink(onLinked: @escaping @MainActor (DeviceCredential) -> Void) -> DeviceLinkModel {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return UITestDeviceLink.makeModel(onLinked: onLinked)
            }
        #endif
        let client = registrationClient
        return DeviceLinkModel(
            connector: LiveProvisioningConnector(client: client, connector: URLSessionWebSocketConnector()),
            provisioner: NewDeviceProvisioner(),
            exchange: LiveDeviceLinkExchange(
                exchange: DeviceLinkExchange(
                    client: client, credentialStore: credentialStore, deviceName: Self.deviceName
                ),
                database: database
            ),
            // MSGR-32.14-IOS: the link session's key and socket outlive the envelope for the phone's history decision.
            historyHandoff: { AppEnvironment.historyHandoffs.put($0) },
            onLinked: onLinked
        )
    }
}
