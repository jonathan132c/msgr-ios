import Foundation
import MsgrDesign

/// Appearance (MSGR-25.4-IOS, MSGR-25.1-IOS): ShellView's root applies `MsgrAppearance.resolvedScheme(for:)` of the
/// `AppearanceSettingModel`'s choice as its preferred color scheme — nil (follow the device, including live changes)
/// for System — never the forced dark style it applied before. The model starts from the choice this device saved
/// (`appearanceStore`) and the Settings tab's Appearance control changes it live. The story viewer and the call screen
/// keep their own design-specified dark stages. Kept beside ShellView.swift for that file's length limit.
///
/// UI-test selection (MSGR-11.190-IOS): this file is deliberately NOT in scripts/ci/ui-policy.json's Appearance rule.
/// Its root color scheme reaches every screen, so a change here is a shared change that runs the whole UI suite
/// (`unmapped-or-shared`), never only MsgrUITests/Appearance*.
extension ShellView {
    /// The appearance choice a launch starts with: the one `store` holds, else System — so every install with nothing
    /// saved (fresh, or upgraded from before the setting existed) follows the device.
    static func launchAppearanceChoice(reading store: (any AppearanceChoiceStoring)?) -> MsgrAppearanceChoice {
        store?.read() ?? .default
    }

    /// This launch's Appearance store: the standard defaults, or — in a DEBUG UI-test launch, which never touches them
    /// — a file in the pinned throwaway store directory (`-msgr-ui-test-store <name>`), else none (session only).
    static func appearanceStore(
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> (any AppearanceChoiceStoring)? {
        #if DEBUG
            if UITestLaunchMode.isActive(arguments: arguments) {
                return UITestLaunchMode.pinnedStoreDirectory(arguments: arguments)
                    .map(FileAppearanceMemo.init(directory:))
            }
        #endif
        return DefaultsAppearanceMemo()
    }
}
