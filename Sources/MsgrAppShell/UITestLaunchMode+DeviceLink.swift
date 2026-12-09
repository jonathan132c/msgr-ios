#if DEBUG
    import Foundation
    import MsgrAPI
    import MsgrProtocol
    import MsgrRegistration

    /// DEBUG builds only (MSGR-32.2-IOS): the link screen's scripted, in-process stub for every UI-test launch — no
    /// socket, no request, never `MSGR_BASE_URL`. Each connect hands out the next fixed address (A, then B, then A …),
    /// so Show a new code visibly changes the QR; the envelope never arrives (the screen keeps waiting) until the
    /// channel is cancelled. Compiled out of Release.
    enum UITestDeviceLink {
        static let addresses = ["AAAAAAAAAAAAAAAAAAAAAA", "BBBBBBBBBBBBBBBBBBBBBB"]

        @MainActor
        static func makeModel(onLinked: @escaping @MainActor (DeviceCredential) -> Void) -> DeviceLinkModel {
            DeviceLinkModel(
                connector: Connector(),
                provisioner: NewDeviceProvisioner(),
                exchange: Exchange(),
                onLinked: onLinked
            )
        }

        private final class Connector: ProvisioningConnecting, @unchecked Sendable {
            private let lock = NSLock()
            private var next = 0

            func connect() async throws(ProvisioningSocketFailure) -> any ProvisioningChannel {
                let address = lock.withLock {
                    defer { next += 1 }
                    return UITestDeviceLink.addresses[next % UITestDeviceLink.addresses.count]
                }
                return Channel(address: address)
            }
        }

        /// Waits until cancelled, then ends like a closed socket.
        private final class Channel: ProvisioningChannel, @unchecked Sendable {
            let address: String
            private let stream: AsyncStream<Void>
            private let continuation: AsyncStream<Void>.Continuation

            init(address: String) {
                self.address = address
                (stream, continuation) = AsyncStream<Void>.makeStream()
            }

            func envelope() async throws(ProvisioningSocketFailure) -> ProvisioningEnvelopeBody {
                for await _ in stream {}
                throw .closed
            }

            func cancel() {
                continuation.finish()
            }
        }

        /// Never reached: the stub's envelope never arrives.
        private struct Exchange: DeviceLinkExchanging {
            func link(_: ValidatedProvisioning) async throws(DeviceLinkExchangeFailure) -> DeviceCredential {
                throw .network
            }
        }
    }
#endif
