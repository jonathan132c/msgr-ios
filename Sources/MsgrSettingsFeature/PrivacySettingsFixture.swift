#if DEBUG
    import Foundation
    import MsgrCore

    /// DEBUG builds only: the Privacy artboard's values (design/msgr/Privacy.dc.html) for previews and UI-test
    /// launches. The artboard's username, device count and switch states live ONLY here; a shipped build shows the
    /// account's real values.
    public enum PrivacySettingsFixture {
        /// rowan.42, 2 of 5 linked devices, backups off.
        public static let account = AccountSummary(
            username: "rowan.42",
            linkedDevices: LinkedDeviceCount(linked: 2, limit: 5),
            backupState: .off
        )

        /// MSGR-9.3-IOS: the recovery key a UI-test setup shows — the contract vector's bytes 0x00…0x27
        /// (`aaas ea2e … kjth`, docs/secure-backups.md), so a test can type its groups back.
        public static let recoveryKey: RecoveryKey = {
            guard let key = RecoveryKey(bytes: Data((0 ..< RecoveryKey.byteCount).map { UInt8($0) })) else {
                preconditionFailure("the fixture recovery key is 40 bytes")
            }
            return key
        }()

        /// The groups a UI-test setup asks for on step 3: the first, two middle and the last.
        public static let confirmationGroups = [0, 5, 10, 15]

        /// The UI-test backup service: no server, no Keychain. `fails` makes every enrollment fail (backups stay
        /// off); otherwise it records the tier and succeeds.
        public actor BackupService: BackupEnrolling {
            private let fails: Bool
            public private(set) var enrolledTiers: [BackupTier] = []

            public init(fails: Bool = false) {
                self.fails = fails
            }

            public func enroll(_: RecoveryKey, tier: BackupTier) async throws(BackupEnrollError) {
                guard !fails else { throw .failed }
                enrolledTiers.append(tier)
            }
        }

        /// MSGR-9.4-IOS: how the UI-test Back up now service answers (`-msgr-ui-test-backups <raw value>`).
        public enum BackupRunMode: String, Sendable {
            case success = "backup-now-success"
            case fail = "backup-now-fail"
            case paid = "backup-now-paid"
        }

        /// MSGR-9.4-IOS: the UI-test Back up now service: no server, no Keychain, no archive. Every mode starts from a
        /// recorded backup at `now`; `success` records one an hour later, `fail` refuses like a failed upload, `paid`
        /// like a paid tier that is not active yet — neither of those changes the recorded time.
        public actor BackupRuns: BackupRunning {
            private let mode: BackupRunMode
            private var recorded: Date? = PrivacySettingsFixture.now

            public init(mode: BackupRunMode) {
                self.mode = mode
            }

            public func lastSuccess() async -> Date? {
                recorded
            }

            public func runBackup() async throws(BackupNowError) -> Date {
                switch mode {
                case .success:
                    let next = PrivacySettingsFixture.now.addingTimeInterval(3600)
                    recorded = next
                    return next
                case .fail: throw .failed
                case .paid: throw .paidTierNotActive
                }
            }
        }

        /// MSGR-9.7-IOS: the UI-test lifecycle modes (`-msgr-ui-test-backups <raw value>`): the configured screen of an
        /// On backup whose Turn off succeeds or fails, and a Privacy screen whose backup is On and was verified
        /// `infoAge` before `now`.
        public enum BackupLifecycleMode: String, Sendable {
            case offSuccess = "off-success"
            case offFail = "off-fail"
            case infoOn = "info-on"
        }

        /// How long before `now` the `info-on` backup was verified: the row reads "On · last backup 2 hours ago".
        public static let infoAge: TimeInterval = 2 * 3600

        /// The UI-test Turn off service: no server, no Keychain. `fails` refuses like a DELETE that did not go through.
        public actor BackupLifecycle: BackupLifecycleManaging {
            private let fails: Bool
            public private(set) var turnOffs = 0

            public init(fails: Bool) {
                self.fails = fails
            }

            public func turnOff() async throws(BackupOffError) {
                turnOffs += 1
                guard !fails else { throw .notDeleted }
            }
        }

        /// The UI-test `GET /backups/info`: verified `infoAge` before `now`.
        public struct BackupInfo: BackupInfoReading {
            public init() {}

            public func lastVerifiedBackup() async -> Date? {
                PrivacySettingsFixture.now.addingTimeInterval(-PrivacySettingsFixture.infoAge)
            }
        }

        /// Read receipts, typing indicators, App lock and Block screenshots on; relay off; number hidden; PIN on; new
        /// chats disappear after 1 week.
        public static let preferences = PrivacyPreferences(
            readReceipts: true,
            typingIndicators: true,
            numberVisibility: .nobody,
            appLock: true,
            blockScreenshots: true,
            alwaysRelayCalls: false,
            registrationLockOn: true,
            defaultTimerSeconds: 604_800
        )

        /// MSGR-20.5-IOS: an in-memory In-app sounds store for previews, on like a fresh install.
        public final class InAppSounds: InAppSoundsStoring, @unchecked Sendable {
            private let lock = NSLock()
            private var isOn: Bool

            public init(isOn: Bool = true) {
                self.isOn = isOn
            }

            public func loadInAppSounds() throws -> Bool {
                lock.withLock { isOn }
            }

            public func saveInAppSounds(_ isOn: Bool) throws {
                lock.withLock { self.isOn = isOn }
            }
        }

        /// MSGR-7.3-IOS: a full account — this phone (device 1) and four linked devices (2-5), so the Privacy row
        /// reads "5 of 5" and Link new device is at the limit. Fixed dates, so the rows read the same every launch.
        public static let devices: [LinkedDeviceInfo] = [
            device(1, "iPhone", linkedDaysAgo: 400, activeMinutesAgo: 0),
            device(2, "Rowan's MacBook", linkedDaysAgo: 120, activeMinutesAgo: 5),
            device(3, "Office iMac", linkedDaysAgo: 60, activeMinutesAgo: 180),
            device(4, "iPad", linkedDaysAgo: 30, activeMinutesAgo: 2880),
            device(5, "Linux desktop", linkedDaysAgo: 2, activeMinutesAgo: 30),
        ]

        /// The instant the fixture's dates are measured from (2026-01-15 12:00 UTC).
        public static let now = Date(timeIntervalSince1970: 1_768_478_400)

        private static func device(
            _ id: Int,
            _ name: String,
            linkedDaysAgo: Double,
            activeMinutesAgo: Double
        ) -> LinkedDeviceInfo {
            LinkedDeviceInfo(
                id: id,
                name: name,
                linkedAt: now.addingTimeInterval(-linkedDaysAgo * 86400),
                lastActive: now.addingTimeInterval(-activeMinutesAgo * 60)
            )
        }

        /// MSGR-7.6-IOS's history fixture: this phone and two linked devices (3 of 5), and "iPad" (device 4) as the
        /// device a link adds, so a UI test can reach the history decision.
        public static func historyDeviceService() -> DeviceService {
            DeviceService(devices: Array(devices.prefix(3)), linkable: devices[3])
        }

        /// The UI-test device service: serves `devices` minus what it unlinked. A link adds `linkable` once while
        /// under the limit; otherwise (the default full account) it reports the limit. Never reaches a server.
        public actor DeviceService: DeviceListing, DeviceLinking {
            private var current: [LinkedDeviceInfo]
            private var linkable: LinkedDeviceInfo?

            public init(
                devices: [LinkedDeviceInfo] = PrivacySettingsFixture.devices,
                linkable: LinkedDeviceInfo? = nil
            ) {
                current = devices
                self.linkable = linkable
            }

            public func devices() async throws -> [LinkedDeviceInfo] {
                current
            }

            public func unlink(deviceId: Int) async throws {
                current.removeAll { $0.id == deviceId }
            }

            public func link(_: LinkingQRPayload) async throws(DeviceLinkError) {
                guard let device = linkable, current.count < LinkedDevicesModel.limit else { throw .limitReached }
                linkable = nil
                current.append(device)
            }
        }
    }
#endif
