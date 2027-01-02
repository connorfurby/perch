import SwiftUI
import WidgetKit

struct Entry: TimelineEntry {
    var date: Date
    var status: Status?
}

struct Provider: TimelineProvider {
    func placeholder(in c: Context) -> Entry { Entry(date: Date(), status: .demo) }
    func getSnapshot(in c: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: Date(), status: c.isPreview ? .demo : Status.load()))
    }
    func getTimeline(in c: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        // AgentsAbove asks for a redraw when something changes; this is only for the clocks.
        completion(Timeline(entries: [Entry(date: Date(), status: Status.load())], policy: .after(Date().addingTimeInterval(900))))
    }
}

struct Sized: View {
    @Environment(\.widgetFamily) private var family
    var entry: Entry
    var body: some View {
        WidgetBody(status: entry.status, size: family == .systemSmall ? .small : family == .systemMedium ? .medium : .large)
            .containerBackground(.background, for: .widget)
            .widgetURL(URL(string: "agentsabove://open"))
    }
}

@main
struct AgentsAboveWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Perch", provider: Provider()) { Sized(entry: $0) }
            .configurationDisplayName("AgentsAbove")
            .description("Your AI chats and how much of each plan is left.")
            .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
