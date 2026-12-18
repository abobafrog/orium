import ActivityKit
import SwiftUI
import WidgetKit

@main struct ORIUMActivityBundle: WidgetBundle {
    var body: some Widget { ORIUMConnectionActivity(); ORIUMConnectionWidget() }
}
struct ORIUMConnectionActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for:ConnectionActivityAttributes.self) {context in
            HStack(spacing:14) {
                Image(systemName:"desktopcomputer").font(.title2)
                VStack(alignment:.leading,spacing:4) {
                    Text(context.state.name).font(.headline).lineLimit(1).privacySensitive()
                    Text(context.isStale ? L("Status Needs Refreshing"):context.state.label).font(.caption)
                    if !context.isStale,let metric=context.state.metricLabel {Text(metric).font(.caption.monospacedDigit())}
                    Text(context.state.confirmedAt,style:.time).font(.caption2.monospaced()).foregroundStyle(.secondary)
                }
                Spacer();Text("ORIUM").font(.caption2.weight(.semibold)).tracking(2)
            }.padding(16).foregroundStyle(Color.white)
                .activityBackgroundTint(Color(red:0.07,green:0.08,blue:0.10))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: {context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {Image(systemName:"desktopcomputer").font(.title2)}
                DynamicIslandExpandedRegion(.trailing) {Text("ORIUM").font(.caption.weight(.semibold)).tracking(2)}
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment:.leading,spacing:6) {
                        Text(context.state.name).font(.headline).lineLimit(1).privacySensitive()
                        Text(context.isStale ? L("Status Needs Refreshing"):context.state.label).font(.caption)
                        if !context.isStale,let metric=context.state.metricLabel {Text(metric).font(.caption.monospacedDigit())}
                        HStack {Text(L("Verified"));Text(context.state.confirmedAt,style:.time)}.font(.caption2).foregroundStyle(.secondary)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
            } compactLeading: {
                Image(systemName:"desktopcomputer")
            } compactTrailing: {
                if !context.isStale,let metric=context.state.metricLabel {Text(metric).font(.caption2.monospacedDigit())}else{Image(systemName:context.isStale ? "clock":context.state.live ? "checkmark.shield":"arrow.triangle.2.circlepath")}
            } minimal: {
                Image(systemName:context.isStale ? "clock":"desktopcomputer")
            }.keylineTint(.gray)
        }
    }
}
