import MsgrDesign
import SwiftUI

/// Back up now on the configured Secure backups screen (MSGR-9.4-IOS). The design of record
/// (design/msgr/Backups.dc.html) draws only setup's step 2, so this reuses its roles rather than inventing new ones:
/// the Last backup row is the key card's surface with its uppercase label, an error is the setup's warn line, and Back
/// up now is the primary button (52 pt, at least the 44 pt hit target). Every value comes from `BackupSetupStyle`,
/// every string from `BackupSetupPresenter`.
struct BackupNowSection: View {
    @Bindable var model: BackupNowModel

    var body: some View {
        VStack(alignment: .leading, spacing: BackupSetupStyle.screenGap) {
            lastBackupCard
            if let progress = model.mediaProgress {
                Text(BackupSetupPresenter.mediaProgress(progress))
                    .font(BackupSetupStyle.font(BackupSetupStyle.bodyFace, BackupSetupStyle.bodySize))
                    .foregroundStyle(BackupSetupStyle.bodyForeground)
                    .accessibilityIdentifier("backup-media-progress")
            }
            if let failure = model.failure {
                Text(BackupSetupPresenter.backUpNowFailure(failure))
                    .font(BackupSetupStyle.font(BackupSetupStyle.bodyFace, BackupSetupStyle.footnoteSize))
                    .foregroundStyle(BackupSetupStyle.failureForeground)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("backup-now-failure")
            }
            backUpNowButton
        }
        .task { await model.load() }
    }

    private var lastBackupCard: some View {
        VStack(alignment: .leading, spacing: BackupSetupStyle.lastBackupGap) {
            Text(BackupSetupPresenter.lastBackupLabel.uppercased())
                .font(BackupSetupStyle.font(BackupSetupStyle.labelFace, BackupSetupStyle.labelSize))
                .tracking(BackupSetupStyle.labelTracking)
                .foregroundStyle(BackupSetupStyle.labelForeground)
            Text(model.lastSuccessText)
                .font(BackupSetupStyle.font(BackupSetupStyle.lastBackupValueFace, BackupSetupStyle.lastBackupValueSize))
                .foregroundStyle(BackupSetupStyle.lastBackupValueForeground)
                .accessibilityIdentifier("backup-last-success")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(BackupSetupStyle.cardPadding)
        .background(
            BackupSetupStyle.cardBackground,
            in: RoundedRectangle(cornerRadius: BackupSetupStyle.cardCornerRadius, style: .continuous)
        )
    }

    private var backUpNowButton: some View {
        let enabled = model.canBackUp
        return Button {
            Task { await model.backUpNow() }
        } label: {
            Text(enabled ? BackupSetupPresenter.backUpNowLabel : BackupSetupPresenter.backingUpLabel)
                .font(BackupSetupStyle.font(BackupSetupStyle.primaryFace, BackupSetupStyle.primarySize))
                .foregroundStyle(BackupSetupStyle.primaryForeground(enabled: enabled))
                .frame(maxWidth: .infinity, minHeight: BackupSetupStyle.backUpNowHeight)
                .msgrPressFill(
                    BackupSetupStyle.primaryFill(enabled: enabled),
                    in: RoundedRectangle(cornerRadius: BackupSetupStyle.primaryCornerRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(!enabled)
        .accessibilityIdentifier("backup-now")
    }
}
