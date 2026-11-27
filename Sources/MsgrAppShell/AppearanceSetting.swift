import Foundation
import MsgrDesign
import Observation

/// Where this device keeps its Appearance choice (MSGR-25.1-IOS): the raw value of one `MsgrAppearanceChoice`, or
/// nothing. Nothing saved — or a value no choice spells — reads as nil, which the launch treats as `.system`, so a
/// fresh install and one upgraded from before the setting existed start the same. The choice is per device: it is
/// never part of the encrypted database, account-state sync, the linked-device snapshot or a backup.
protocol AppearanceChoiceStoring: Sendable {
    func read() -> MsgrAppearanceChoice?
    func write(_ choice: MsgrAppearanceChoice)
}

/// The production store: one string in the app's standard defaults (`msgr.appearance.choice`, deleted with the app).
/// Defaults, not the encrypted database, so the FIRST frame of a launch already has the chosen theme — the database
/// opens off the main actor, after that frame — and the value is a display preference, never a credential.
struct DefaultsAppearanceMemo: AppearanceChoiceStoring {
    static let key = "msgr.appearance.choice"

    /// The defaults suite; nil is `UserDefaults.standard` (tests pass their own throwaway suite).
    var suiteName: String?

    func read() -> MsgrAppearanceChoice? {
        defaults.string(forKey: Self.key).flatMap(MsgrAppearanceChoice.init(rawValue:))
    }

    func write(_ choice: MsgrAppearanceChoice) {
        defaults.set(choice.rawValue, forKey: Self.key)
    }

    private var defaults: UserDefaults {
        suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }
}

/// A store in one small file (`appearance-choice` inside `directory`): the DEBUG UI-test launch's store, kept in the
/// pinned throwaway store directory (`-msgr-ui-test-store <name>`) so a relaunch reads what the test chose while every
/// other UI test starts with nothing saved — a UI-test launch never reads or writes the real defaults.
struct FileAppearanceMemo: AppearanceChoiceStoring {
    let directory: URL

    private var url: URL {
        directory.appendingPathComponent("appearance-choice", isDirectory: false)
    }

    func read() -> MsgrAppearanceChoice? {
        guard let data = try? Data(contentsOf: url), let raw = String(bytes: data, encoding: .utf8) else { return nil }
        return MsgrAppearanceChoice(rawValue: raw)
    }

    func write(_ choice: MsgrAppearanceChoice) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data(choice.rawValue.utf8).write(to: url, options: .atomic)
    }
}

/// The Appearance setting's state (MSGR-25.1-IOS): the choice the shell's root hands to
/// `MsgrAppearance.resolvedScheme(for:)` — the ONE resolved-appearance mechanism of MSGR-25.4-IOS, never a second
/// one — and the Settings tab's control selects. `select(_:)` saves the choice, then changes `choice`, so the root
/// re-renders in the new theme at once, without a relaunch. With no store (a UI-test launch without a pinned store)
/// the choice lives for the session only.
@MainActor
@Observable
final class AppearanceSettingModel {
    /// The app's one model, over this launch's store (`ShellView.appearanceStore()`), read before the first frame:
    /// the shell's root resolves it and the Settings tab's control changes it. Tests build their own.
    static let shared = AppearanceSettingModel(store: ShellView.appearanceStore())

    private(set) var choice: MsgrAppearanceChoice
    @ObservationIgnored private let store: (any AppearanceChoiceStoring)?

    init(store: (any AppearanceChoiceStoring)?) {
        self.store = store
        choice = ShellView.launchAppearanceChoice(reading: store)
    }

    func select(_ choice: MsgrAppearanceChoice) {
        store?.write(choice)
        self.choice = choice
    }
}
