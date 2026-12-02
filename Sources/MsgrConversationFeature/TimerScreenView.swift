import MsgrCore
import MsgrDesign
import SwiftUI

/// The Disappearing messages screen (MSGR-5.3-IOS), laid out as design/msgr/Timer.dc.html top to bottom: the back
/// chevron and the title, the explainer, the radio list of nine 50 pt rows (Off … 4 weeks, Custom time; the selected
/// row filled with a 2 pt accent ring and dot, the others an inactive ring) and the three footnotes (For you, For them,
/// Backups). Custom time opens a duration picker bounded 1 second … 4 weeks. Every value comes from `TimerStyle` and
/// `TimerPresenter`. Pushed from the conversation header's timer button and, by the app shell, from the Privacy
/// screen's Default timer for new chats row.
public struct TimerScreenView: View {
    @Bindable private var model: TimerModel
    private let onBack: @MainActor () -> Void

    /// Not read: declared so the view re-renders on a Dynamic Type change (MsgrFont.scaled, Tokens.swift).
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(model: TimerModel, onBack: @escaping @MainActor () -> Void) {
        self.model = model
        self.onBack = onBack
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: TimerStyle.screenGap) {
                    Text(TimerPresenter.explanation)
                        .font(TimerStyle.explanationFont)
                        .foregroundStyle(TimerStyle.explanation)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("timer-explanation")
                    radioList
                    if model.saveFailed {
                        Text(TimerPresenter.saveFailedText)
                            .font(TimerStyle.footnoteFont)
                            .foregroundStyle(TimerStyle.failure)
                            .accessibilityIdentifier("timer-save-failed")
                    }
                    footnotes
                }
                .padding(.horizontal, TimerStyle.screenPadding)
                .padding(.bottom, TimerStyle.screenPadding)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(TimerStyle.screenBackground.ignoresSafeArea())
        .sheet(isPresented: $model.isPickingCustom) {
            DurationPickerSheet(model: model)
        }
    }

    private var header: some View {
        HStack(spacing: TimerStyle.headerGap) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .resizable()
                    .scaledToFit()
                    .frame(width: TimerStyle.backIconSize, height: TimerStyle.backIconSize)
                    .foregroundStyle(TimerStyle.headerForeground)
                    .frame(width: TimerStyle.minHitTarget, height: TimerStyle.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .accessibilityLabel(model.backLabel)
            .accessibilityIdentifier("timer-back")
            Text(TimerPresenter.title)
                .font(TimerStyle.titleFont)
                .tracking(TimerStyle.titleTracking)
                .foregroundStyle(TimerStyle.headerForeground)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("timer-title")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, TimerStyle.headerInset)
        .frame(minHeight: TimerStyle.headerHeight)
    }

    private var radioList: some View {
        VStack(spacing: 0) {
            ForEach(model.rows) { row in
                TimerOptionRowView(row: row) { model.select(row.option) }
            }
        }
        .background(TimerStyle.listFill)
        .clipShape(RoundedRectangle(cornerRadius: TimerStyle.listCornerRadius, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Timer")
        .accessibilityIdentifier("timer-options")
    }

    private var footnotes: some View {
        VStack(alignment: .leading, spacing: TimerStyle.footnoteGap) {
            ForEach(TimerPresenter.footnotes) { note in
                HStack(alignment: .firstTextBaseline, spacing: TimerStyle.footnoteGap) {
                    Text(note.label)
                        .font(TimerStyle.footnoteLabelFont)
                        .foregroundStyle(TimerStyle.footnoteLabel)
                        .frame(width: TimerStyle.footnoteLabelWidth, alignment: .leading)
                    Text(note.text)
                        .font(TimerStyle.footnoteFont)
                        .foregroundStyle(TimerStyle.footnoteText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(note.identifier)
            }
        }
        .padding(.vertical, TimerStyle.footnoteVerticalPadding)
        .padding(.horizontal, TimerStyle.footnoteHorizontalPadding)
        .overlay(
            RoundedRectangle(cornerRadius: TimerStyle.footnoteCornerRadius, style: .continuous)
                .strokeBorder(TimerStyle.footnoteBorder, lineWidth: TimerStyle.rowDividerHeight)
        )
    }
}

/// One 50 pt radio row: the label, then the 22 pt ring (accent ring and dot when selected). A radio button for
/// assistive technologies: the selected trait plus a "Selected" value.
private struct TimerOptionRowView: View {
    let row: TimerOptionRow
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(row.label)
                    .font(TimerStyle.rowFont(isSelected: row.isSelected))
                    .foregroundStyle(TimerStyle.rowLabel)
                Spacer(minLength: TimerStyle.rowPadding)
                Circle()
                    .fill(TimerStyle.dot(isSelected: row.isSelected))
                    .overlay(
                        Circle().strokeBorder(
                            TimerStyle.ring(isSelected: row.isSelected),
                            lineWidth: TimerStyle.ringWidth
                        )
                    )
                    .frame(width: TimerStyle.ringSize, height: TimerStyle.ringSize)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, TimerStyle.rowPadding)
            .frame(maxWidth: .infinity, minHeight: TimerStyle.rowHeight)
            .msgrPressFill(row.isSelected ? TimerStyle.rowFill(isSelected: true) : nil, in: Rectangle())
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(TimerStyle.rowDivider)
                    .frame(height: TimerStyle.rowDividerHeight)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(MsgrPressStyle(paintsLabel: false))
        .accessibilityLabel(row.label)
        .accessibilityValue(row.accessibilityValue)
        .accessibilityAddTraits(row.isSelected ? .isSelected : [])
        .accessibilityIdentifier(row.identifier)
    }
}

/// Custom time: days, hours, minutes and seconds wheels, bounded 1 second … 4 weeks (`TimerPresenter.parts`).
private struct DurationPickerSheet: View {
    @Bindable var model: TimerModel

    var body: some View {
        VStack(spacing: TimerStyle.screenGap) {
            HStack {
                Button { model.cancelCustom() } label: {
                    Text(TimerPresenter.customCancel)
                        .frame(minHeight: TimerStyle.minHitTarget)
                }
                .buttonStyle(MsgrPressStyle())
                .accessibilityIdentifier("timer-custom-cancel")
                Spacer()
                Text(TimerPresenter.customTitle)
                    .font(TimerStyle.rowFont(isSelected: true))
                    .foregroundStyle(TimerStyle.headerForeground)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button { model.confirmCustom() } label: {
                    Text(TimerPresenter.customConfirm)
                        .foregroundStyle(TimerStyle.pickerActionForeground(isEnabled: model.canConfirmCustom))
                        .frame(minHeight: TimerStyle.minHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(MsgrPressStyle())
                .disabled(!model.canConfirmCustom)
                .accessibilityIdentifier("timer-custom-set")
            }
            .foregroundStyle(TimerStyle.pickerAction)
            HStack(spacing: 0) {
                wheel(.days, value: $model.customParts.days)
                wheel(.hours, value: $model.customParts.hours)
                wheel(.minutes, value: $model.customParts.minutes)
                wheel(.seconds, value: $model.customParts.seconds)
            }
            if !model.canConfirmCustom {
                Text(TimerPresenter.customOutOfBoundsText)
                    .font(TimerStyle.footnoteFont)
                    .foregroundStyle(TimerStyle.failure)
                    .accessibilityIdentifier("timer-custom-out-of-bounds")
            }
        }
        .padding(TimerStyle.screenPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(TimerStyle.screenBackground.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("timer-duration-picker")
        .presentationDetents([.medium])
    }

    private func wheel(_ unit: TimerPresenter.DurationUnit, value: Binding<Int>) -> some View {
        Picker(unit.rawValue, selection: value) {
            ForEach(Array(unit.range), id: \.self) { number in
                Text(TimerPresenter.wheelLabel(number, unit: unit))
                    .foregroundStyle(TimerStyle.rowLabel)
                    .tag(number)
            }
        }
        #if os(iOS)
        .pickerStyle(.wheel)
        #endif
        .frame(maxWidth: .infinity)
        .clipped()
        .accessibilityIdentifier(unit.identifier)
    }
}
