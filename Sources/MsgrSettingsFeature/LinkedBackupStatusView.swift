import MsgrDesign
import SwiftUI

/// MSGR-32.15-IOS: a linked device's Secure backups screen — a header (Back and the title) over one status card and the
/// "managed on your phone" explanation. Read-only: no key, no setup, no restore, no button but Back. Every visual value
/// goes through `BackupSetupStyle`, reusing its header, card and body-copy roles; the 44 pt Back target is the only
/// control. It shows no recovery key, so it is not a `.recoveryKey` sensitive screen.
public struct LinkedBackupStatusView: View {
    private let model: LinkedBackupStatusModel
    private let onBack: @MainActor () -> Void

    public init(model: LinkedBackupStatusModel, onBack: @escaping @MainActor () -> Void) {
        self.model = model
        self.onBack = onBack
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: BackupSetupStyle.screenGap) {
            header
            card
            Text(model.detailText)
                .font(BackupSetupStyle.font(BackupSetupStyle.bodyFace, BackupSetupStyle.bodySize))
                .foregroundStyle(BackupSetupStyle.bodyForeground)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, BackupSetupStyle.screenPadding)
                .accessibilityIdentifier("linked-backup-status-detail")
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(BackupSetupStyle.screenBackground.ignoresSafeArea())
    }

    private var header: some View {
        HStack(spacing: BackupSetupStyle.headerGap) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .resizable()
                    .scaledToFit()
                    .frame(width: BackupSetupStyle.backIconSize, height: BackupSetupStyle.backIconSize)
                    .foregroundStyle(BackupSetupStyle.headerForeground)
                    .frame(width: BackupSetupStyle.minHitTarget, height: BackupSetupStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .accessibilityLabel("Back to Privacy")
            .accessibilityIdentifier("linked-backup-status-back")
            Text(model.title)
                .font(BackupSetupStyle.font(BackupSetupStyle.titleFace, BackupSetupStyle.titleSize))
                .tracking(BackupSetupStyle.titleTracking)
                .foregroundStyle(BackupSetupStyle.headerForeground)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("title-linked-backup-status")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, BackupSetupStyle.headerInset)
        .frame(minHeight: BackupSetupStyle.headerHeight)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: BackupSetupStyle.cardGap) {
            Text("Backup status")
                .font(BackupSetupStyle.font(BackupSetupStyle.labelFace, BackupSetupStyle.labelSize))
                .foregroundStyle(BackupSetupStyle.labelForeground)
            Text(model.statusText)
                .font(
                    BackupSetupStyle.font(BackupSetupStyle.lastBackupValueFace, BackupSetupStyle.lastBackupValueSize)
                )
                .foregroundStyle(BackupSetupStyle.lastBackupValueForeground)
                .accessibilityIdentifier("linked-backup-status-value")
        }
        .frame(maxWidth: .infinity, minHeight: BackupSetupStyle.minHitTarget, alignment: .leading)
        .padding(BackupSetupStyle.cardPadding)
        .background(
            BackupSetupStyle.cardBackground,
            in: RoundedRectangle(cornerRadius: BackupSetupStyle.cardCornerRadius, style: .continuous)
        )
        .padding(.horizontal, BackupSetupStyle.screenPadding)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("linked-backup-status")
    }
}
