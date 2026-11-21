import MsgrDesign
import SwiftUI

private typealias Style = StoryComposerStyle
private typealias Metric = MsgrStoryComposerMetric

/// The New custom list editor (MSGR-23.16-IOS), opened from the Send to card's New custom list row: Cancel / title /
/// Save, a List name card and a People card of multi-select rows. StoryCompose.dc.html draws no editor artboard, so it
/// reuses the composer's own Send to card styling (card, 13 pt uppercase header, ≥ 48 pt rows under 1 pt lines, 15 pt
/// semibold titles, 20 pt selection ring) — every value through `StoryComposerStyle` / `MsgrStoryComposerMetric`.
struct StoryListEditorView: View {
    @Bindable var model: StoryListEditorModel
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(spacing: 0) {
                    nameCard
                    peopleCard
                    if model.saveFailed {
                        Text(StoryComposerPresenter.listSaveFailed)
                            .font(Style.errorFont).foregroundStyle(Style.warn)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, Metric.canvasSideMargin)
                            .padding(.top, Metric.footerGap)
                            .accessibilityIdentifier("story-list-editor-error")
                    }
                }
            }
        }
        .background(Style.background.ignoresSafeArea())
        .task { await model.load() }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Button(action: onCancel) {
                Text(StoryComposerPresenter.cancel)
                    .font(Style.rowTitleFont).foregroundStyle(Style.foreground)
                    .frame(minWidth: Style.minHitTarget, minHeight: Style.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("story-list-editor-cancel")
            Spacer(minLength: 0)
            Text(StoryComposerPresenter.newList)
                .font(Style.rowTitleFont).foregroundStyle(Style.foreground)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("story-list-editor-title")
            Spacer(minLength: 0)
            Button { Task { await model.save() } } label: {
                Text(StoryComposerPresenter.listSave)
                    .font(Style.rowTitleFont).foregroundStyle(Style.accent)
                    .frame(minWidth: Style.minHitTarget, minHeight: Style.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.canSave)
            .opacity(model.canSave ? 1 : Metric.postDisabledOpacity)
            .accessibilityIdentifier("story-list-editor-save")
        }
        .padding(.horizontal, Metric.cardPadding)
        .frame(minHeight: Metric.headerHeight)
    }

    private var nameCard: some View {
        card(StoryComposerPresenter.listNameLabel) {
            TextField(
                StoryComposerPresenter.listNameLabel,
                text: $model.name,
                prompt: Text(StoryComposerPresenter.listNamePlaceholder).foregroundStyle(Style.muted)
            )
            .font(Style.rowTitleFont).foregroundStyle(Style.foreground)
            .textFieldStyle(.plain)
            .padding(.horizontal, Metric.cardPadding)
            .frame(minHeight: Metric.rowMinHeight)
            .accessibilityLabel(StoryComposerPresenter.listNameLabel)
            .accessibilityIdentifier("story-list-editor-name")
        }
    }

    private var peopleCard: some View {
        card(StoryComposerPresenter.listPeople) {
            if !model.isLoading, model.people.isEmpty {
                Text(StoryComposerPresenter.listNoPeople)
                    .font(Style.rowSubtitleFont).foregroundStyle(Style.muted)
                    .padding(.horizontal, Metric.cardPadding)
                    .frame(maxWidth: .infinity, minHeight: Metric.rowMinHeight, alignment: .leading)
                    .accessibilityIdentifier("story-list-editor-empty")
            }
            ForEach(Array(model.people.enumerated()), id: \.element.id) { index, person in
                if index > 0 {
                    separator
                }
                personRow(person)
            }
        }
    }

    /// One card: the 13 pt uppercase header, a 1 pt line, then `content`.
    private func card(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title.uppercased())
                .font(Style.cardHeaderFont).tracking(Metric.cardHeaderTracking)
                .foregroundStyle(Style.muted)
                .padding(.horizontal, Metric.cardPadding)
                .padding(.top, Metric.cardHeaderTop).padding(.bottom, Metric.cardHeaderBottom)
                .accessibilityAddTraits(.isHeader)
            separator
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Style.surface, in: RoundedRectangle(cornerRadius: Metric.cardRadius))
        .clipShape(RoundedRectangle(cornerRadius: Metric.cardRadius))
        .padding(.horizontal, Metric.canvasSideMargin)
        .padding(.top, Metric.cardTop)
    }

    private var separator: some View {
        Rectangle().fill(Style.line).frame(height: Metric.separator).accessibilityHidden(true)
    }

    /// One person; a tap picks or unpicks them.
    private func personRow(_ person: StoryListPerson) -> some View {
        let picked = model.selected.contains(person.id)
        return Button { model.toggle(person.id) } label: {
            HStack(spacing: Metric.rowGap) {
                Circle()
                    .strokeBorder(picked ? Style.accent : Style.lineStrong, lineWidth: Metric.radioBorder)
                    .frame(width: Metric.radioSize, height: Metric.radioSize)
                    .overlay {
                        if picked {
                            Circle().fill(Style.accent).frame(width: Metric.radioDot, height: Metric.radioDot)
                        }
                    }
                Text(person.name).font(Style.rowTitleFont).foregroundStyle(Style.foreground)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Metric.cardPadding)
            .frame(minHeight: Metric.rowMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(person.name)
        .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("story-list-editor-person")
    }
}
