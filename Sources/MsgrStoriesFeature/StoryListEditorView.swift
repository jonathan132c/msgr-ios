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
            // MSGR-11.176-IOS: a fixed band under the header, outside the scroll view, so a long People list can
            // never push the failure off screen.
            if model.saveFailed {
                Text(StoryComposerPresenter.listSaveFailed)
                    .font(Style.errorFont).foregroundStyle(Style.warn)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Metric.canvasSideMargin)
                    .padding(.top, Metric.footerGap)
                    .accessibilityIdentifier("story-list-editor-error")
            }
            ScrollView {
                VStack(spacing: 0) {
                    nameCard
                    peopleCard
                }
            }
        }
        .background(Style.background.ignoresSafeArea())
        // MSGR-11.176-IOS: the editor lists contact names, so it is the sensitive `.storyComposer` screen itself,
        // whoever presents it (a sheet is its own controller, outside the composer's secure container).
        .msgrSensitiveScreen(.storyComposer)
        // MSGR-11.176-IOS: the failure line is inserted, so VoiceOver would not read it by itself; announce it like
        // the composer's postFailed.
        .onChange(of: model.saveFailed) { _, failed in
            if failed {
                AccessibilityNotification.Announcement(StoryComposerPresenter.listSaveFailed).post()
            }
        }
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
            .buttonStyle(MsgrPressStyle())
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
            .buttonStyle(MsgrPressStyle())
            .disabled(!model.canSave)
            .opacity(model.canSave ? 1 : Metric.postDisabledOpacity)
            .accessibilityIdentifier("story-list-editor-save")
        }
        .padding(.horizontal, Metric.cardPadding)
        .frame(minHeight: Metric.headerHeight)
    }

    private var nameCard: some View {
        StoryComposerCard(title: StoryComposerPresenter.listNameLabel) {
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
        StoryComposerCard(title: StoryComposerPresenter.listPeople) {
            if model.peopleFailed {
                peopleErrorRow
                if !model.people.isEmpty {
                    separator
                }
            } else if !model.isLoading, model.people.isEmpty {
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

    private var separator: some View {
        StoryComposerSeparator()
    }

    /// MSGR-11.176-IOS: shown only while the people read failed — a muted "Couldn't load people." and a ≥ 44 pt Retry
    /// that reads them again (the Send to card's groups error row), so a failure never reads as "No one to add yet".
    private var peopleErrorRow: some View {
        HStack(spacing: Metric.rowGap) {
            Text(StoryComposerPresenter.listPeopleUnavailable)
                .font(Style.rowSubtitleFont).foregroundStyle(Style.muted)
                .accessibilityIdentifier("story-list-editor-people-error")
            Spacer(minLength: 0)
            Button {
                Task { await model.load() }
            } label: {
                Text(StoryComposerPresenter.listPeopleRetry).font(Style.rowTitleFont).foregroundStyle(Style.accent)
                    .frame(minWidth: Metric.rowMinHeight, minHeight: Metric.rowMinHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(MsgrPressStyle())
            .disabled(model.isLoading)
            .accessibilityLabel(StoryComposerPresenter.listPeopleRetry)
            .accessibilityIdentifier("story-list-editor-people-retry")
        }
        .padding(.horizontal, Metric.cardPadding)
        .frame(minHeight: Metric.rowMinHeight)
    }

    /// One person; a tap picks or unpicks them.
    private func personRow(_ person: StoryListPerson) -> some View {
        let picked = model.selected.contains(person.id)
        return StoryComposerRadioRow(selected: picked) { model.toggle(person.id) } label: {
            Text(person.name).font(Style.rowTitleFont).foregroundStyle(Style.foreground)
        }
        .accessibilityLabel(person.name)
        .accessibilityIdentifier("story-list-editor-person")
    }
}
