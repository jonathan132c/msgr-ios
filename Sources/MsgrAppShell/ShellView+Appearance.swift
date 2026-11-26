import MsgrDesign

/// Appearance (MSGR-25.4-IOS): ShellView's root applies `MsgrAppearance.resolvedScheme(for:)` of the launch's choice
/// as its preferred color scheme — nil (follow the device, including live changes) while no choice is stored —
/// never the forced dark style it applied before. The story viewer and the call screen keep their own
/// design-specified dark stages. Kept beside ShellView.swift for that file's length limit.
extension ShellView {
    /// The appearance choice a launch starts with. No choice is stored yet, so every install — fresh, or upgraded
    /// from the dark-only build — is System; a later stored choice is read here.
    static func launchAppearanceChoice() -> MsgrAppearanceChoice {
        .default
    }
}
