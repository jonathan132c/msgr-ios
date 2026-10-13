import Foundation
import MsgrAPI
import MsgrCore
import Observation

/// The Username screen's state (MSGR-4.9-IOS), macOS-buildable so every behaviour is pinned by `swift test`.
///
/// Invariants:
/// - A nickname `Nickname` refuses (fewer than 3 characters, a leading digit, anything outside `[a-z0-9_]`) is
///   refused here, before any request, with `.invalidNickname`.
/// - Reserving shows `nickname.NN` in the field (`nicknameEntry` + `suffix`) and waits for Confirm; editing the field
///   drops the pending reservation. A 410 on confirm is retried once inside `UsernameManaging`.
/// - `confirmed` changes only after the server answered 2xx; the username is then stored on this device (a failed
///   local save says `.couldNotSave`, the server's answer still shows) and the Privacy row hears every change through
///   `onUsernameChanged`.
/// - Copy puts the link on the pasteboard for 60 s, local-only. Every failure message is static: the typed name is
///   never interpolated into a message, and nothing here logs.
@MainActor
@Observable
public final class UsernameModel {
    /// What a failed action says, shown beneath the field. Static per case: never interpolates the name.
    public enum Failure: Equatable, Sendable {
        case invalidNickname
        case nameNotAllowed
        case noFreeNumber
        case expired
        case couldNotReach
        case couldNotSave
        case couldNotDelete

        public var message: String {
            switch self {
            case .invalidNickname: "Use 3 to 32 letters, numbers or _, not starting with a number."
            case .nameNotAllowed: "That name can't be used"
            case .noFreeNumber: "No free number for that name, try another"
            case .expired: "That reservation expired. Try again."
            case .couldNotReach: "Could not reach the server. Try again."
            case .couldNotSave: "Could not save your username."
            case .couldNotDelete: "Could not delete your username. Try again."
            }
        }
    }

    /// How long a copied link stays on the pasteboard.
    public static let copyExpiry: TimeInterval = 60

    /// The account's username, as the server last confirmed it.
    public private(set) var confirmed: Username?
    /// What the field holds: the nickname without its digits. Editing it drops a pending reservation and the error.
    public var nicknameEntry: String {
        didSet {
            guard nicknameEntry != oldValue else { return }
            if let pending, pending.username.nickname.value != nicknameEntry {
                self.pending = nil
            }
            failure = nil
        }
    }

    /// A reservation waiting for Confirm.
    public private(set) var pending: UsernameReservation?
    /// The last failed action.
    public private(set) var failure: Failure?
    /// Whether a request is in flight.
    public private(set) var isWorking = false
    /// Whether the Delete username confirmation is up.
    public var isConfirmingDelete = false
    /// Whether the share sheet is up.
    public var isSharing = false

    @ObservationIgnored private let manager: any UsernameManaging
    @ObservationIgnored private let store: any UsernameStoring
    @ObservationIgnored private let pasteboard: any UsernamePasteboard
    @ObservationIgnored private let linkBase: URL
    @ObservationIgnored private let numberVisibility: @MainActor () -> NumberVisibility
    @ObservationIgnored private let onUsernameChanged: @MainActor (Username?) -> Void

    /// `linkBase` is `MSGR_BASE_URL`, the same root the API uses; `numberVisibility` reads the Privacy screen's Who can
    /// see my number; `onUsernameChanged` tells the Privacy screen's Username row.
    public init(
        manager: any UsernameManaging,
        store: any UsernameStoring,
        pasteboard: any UsernamePasteboard,
        linkBase: URL,
        initial: Username?,
        numberVisibility: @escaping @MainActor () -> NumberVisibility,
        onUsernameChanged: @escaping @MainActor (Username?) -> Void
    ) {
        self.manager = manager
        self.store = store
        self.pasteboard = pasteboard
        self.linkBase = linkBase
        self.numberVisibility = numberVisibility
        self.onUsernameChanged = onUsernameChanged
        confirmed = initial
        nicknameEntry = initial?.nickname.value ?? ""
    }

    /// The read-only digits after the field: the pending reservation's, else the confirmed username's while the field
    /// still holds its nickname; empty otherwise.
    public var suffix: String {
        if let pending {
            return pending.username.suffix
        }
        if let confirmed, confirmed.nickname.value == nicknameEntry {
            return confirmed.suffix
        }
        return ""
    }

    /// `<MSGR_BASE_URL>/u/<username>`: a plain link in P0 (no link secret until MSGR-2.4-SERVER).
    public var shareLink: URL? {
        confirmed.map { linkBase.appending(path: "u").appending(component: $0.value) }
    }

    /// Whether to warn that deleting the username leaves no way in: only with a username and the number hidden.
    public var showsNobodyWarning: Bool {
        confirmed != nil && numberVisibility() == .nobody
    }

    /// Whether the field's text is a new nickname worth reserving.
    public var canSubmit: Bool {
        !isWorking && pending == nil && !nicknameEntry.isEmpty && nicknameEntry != confirmed?.nickname.value
    }

    /// Validates the field and reserves `nickname.NN`. A nickname the server's rule refuses never leaves the device.
    public func submitNickname() async {
        guard !isWorking else { return }
        guard let nickname = Nickname(nicknameEntry) else {
            failure = .invalidNickname
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            let reservation = try await manager.reserve(nickname)
            // The field shows the folded nickname (its didSet clears the error), then the reservation's digits.
            nicknameEntry = reservation.username.nickname.value
            failure = nil
            pending = reservation
        } catch {
            failure = Self.failure(error)
        }
    }

    /// Confirms the pending reservation, stores it and tells the Privacy row.
    public func confirmPending() async {
        guard !isWorking, let reservation = pending else { return }
        isWorking = true
        defer { isWorking = false }
        let username: Username
        do {
            username = try await manager.confirm(reservation)
        } catch {
            if error == .reservationExpired {
                pending = nil
            }
            failure = Self.failure(error)
            return
        }
        pending = nil
        confirmed = username
        nicknameEntry = username.nickname.value
        onUsernameChanged(username)
        do {
            try store.saveUsername(username)
            failure = nil
        } catch {
            failure = .couldNotSave
        }
    }

    /// Deletes the username on the server, then here, then on the Privacy row.
    public func deleteUsername() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await manager.delete()
        } catch {
            failure = .couldNotDelete
            return
        }
        pending = nil
        confirmed = nil
        nicknameEntry = ""
        onUsernameChanged(nil)
        do {
            try store.saveUsername(nil)
            failure = nil
        } catch {
            failure = .couldNotSave
        }
    }

    /// Copy: the link on the pasteboard for `copyExpiry` seconds, never synced to other devices.
    public func copyLink() {
        guard let link = shareLink else { return }
        pasteboard.copy(link.absoluteString, expiresAfter: Self.copyExpiry, localOnly: true)
    }

    /// Share link: opens the share sheet.
    public func share() {
        guard shareLink != nil else { return }
        isSharing = true
    }

    private static func failure(_ error: UsernameFailure) -> Failure {
        switch error {
        case .nameNotAllowed: .nameNotAllowed
        case .noFreeDiscriminator: .noFreeNumber
        case .reservationExpired: .expired
        case .malformedResponse, .request: .couldNotReach
        }
    }
}
