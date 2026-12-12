import Foundation
import MsgrAPI
import MsgrCore
import MsgrProtocol
import MsgrSecurity
import MsgrSettingsFeature
import MsgrStorage

/// Linking a new device (MSGR-7.3-IOS) over MsgrProtocol's `DeviceLinker`: the identity key pair is read from the
/// Keychain through the shared database's protocol store for this one call, sealed (with the account's profile key,
/// MSGR-2.9-IOS, when there is one) into the provisioning envelope and relayed. The Settings feature sees only the
/// parsed QR payload and a payload-free error; this shell never touches a key or a LibSignalClient type.
/// MSGR-7.6-IOS: a completed link's session goes into `sessions` (memory only) for the history decision.
struct LiveDeviceLinking: DeviceLinking {
    let database: LaunchDatabase
    let keychain: any KeychainStoring
    let client: MsgrClient
    var sessions: LinkSessionSlot?

    func link(_ payload: LinkingQRPayload) async throws(DeviceLinkError) {
        let store: MsgrSignalProtocolStore
        let profiles: ProfileStore
        do {
            let opened = try database.database()
            store = try MsgrSignalProtocolStore(database: opened, keychain: keychain)
            profiles = ProfileStore(database: opened)
        } catch {
            throw .failed
        }
        do throws(DeviceLinkFailure) {
            let session = try await DeviceLinker(client: client, store: store, profiles: profiles).link(payload)
            sessions?.store(session)
        } catch .deviceLimitReached {
            throw .limitReached
        } catch {
            throw .failed
        }
    }
}

extension AppEnvironment {
    #if DEBUG
        /// The DEBUG UI-test launch's one device service, shared by the Privacy row and the Linked devices screen so
        /// an unlink shows in both: the fixture's five devices, no server — or, with `-msgr-ui-test-history fixture`
        /// (MSGR-7.6-IOS), three devices and a link that adds a fourth.
        static let uiTestDevices = UITestHistoryTransfer.isActive()
            ? PrivacySettingsFixture.historyDeviceService()
            : PrivacySettingsFixture.DeviceService()
    #endif

    /// The Linked devices screen's model (MSGR-7.3-IOS) for the registered `credential`: `GET /devices` and
    /// `DELETE /devices/{id}` over an authenticated `MsgrClient`, linking through `LiveDeviceLinking`, and every count
    /// change reported to `privacy`'s Linked devices row. A DEBUG UI-test launch lists the fixture's five devices and
    /// never reaches a server.
    /// MSGR-32.15-IOS: the screen's scope comes from `SettingsRowBuilder.linkedDevicesSurface`, the one account-mode
    /// gate: the phone lists the account's devices, a linked device (an iPad) shows only its own status, found by the
    /// credential's device id. The DEBUG and live branches share it.
    @MainActor
    func makeLinkedDevices(
        credential: DeviceCredential,
        privacy: PrivacySettingsModel,
        thisDevice: (any ThisDeviceUnlinking)? = nil
    ) -> LinkedDevicesModel {
        let onCountChanged: @MainActor (Int) -> Void = { [weak privacy] count in
            privacy?.setLinkedDevices(count: count)
        }
        let scope: LinkedDevicesScope = switch SettingsRowBuilder.linkedDevicesSurface(
            in: privacy.accountMode,
            ownDeviceId: credential.deviceId
        ) {
        case .accountDevices: .account
        case let .thisDevice(id): .thisDevice(id: id)
        }
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return LinkedDevicesModel(
                    listing: Self.uiTestDevices,
                    linking: Self.uiTestDevices,
                    history: UITestHistoryTransfer.make(),
                    scope: scope,
                    onCountChanged: onCountChanged
                )
            }
        #endif
        let client = makeDeviceClient(credential: credential)
        let sessions = LinkSessionSlot()
        return LinkedDevicesModel(
            listing: ClientDeviceList(client: client),
            linking: LiveDeviceLinking(database: database, keychain: keychain, client: client, sessions: sessions),
            history: makeHistoryTransfer(client: client, sessions: sessions),
            scope: scope,
            thisDevice: thisDevice,
            onCountChanged: onCountChanged
        )
    }

    /// The history decision (MSGR-7.6-IOS) for links made through `sessions`.
    func makeHistoryTransfer(client: MsgrClient, sessions: LinkSessionSlot) -> LiveHistoryTransfer {
        LiveHistoryTransfer(
            database: database,
            client: client,
            attachments: attachmentStore,
            transport: attachmentTransport,
            sessions: sessions
        )
    }

    /// Where the Privacy screen's Linked devices row reads its count (MSGR-7.3-IOS); the fixture's in a DEBUG UI-test
    /// launch.
    func makeDeviceListing(credential: DeviceCredential) -> any DeviceListing {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return Self.uiTestDevices
            }
        #endif
        return ClientDeviceList(client: makeDeviceClient(credential: credential))
    }
}

/// MSGR-32.8-IOS: "Unlink this iPad" over the ONE `DeviceUnlink`: the coordinator owns the order — `DELETE
/// /v1/devices/{id}` first, then stop the services, the wipe and the link screen — so this seam can never erase before
/// the server was asked. The Settings feature sees only a payload-free success or `.failed`.
struct LiveThisDeviceUnlinking: ThisDeviceUnlinking {
    let unlink: DeviceUnlink

    func unlinkThisDevice() async throws(ThisDeviceUnlinkError) {
        let outcome = await unlink.confirmedUnlinkThisDevice()
        guard outcome != .notUnlinked, outcome != .notErased else { throw .failed }
    }
}
