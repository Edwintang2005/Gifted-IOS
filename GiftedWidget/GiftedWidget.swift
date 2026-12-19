//
//  GiftedWidget.swift
//  GiftedWidget
//
//  Countdowns to friends' upcoming occasions, on the home and lock screens. Reads the
//  app's store from the app group (read-only). The app reloads it after each sync; it
//  also refreshes itself just after midnight, when the countdowns change.
//

import SwiftData
import SwiftUI
import WidgetKit

@main
struct GiftedWidgetBundle: WidgetBundle {
    var body: some Widget {
        OccasionsWidget()
    }
}

struct OccasionsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "OccasionsWidget", provider: OccasionProvider()) { entry in
            OccasionsWidgetView(entry: entry)
                .containerBackground(for: .widget) { Color(.systemBackground) }
                .widgetURL(URL(string: "gifted://friends"))
        }
        .configurationDisplayName("Upcoming Occasions")
        .description("Countdowns to friends\u{2019} birthdays and other occasions.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
    }
}

// MARK: - Timeline

nonisolated struct OccasionEntry: TimelineEntry {
    var date: Date
    var occasions: [UpcomingOccasion]

    static let sample = OccasionEntry(date: .now, occasions: [
        UpcomingOccasion(id: "1", recipientOwnerName: "a", title: "Sam\u{2019}s Birthday",
                         date: .now.addingTimeInterval(86_400 * 12), claimedCount: 2),
        UpcomingOccasion(id: "2", recipientOwnerName: "b", title: "Mum\u{2019}s Christmas",
                         date: .now.addingTimeInterval(86_400 * 30), claimedCount: nil),
        UpcomingOccasion(id: "3", recipientOwnerName: "c", title: "Priya\u{2019}s Birthday",
                         date: .now.addingTimeInterval(86_400 * 61), claimedCount: nil),
    ])
}

nonisolated struct OccasionProvider: TimelineProvider {
    func placeholder(in context: Context) -> OccasionEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping (OccasionEntry) -> Void) {
        completion(context.isPreview ? .sample : Self.loadEntry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<OccasionEntry>) -> Void) {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: .now)) ?? .now
        // A minute past midnight, when "in 3 days" becomes "in 2 days".
        completion(Timeline(entries: [Self.loadEntry()], policy: .after(tomorrow.addingTimeInterval(60))))
    }

    static func loadEntry() -> OccasionEntry {
        guard let container = try? GiftedSchema.makeContainer(readOnly: true) else {
            return OccasionEntry(date: .now, occasions: [])
        }
        let me = AppConfig.sharedDefaults?.string(forKey: AppConfig.userRecordNameKey)
        let occasions = UpcomingOccasions.load(from: ModelContext(container), me: me)
        return OccasionEntry(date: .now, occasions: Array(occasions.prefix(3)))
    }
}

// MARK: - Views

struct OccasionsWidgetView: View {
    let entry: OccasionEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryInline:
            if let next = entry.occasions.first {
                Text("\(next.title) \(Occasion.countdown(to: next.date, now: entry.date))")
            } else {
                Text("No upcoming occasions")
            }
        case .accessoryRectangular:
            if let next = entry.occasions.first {
                VStack(alignment: .leading) {
                    Label("Gifted", systemImage: "gift.fill").font(.caption2.weight(.semibold))
                    Text(next.title).font(.headline).lineLimit(1)
                    Text(Occasion.countdown(to: next.date, now: entry.date).capitalizedFirst)
                }
            } else {
                Label("No upcoming occasions", systemImage: "gift")
            }
        case .systemMedium:
            medium
        default:
            small
        }
    }

    private var header: some View {
        Label("Gifted", systemImage: "gift.fill")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.brandGradient)
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            header
            Spacer(minLength: 0)
            if let next = entry.occasions.first {
                Text(next.title)
                    .font(.headline)
                    .foregroundStyle(Color.brandInk)
                    .lineLimit(2)
                Text(Occasion.countdown(to: next.date, now: entry.date).capitalizedFirst)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(Color.brandAccent)
                    .minimumScaleFactor(0.7)
                if let claimed = next.claimedCount {
                    Text("\(claimed) claimed").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                emptyText
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var medium: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            if entry.occasions.isEmpty {
                Spacer(minLength: 0)
                emptyText
                Spacer(minLength: 0)
            } else {
                ForEach(entry.occasions) { occasion in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(occasion.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.brandInk)
                                .lineLimit(1)
                            if let claimed = occasion.claimedCount {
                                Text("Gift circle \u{00B7} \(claimed) claimed")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Text(Occasion.countdown(to: occasion.date, now: entry.date))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.brandAccent)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var emptyText: some View {
        Text("Friends\u{2019} birthdays and occasions show up here.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

private extension String {
    /// "in 3 days" → "In 3 days"
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

#Preview(as: .systemMedium) {
    OccasionsWidget()
} timeline: {
    OccasionEntry.sample
}
