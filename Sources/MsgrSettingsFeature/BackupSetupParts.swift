import MsgrCore
import MsgrDesign
import SwiftUI

/// Step 2's surface card: the `Example key · 64 characters` label with the 44 pt accent Copy recovery key button, then
/// the 16 groups in a 4-column JetBrains Mono grid colored as the artboard's checkerboard.
struct RecoveryKeyCard: View {
    let key: RecoveryKey
    let onCopy: @MainActor () -> Void

    private var columns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: BackupSetupStyle.gridColumnGap),
            count: BackupSetupStyle.gridColumns
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: BackupSetupStyle.cardGap) {
            HStack {
                Text(BackupSetupPresenter.exampleKeyLabel.uppercased())
                    .font(BackupSetupStyle.font(BackupSetupStyle.labelFace, BackupSetupStyle.labelSize))
                    .tracking(BackupSetupStyle.labelTracking)
                    .foregroundStyle(BackupSetupStyle.labelForeground)
                    .accessibilityLabel(BackupSetupPresenter.exampleKeyLabel)
                    .accessibilityIdentifier("backup-setup-key-label")
                Spacer(minLength: 0)
                Button(action: onCopy) {
                    Image(systemName: "doc.on.doc")
                        .resizable()
                        .scaledToFit()
                        .frame(width: BackupSetupStyle.copyIconSize, height: BackupSetupStyle.copyIconSize)
                        .foregroundStyle(BackupSetupStyle.copyForeground)
                        .frame(width: BackupSetupStyle.minHitTarget, height: BackupSetupStyle.minHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MsgrPressStyle())
                .accessibilityLabel(BackupSetupPresenter.copyLabel)
                .accessibilityIdentifier("backup-setup-copy")
            }
            LazyVGrid(columns: columns, spacing: BackupSetupStyle.gridRowGap) {
                ForEach(BackupSetupPresenter.cells(key)) { cell in
                    Text(cell.text)
                        .font(BackupSetupStyle.font(BackupSetupStyle.groupFace, BackupSetupStyle.groupSize))
                        .tracking(BackupSetupStyle.groupTracking)
                        .foregroundStyle(BackupSetupStyle.groupForeground(isAccent: cell.isAccent))
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("Group \(cell.index + 1): \(cell.text)")
                        .accessibilityValue(cell.text)
                        .accessibilityIdentifier(cell.accessibilityIdentifier)
                }
            }
        }
        .padding(BackupSetupStyle.cardPadding)
        .background(
            BackupSetupStyle.cardBackground,
            in: RoundedRectangle(cornerRadius: BackupSetupStyle.cardCornerRadius, style: .continuous)
        )
    }
}

/// Password manager and Print or write down, side by side.
struct KeyActionButtons: View {
    let onPasswordManager: @MainActor () -> Void
    let onPrint: @MainActor () -> Void

    var body: some View {
        HStack(spacing: BackupSetupStyle.actionGap) {
            button(
                BackupSetupPresenter.passwordManagerLabel,
                id: "backup-setup-password-manager",
                action: onPasswordManager
            )
            button(BackupSetupPresenter.printLabel, id: "backup-setup-print", action: onPrint)
        }
    }

    private func button(_ title: String, id: String, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(BackupSetupStyle.font(BackupSetupStyle.actionFace, BackupSetupStyle.bodySize))
                .foregroundStyle(BackupSetupStyle.actionForeground)
                .frame(maxWidth: .infinity, minHeight: BackupSetupStyle.actionHeight)
                .msgrPressFill(
                    BackupSetupStyle.actionFill,
                    in: RoundedRectangle(cornerRadius: BackupSetupStyle.actionCornerRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityIdentifier(id)
    }
}

/// The Free and US$1.99 a month cards; the picked one carries the accent border and the moss fill.
struct TierCards: View {
    @Binding var selection: BackupTier

    var body: some View {
        HStack(alignment: .top, spacing: BackupSetupStyle.tierGap) {
            ForEach(BackupSetupPresenter.tierCards) { card in
                let selected = card.tier == selection
                Button {
                    selection = card.tier
                } label: {
                    VStack(alignment: .leading, spacing: BackupSetupStyle.tierLineGap) {
                        line(
                            card.eyebrow,
                            face: BackupSetupStyle.tierEyebrowFace,
                            size: BackupSetupStyle.tierEyebrowSize,
                            color: BackupSetupStyle.tierEyebrowForeground(selected: selected)
                        )
                        line(
                            card.title,
                            face: BackupSetupStyle.tierTitleFace,
                            size: BackupSetupStyle.tierTitleSize,
                            color: BackupSetupStyle.tierForeground
                        )
                        line(
                            card.detail,
                            face: BackupSetupStyle.tierDetailFace,
                            size: BackupSetupStyle.tierDetailSize,
                            color: BackupSetupStyle.tierDetailForeground
                        )
                    }
                    .frame(maxWidth: .infinity, minHeight: BackupSetupStyle.minHitTarget, alignment: .topLeading)
                    .padding(BackupSetupStyle.tierPadding)
                    .msgrPressFill(
                        BackupSetupStyle.tierFill(selected: selected),
                        in: RoundedRectangle(cornerRadius: BackupSetupStyle.tierCornerRadius, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: BackupSetupStyle.tierCornerRadius, style: .continuous)
                            .strokeBorder(
                                BackupSetupStyle.tierBorder(selected: selected),
                                lineWidth: BackupSetupStyle.tierBorderWidth
                            )
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(MsgrPressStyle(paintsLabel: false))
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : [.isButton])
                .accessibilityIdentifier(card.accessibilityIdentifier)
            }
        }
    }

    private func line(_ text: String, face: String, size: CGFloat, color: Color) -> some View {
        Text(text)
            .font(BackupSetupStyle.font(face, size))
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// "I understand that if I lose this key…": a 22 pt checkbox on the warn panel; checking it enables Turn on backups.
struct AcknowledgmentRow: View {
    @Binding var isChecked: Bool

    var body: some View {
        Button {
            isChecked.toggle()
        } label: {
            HStack(alignment: .top, spacing: BackupSetupStyle.ackGap) {
                Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                    .resizable()
                    .scaledToFit()
                    .frame(width: BackupSetupStyle.checkboxSize, height: BackupSetupStyle.checkboxSize)
                    .accessibilityHidden(true)
                Text(BackupSetupPresenter.acknowledgment)
                    .font(BackupSetupStyle.font(BackupSetupStyle.ackFace, BackupSetupStyle.ackSize))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(BackupSetupStyle.ackForeground)
            .padding(BackupSetupStyle.ackPadding)
            .frame(minHeight: BackupSetupStyle.minHitTarget)
            .msgrPressFill(
                BackupSetupStyle.ackBackground,
                in: RoundedRectangle(cornerRadius: BackupSetupStyle.ackCornerRadius, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityLabel(BackupSetupPresenter.acknowledgment)
        .accessibilityValue(isChecked ? "Checked" : "Not checked")
        .accessibilityAddTraits(isChecked ? [.isButton, .isSelected] : [.isButton])
        .accessibilityIdentifier("backup-setup-acknowledge")
    }
}

/// Step 3's four fields, each labeled with the group it asks for.
struct ConfirmationFields: View {
    @Bindable var model: BackupSetupModel

    var body: some View {
        VStack(alignment: .leading, spacing: BackupSetupStyle.screenGap) {
            ForEach(Array(model.confirmationIndexes.enumerated()), id: \.offset) { position, groupIndex in
                VStack(alignment: .leading, spacing: BackupSetupStyle.tierLineGap) {
                    Text(BackupSetupPresenter.groupFieldLabel(groupIndex))
                        .font(BackupSetupStyle.font(BackupSetupStyle.labelFace, BackupSetupStyle.labelSize))
                        .foregroundStyle(BackupSetupStyle.labelForeground)
                        .accessibilityIdentifier("backup-setup-confirm-label-\(position)")
                    TextField(BackupSetupPresenter.groupFieldLabel(groupIndex), text: binding(position))
                    #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.asciiCapable)
                        .textContentType(.none)
                    #endif
                        .autocorrectionDisabled()
                        .font(BackupSetupStyle.font(BackupSetupStyle.fieldFace, BackupSetupStyle.fieldTextSize))
                        .foregroundStyle(BackupSetupStyle.fieldForeground)
                        .padding(.horizontal, BackupSetupStyle.fieldPadding)
                        .frame(minHeight: BackupSetupStyle.fieldHeight)
                        .background(
                            BackupSetupStyle.fieldBackground,
                            in: RoundedRectangle(cornerRadius: BackupSetupStyle.fieldCornerRadius, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: BackupSetupStyle.fieldCornerRadius, style: .continuous)
                                .strokeBorder(BackupSetupStyle.fieldBorder, lineWidth: BackupSetupStyle.hairline)
                        )
                        .accessibilityIdentifier("backup-setup-confirm-field-\(position)")
                }
            }
        }
    }

    private func binding(_ position: Int) -> Binding<String> {
        let model = model
        return Binding(
            get: { model.confirmationEntries.indices.contains(position) ? model.confirmationEntries[position] : "" },
            set: { value in
                guard model.confirmationEntries.indices.contains(position) else { return }
                model.confirmationEntries[position] = value
            }
        )
    }
}
