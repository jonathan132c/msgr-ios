#if DEBUG
    import MsgrDesign
    import MsgrProtocol
    import MsgrStorage
    import MsgrStoriesFeature
    import SwiftUI

    /// Opt-in DEBUG controls expose database facts, never fixture claims about the production path.
    struct UITestStoriesProbeView: View {
        let storiesEnabled: Bool
        @State private var count = "loading"
        @State private var receipt = "idle"

        var body: some View {
            VStack {
                Text(count).accessibilityIdentifier("stories-probe-count")
                Text(receipt).accessibilityIdentifier("stories-probe-receipt")
                // MSGR-23.14-IOS: the composer's last recorded post (`UITestStoryPosts`).
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    Text(UITestStoryPosts.lastPosted).accessibilityIdentifier("stories-probe-posted")
                }
                if UITestLaunchMode.storiesState != nil {
                    HStack {
                        Button { UITestStoriesSource.shared.resume() } label: {
                            Text("Load stories")
                                .frame(minWidth: MsgrMetric.minHitTarget, minHeight: MsgrMetric.minHitTarget)
                        }
                        .accessibilityIdentifier("stories-probe-resume")
                        Button { UITestStoriesSource.shared.fail() } label: {
                            Text("Fail observation")
                                .frame(minWidth: MsgrMetric.minHitTarget, minHeight: MsgrMetric.minHitTarget)
                        }
                        .accessibilityIdentifier("stories-probe-fail")
                    }
                }
                Button("Deliver story") {
                    Task {
                        receipt = "delivering"
                        let environment = AppEnvironment.launch
                        let result = await Task.detached { () -> (Bool, Int?) in
                            guard let database = try? environment.database.database() else { return (false, nil) }
                            let committed = await (try? StoryUITestRelay.deliver(
                                database: database, keychain: environment.keychain,
                                localAci: "00000000-0000-4000-8000-000000000001",
                                authorAci: StoriesFixture.mara, now: AppEnvironment.storyNow()
                            )) ?? false
                            return (committed, try? StoryStore(database: database).records().count)
                        }.value
                        count = result.1.map(String.init) ?? "failed"
                        receipt = result.0 ? "committed" : "failed"
                    }
                }
                .frame(minWidth: MsgrMetric.minHitTarget, minHeight: MsgrMetric.minHitTarget)
                .accessibilityIdentifier("stories-probe-deliver")
            }
            .font(MsgrFont.scaled(MsgrFont.bodyRegular, size: MsgrMetric.captionSize))
            .buttonStyle(MsgrPressStyle())
            .padding(.bottom, MsgrMetric.rowHeight * 2)
            .task(id: storiesEnabled) {
                let environment = AppEnvironment.launch
                let total = await Task.detached {
                    try? StoryStore(database: environment.database.database()).records().count
                }.value
                guard !Task.isCancelled else { return }
                count = total.map(String.init) ?? "failed"
            }
        }
    }
#endif
