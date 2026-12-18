import SwiftUI
import WidgetKit

private struct ConnectionEntry:TimelineEntry {
    let date:Date
    let snapshot:ConnectionWidgetSnapshot?
}
private struct ConnectionTimeline:TimelineProvider {
    func placeholder(in context:Context)->ConnectionEntry {.init(date:Date(),snapshot:nil)}
    func getSnapshot(in context:Context,completion:@escaping(ConnectionEntry)->Void) {completion(.init(date:Date(),snapshot:context.isPreview ? nil:ConnectionWidgetStore.read()))}
    func getTimeline(in context:Context,completion:@escaping(Timeline<ConnectionEntry>)->Void) {
        let now=Date(),value=ConnectionWidgetStore.read()
        var entries=[ConnectionEntry(date:now,snapshot:value)]
        if let value,value.fresh(at:now){entries.append(.init(date:value.confirmedAt.addingTimeInterval(30),snapshot:value))}
        completion(Timeline(entries:entries,policy:.after(now.addingTimeInterval(900))))
    }
}
private struct ConnectionWidgetView:View {
    let entry:ConnectionEntry
    @Environment(\.widgetFamily) private var family
    private var fresh:Bool {entry.snapshot?.fresh(at:entry.date) ?? false}
    var body:some View {
        Group {
            if family == .accessoryCircular {
                VStack{Image(systemName:fresh ? "checkmark.shield":"desktopcomputer");Text("ORIUM").font(.system(size:8))}
            }else if family == .accessoryInline {
                Label("ORIUM · \(fresh ? L("verified"):L("open"))",systemImage:"desktopcomputer")
            }else {
                VStack(alignment:.leading,spacing:8) {
                    Label("ORIUM",systemImage:"desktopcomputer").font(.headline)
                    if let value=entry.snapshot {
                        Text(value.name).font(.subheadline).lineLimit(1).privacySensitive()
                        Text(fresh ? L("Connection verified"):L("Open to Refresh")).font(.caption)
                        Text(value.confirmedAt,style:.time).font(.caption2).foregroundStyle(.secondary)
                    }else{Text(L("Open Workspace")).font(.caption)}
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
        }.containerBackground(.fill.tertiary,for:.widget)
    }
}
struct ORIUMConnectionWidget:Widget {
    var body:some WidgetConfiguration {
        StaticConfiguration(kind:ConnectionWidgetStore.kind,provider:ConnectionTimeline()){ConnectionWidgetView(entry:$0)}
            .configurationDisplayName(L("ORIUM · Connection"))
            .description(L("Open ORIUM or view the last status snapshot you allowed."))
            .supportedFamilies([.systemSmall,.systemMedium,.accessoryCircular,.accessoryRectangular,.accessoryInline])
    }
}
