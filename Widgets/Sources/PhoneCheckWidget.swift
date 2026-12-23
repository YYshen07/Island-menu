import ActivityKit
import SwiftUI
import WidgetKit

struct PhoneCheckActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PhoneCheckActivityAttributes.self) { context in
            PhoneCheckSummary(state: context.state)
                .padding(14)
                .widgetURL(IslandLink.openMemory)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    PhoneCheckSummary(state: context.state)
                }
            } compactLeading: {
                Image(systemName: "iphone").foregroundStyle(.mint)
            } compactTrailing: {
                Text("检查手机中").font(.system(size: 12, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.75).foregroundStyle(.mint)
            } minimal: {
                Image(systemName: "iphone").foregroundStyle(.mint).accessibilityLabel("检查手机中")
            }
            .widgetURL(IslandLink.openMemory)
            .keylineTint(.mint)
        }
    }
}

private struct PhoneCheckSummary: View {
    let state: PhoneCheckActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "iphone").font(.system(size: 25)).foregroundStyle(.mint)
            VStack(alignment: .leading, spacing: 3) {
                Text("检查手机中").font(.system(size: 15, weight: .semibold))
                Text(state.detail).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 6)
            Link("查看记忆", destination: IslandLink.openMemory).foregroundStyle(.mint)
        }
        .padding(.vertical, 6)
    }
}
