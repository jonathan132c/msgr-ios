import MsgrCore
import MsgrDesign
import SwiftUI

/// The registration Restore from backup step (MSGR-9.6-IOS), laid out in the roles of design/msgr/Backups.dc.html's key
/// screen top to bottom: the 52 pt header (eyebrow over the 24 pt title), the explanation, the surface key card
/// ("Recovery key · 64 characters" over the 4 × 4 mono grid — here sixteen 4-character fields, in 2 columns at
/// accessibility sizes with a capped face so each group's four characters fit, MSGR-11.179-IOS), the failure line and,
/// at the bottom, the 52 pt primary action over a text action and the footnote. Every color, face and size comes from
/// `RegistrationRestoreStyle`; every string from `RegistrationRestorePresenter`.
///
/// The step is registered as the sensitive `.recoveryKey` screen, so the typed key is hidden from screenshots and
/// recordings while Block screenshots is on.
struct RegistrationRestoreScreen: View {
    @Bindable var model: RegistrationRestoreModel
    @FocusState private var focus: Int?
    /// Read so the key grid's columns and every scaled face follow a Dynamic Type change.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        screen
            .msgrSensitiveScreen(.recoveryKey)
            .onChange(of: model.focusedGroup) { _, group in focus = group }
            .onChange(of: focus) { _, group in model.focusedGroup = group }
            // The failure line is announced like every other registration screen's (`RegistrationScreenLayout`):
            // VoiceOver would not otherwise notice it appear when the progress view swaps back to Restore.
            .onAppear {
                if let announcement = RegistrationAnnouncement.onAppear(failure: failureMessage) {
                    AccessibilityNotification.Announcement(announcement).post()
                }
            }
            .onChange(of: failureMessage) { previous, current in
                if let announcement = RegistrationAnnouncement.failure(previous: previous, current: current) {
                    AccessibilityNotification.Announcement(announcement).post()
                }
            }
    }

    /// The failure line's copy, or nil while none shows.
    private var failureMessage: String? {
        model.failure.map(RegistrationRestorePresenter.message)
    }

    private var screen: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: RegistrationRestoreStyle.screenGap) {
                    header
                    Text(RegistrationRestorePresenter.body(model.phase, restoresMedia: model.restoresMedia))
                        .font(RegistrationRestoreStyle.font(
                            RegistrationRestoreStyle.bodyFace, RegistrationRestoreStyle.bodySize
                        ))
                        .foregroundStyle(RegistrationRestoreStyle.bodyForeground)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("registration-restore-body")
                    if model.phase == .entering || model.phase == .restoring {
                        keyCard
                    }
                    if let failure = failureMessage {
                        Text(failure)
                            .font(RegistrationRestoreStyle.font(
                                RegistrationRestoreStyle.failureFace, RegistrationRestoreStyle.bodySize
                            ))
                            .foregroundStyle(RegistrationRestoreStyle.failureForeground)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("registration-restore-failure")
                    }
                    Spacer(minLength: 0)
                    actions
                }
                .padding(.horizontal, RegistrationRestoreStyle.screenPadding)
                .padding(.bottom, RegistrationRestoreStyle.screenPadding)
                .frame(minHeight: proxy.size.height, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(RegistrationRestoreStyle.screenBackground.ignoresSafeArea())
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(RegistrationRestorePresenter.eyebrow)
                .font(RegistrationRestoreStyle.font(
                    RegistrationRestoreStyle.eyebrowFace, RegistrationRestoreStyle.eyebrowSize
                ))
                .foregroundStyle(RegistrationRestoreStyle.eyebrowForeground)
            Text(RegistrationRestorePresenter.title(model.phase))
                .font(RegistrationRestoreStyle.font(
                    RegistrationRestoreStyle.titleFace,
                    RegistrationRestoreStyle.titleSize
                ))
                .tracking(RegistrationRestoreStyle.titleTracking)
                .foregroundStyle(RegistrationRestoreStyle.headerForeground)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("registration-restore-title")
        }
        .frame(minHeight: RegistrationRestoreStyle.headerHeight, alignment: .leading)
    }

    private var keyCard: some View {
        VStack(alignment: .leading, spacing: RegistrationRestoreStyle.cardGap) {
            Text(RegistrationRestorePresenter.keyCardLabel.uppercased())
                .font(RegistrationRestoreStyle.font(
                    RegistrationRestoreStyle.labelFace,
                    RegistrationRestoreStyle.labelSize
                ))
                .tracking(RegistrationRestoreStyle.labelTracking)
                .foregroundStyle(RegistrationRestoreStyle.labelForeground)
            LazyVGrid(
                columns: Array(
                    repeating: GridItem(.flexible(), spacing: RegistrationRestoreStyle.gridColumnGap),
                    count: RegistrationRestoreStyle.gridColumns(for: dynamicTypeSize)
                ),
                spacing: RegistrationRestoreStyle.gridRowGap
            ) {
                ForEach(0 ..< RecoveryKey.groupCount, id: \.self) { index in
                    groupField(index)
                }
            }
        }
        .padding(RegistrationRestoreStyle.cardPadding)
        .background(
            RegistrationRestoreStyle.cardBackground,
            in: RoundedRectangle(cornerRadius: RegistrationRestoreStyle.cardCornerRadius, style: .continuous)
        )
        .disabled(model.phase == .restoring)
    }

    private func groupField(_ index: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: RegistrationRestoreStyle.groupCornerRadius, style: .continuous)
        return TextField("", text: Binding(
            get: { model.groups[index] },
            set: { model.setGroup(index, $0) }
        ))
        .modifier(RecoveryGroupTraits())
        .multilineTextAlignment(.center)
        .font(RegistrationRestoreStyle.groupFont())
        .tracking(RegistrationRestoreStyle.groupTracking)
        .foregroundStyle(RegistrationRestoreStyle.groupForeground)
        .frame(maxWidth: .infinity, minHeight: RegistrationRestoreStyle.groupHeight)
        .background(RegistrationRestoreStyle.groupFill, in: shape)
        .overlay(shape.strokeBorder(
            focus == index ? RegistrationRestoreStyle.groupFocusedBorder : RegistrationRestoreStyle.groupBorder,
            lineWidth: RegistrationRestoreStyle.hairline
        ))
        .focused($focus, equals: index)
        .accessibilityLabel(RegistrationRestorePresenter.groupLabel(index))
        .accessibilityIdentifier("registration-restore-group-\(index)")
    }

    private var actions: some View {
        VStack(spacing: RegistrationRestoreStyle.footerGap) {
            switch model.phase {
            case .offer:
                primary(
                    RegistrationRestorePresenter.restoreFromBackupLabel,
                    enabled: true,
                    id: "registration-restore-offer"
                ) {
                    model.chooseRestore()
                }
                secondary(RegistrationRestorePresenter.skipLabel, id: "registration-restore-skip") { model.skip() }
            case .entering:
                primary(
                    RegistrationRestorePresenter.restoreLabel,
                    enabled: model.canRestore,
                    id: "registration-restore-submit"
                ) {
                    Task { await model.restore() }
                }
                secondary(RegistrationRestorePresenter.skipLabel, id: "registration-restore-skip") { model.skip() }
            case .restoring:
                ProgressView()
                    .tint(RegistrationRestoreStyle.progressTint)
                    .frame(minHeight: RegistrationRestoreStyle.primaryHeight)
                    .accessibilityIdentifier("registration-restore-progress")
                secondary(RegistrationRestorePresenter.cancelLabel, id: "registration-restore-cancel") { model.cancel()
                }
            case .restored:
                primary(
                    RegistrationRestorePresenter.continueLabel,
                    enabled: true,
                    id: "registration-restore-continue"
                ) {
                    model.continueAfterRestore()
                }
            }
            Text(RegistrationRestorePresenter.footnote)
                .font(RegistrationRestoreStyle.font(
                    RegistrationRestoreStyle.bodyFace,
                    RegistrationRestoreStyle.footnoteSize
                ))
                .foregroundStyle(RegistrationRestoreStyle.footnoteForeground)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("registration-restore-footnote")
        }
    }

    private func primary(_ title: String, enabled: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(RegistrationRestoreStyle.font(
                    RegistrationRestoreStyle.primaryFace,
                    RegistrationRestoreStyle.primarySize
                ))
                .foregroundStyle(RegistrationRestoreStyle.primaryForeground(enabled: enabled))
                .frame(maxWidth: .infinity, minHeight: RegistrationRestoreStyle.primaryHeight)
                .msgrPressFill(
                    RegistrationRestoreStyle.primaryFill(enabled: enabled),
                    in: RoundedRectangle(cornerRadius: RegistrationRestoreStyle.primaryCornerRadius, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .disabled(!enabled)
        .accessibilityIdentifier(id)
    }

    private func secondary(_ title: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(RegistrationRestoreStyle.font(
                    RegistrationRestoreStyle.secondaryFace,
                    RegistrationRestoreStyle.bodySize
                ))
                .foregroundStyle(RegistrationRestoreStyle.secondaryForeground)
                .frame(maxWidth: .infinity, minHeight: RegistrationRestoreStyle.minHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle())
        .accessibilityIdentifier(id)
    }
}

/// A recovery-key group field: no autocapitalization, correction or content type, an ASCII keyboard.
private struct RecoveryGroupTraits: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
            content
                .textInputAutocapitalization(.never)
                .keyboardType(.asciiCapable)
                .textContentType(.none)
                .autocorrectionDisabled()
        #else
            content.autocorrectionDisabled()
        #endif
    }
}
