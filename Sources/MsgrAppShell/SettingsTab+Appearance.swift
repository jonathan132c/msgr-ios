import MsgrDesign
import SwiftUI

/// The Settings tab's Appearance control (MSGR-25.1-IOS): an "Appearance" label over exactly three options — System,
/// Light, Dark (`MsgrAppearanceChoice.allCases`) — each a ≥ 44 pt row (`appearance-option-<choice>`) in one surface
/// card (`settings-row-appearance`); the selected one carries the accent checkmark and the `.isSelected` trait. A tap
/// calls `AppearanceSettingModel.select`, which saves the choice and re-renders the shell's root in it at once. With no
/// model (the public `SettingsView()`), System shows as selected and a tap changes nothing. Every visual value is a
/// MsgrDesign token.
struct SettingsAppearanceGroup: View {
    let model: AppearanceSettingModel?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static func title(for choice: MsgrAppearanceChoice) -> String {
        switch choice {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    private var selected: MsgrAppearanceChoice {
        model?.choice ?? .default
    }

    var body: some View {
        // MsgrFont.scaled resolves through UIFontMetrics, which SwiftUI cannot observe (Tokens.swift); reading the
        // environment value here registers the dependency so these rows re-render when Dynamic Type changes.
        _ = dynamicTypeSize
        return VStack(alignment: .leading, spacing: MsgrMetric.rowSpacing) {
            Text("Appearance")
                .font(MsgrFont.scaled(MsgrFont.bodyMedium, size: MsgrMetric.captionSize))
                .foregroundStyle(MsgrColor.muted)
                .padding(.horizontal, MsgrMetric.screenPadding)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(MsgrAppearanceChoice.allCases, id: \.self) { choice in
                    option(choice)
                }
            }
            .background(
                MsgrColor.surface,
                in: RoundedRectangle(cornerRadius: MsgrMetric.requestRowCornerRadius, style: .continuous)
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings-row-appearance")
    }

    private func option(_ choice: MsgrAppearanceChoice) -> some View {
        let isSelected = choice == selected
        return Button {
            model?.select(choice)
        } label: {
            HStack {
                Text(Self.title(for: choice))
                    .font(MsgrFont.scaled(MsgrFont.bodyMedium, size: MsgrMetric.bodySize))
                    .foregroundStyle(MsgrColor.text)
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark")
                        .resizable()
                        .scaledToFit()
                        .frame(height: MsgrMetric.chevronSize)
                        .foregroundStyle(MsgrColor.accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, MsgrMetric.screenPadding)
            .frame(minHeight: MsgrMetric.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("appearance-option-\(choice.rawValue)")
    }
}
