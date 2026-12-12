import Foundation
import MsgrAPI

/// MSGR-32.8-IOS: carries every device-auth client's `CredentialRejectionSignal` to the shell's ONE `DeviceUnlink`.
/// The clients are built before (and outlive) the view that owns the coordinator, so they hold this relay and the shell
/// attaches the coordinator to it; with none attached a rejection is dropped (a phone keeps its Re-register screen).
final class DeviceUnlinkRelay: @unchecked Sendable {
    private let lock = NSLock()
    private weak var target: DeviceUnlink?

    func attach(_ unlink: DeviceUnlink?) {
        lock.withLock { target = unlink }
    }

    /// The signal a device-auth `MsgrClient` is built with.
    var signal: CredentialRejectionSignal {
        CredentialRejectionSignal { [weak self] in self?.rejected() }
    }

    private func rejected() {
        guard let target = lock.withLock({ target }) else { return }
        Task { @MainActor in await target.credentialRejected() }
    }
}

extension DeviceUnlink {
    /// The probe's verdict from `GET /v1/devices` (msgr-desktop's `probe`): 401 = revoked; 200, or a 403 `NOT_PRIMARY`
    /// (every linked device gets one), = the credential still authenticates; anything else proves nothing.
    nonisolated static func verdict(_ error: MsgrAPIError?) -> Probe {
        switch error {
        case nil: .stillLinked
        case .unauthorized?: .revoked
        case let .http(status, _)? where status == 403: .stillLinked
        case .undecodableResponse?: .stillLinked
        default: .inconclusive
        }
    }

    /// What `DELETE /v1/devices/{id}` means for the unlink: 204, 401 and 404 leave nothing to revoke remotely.
    nonisolated static func remoteDelete(_ error: MsgrAPIError?) -> RemoteDelete {
        switch error {
        case nil: .gone
        case .unauthorized?: .gone
        case let .http(status, _)? where status == 404: .gone
        default: .failed
        }
    }
}

extension AppEnvironment {
    /// A client for a device-auth route that runs on every launch or connect (the delivery drain, the prekey lifecycle,
    /// linked devices, the profile): a 401 on it reaches `DeviceUnlink` through the relay.
    func makeDeviceClient(credential: DeviceCredential) -> MsgrClient {
        MsgrClient(baseURL: baseURL, credential: credential, credentialRejection: unlinkRelay.signal)
    }

    /// MSGR-32.8-IOS: whether an earlier wipe was interrupted (its marker is there), so the launch must finish it
    /// before it routes. A file-existence check only; never true in a UI-test launch.
    var hasPendingUnlinkWipe: Bool {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return false
            }
        #endif
        return DeviceWipe.live(keychain: keychain, preferences: preferences, profiles: profiles)?.isPending ?? false
    }

    /// MSGR-32.8-IOS: finishes a wipe an earlier run did not (the marker is there). The shell runs it off the main
    /// thread before the launch routes (`ShellView.resumeUnlinkWipe`), so an interrupted erase never leaves a
    /// half-wiped store behind a registered-looking launch. Never in a UI-test launch.
    func resumePendingUnlinkWipe() {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return
            }
        #endif
        DeviceWipe.live(keychain: keychain, preferences: preferences, profiles: profiles)?.resumeIfPending()
    }

    /// The coordinator for the registered `credential`, attached to the relay, or nil where there is no App Group
    /// container to erase (macOS `swift test`, an unentitled build) and in a DEBUG UI-test launch, which must never
    /// erase the real container.
    @MainActor
    func makeDeviceUnlink(credential: DeviceCredential, mode: AccountMode = .current) -> DeviceUnlink? {
        #if DEBUG
            if UITestLaunchMode.isActive() {
                return nil
            }
        #endif
        guard let wipe = DeviceWipe.live(keychain: keychain, preferences: preferences, profiles: profiles) else {
            return nil
        }
        // The probe and the DELETE run on a client WITHOUT the signal: a 401 answering them must not re-enter.
        let launchDatabase = database
        let unlink = DeviceUnlink(
            mode: mode,
            client: MsgrClient(baseURL: baseURL, credential: credential),
            deviceId: credential.deviceId,
            beginWipe: { wipe.begin() },
            wipe: {
                // Every consumer has stopped by now (`stopServices`): drop the open handle, then erase.
                launchDatabase.retire()
                return wipe.erase()
            }
        )
        unlinkRelay.attach(unlink)
        return unlink
    }
}

extension DeviceUnlink {
    /// The production coordinator over `client` (which must carry the device credential and NO rejection signal): the
    /// probe is `GET /v1/devices`, the confirmed unlink `DELETE /v1/devices/{deviceId}`.
    convenience init(
        mode: AccountMode,
        client: MsgrClient,
        deviceId: Int,
        beginWipe: @escaping @Sendable () -> Bool,
        wipe: @escaping @Sendable () -> DeviceWipe.Result
    ) {
        self.init(
            mode: mode,
            deviceId: deviceId,
            probe: {
                do throws(MsgrAPIError) {
                    _ = try await client.listDevices()
                    return DeviceUnlink.verdict(nil)
                } catch {
                    return DeviceUnlink.verdict(error)
                }
            },
            deleteThisDevice: {
                do throws(MsgrAPIError) {
                    try await client.unlinkDevice(id: deviceId)
                    return DeviceUnlink.remoteDelete(nil)
                } catch {
                    return DeviceUnlink.remoteDelete(error)
                }
            },
            beginWipe: beginWipe,
            wipe: wipe
        )
    }
}
