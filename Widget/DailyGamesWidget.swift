import WidgetKit
import SwiftUI

// Home-screen widget: today's leaderboard for the group selected in
// the app (App Group defaults), defaulting to the main group. Data
// comes straight from the public board API — no login in the widget.

private let appGroup = "group.com.drewhou.dailygames"
private let apiBase = "https://daily-games-scoreboard.vercel.app/api/state"

struct BoardRow: Identifiable {
    let id: String
    let name: String
    let total: Double
    let played: Bool
}

struct BoardEntry: TimelineEntry {
    let date: Date
    let groupName: String
    let rows: [BoardRow]
    let notPlayed: [String]
    let failed: Bool

    static let placeholder = BoardEntry(
        date: Date(), groupName: "Daily Games",
        rows: [BoardRow(id: "1", name: "—", total: 0, played: false)],
        notPlayed: [], failed: false)
}

private struct StatePayload: Decodable {
    struct GroupInfo: Decodable { let name: String }
    struct Player: Decodable { let id: String; let name: String }
    struct Overall: Decodable {
        struct Today: Decodable {
            struct Total: Decodable { let id: String; let total: Double }
            let totals: [Total]
        }
        let today: Today
    }
    struct Status: Decodable {
        let id: String; let name: String; let playedToday: Bool
    }
    let group: GroupInfo?
    let players: [Player]
    let overall: Overall
    let playerStatus: [Status]?
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> BoardEntry { .placeholder }

    func getSnapshot(in context: Context,
                     completion: @escaping (BoardEntry) -> Void) {
        if context.isPreview { completion(.placeholder); return }
        Task { completion(await fetch()) }
    }

    func getTimeline(in context: Context,
                     completion: @escaping (Timeline<BoardEntry>) -> Void) {
        Task {
            let entry = await fetch()
            let minutes: Double = entry.failed ? 15 : 30
            let next = Date().addingTimeInterval(minutes * 60)
            completion(Timeline(entries: [entry], policy: .after(next)))
        }
    }

    private func fetch() async -> BoardEntry {
        let groupId = UserDefaults(suiteName: appGroup)?
            .string(forKey: "dg-group") ?? "main"
        guard let url = URL(string: "\(apiBase)?group=\(groupId)") else {
            return failedEntry()
        }
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                return failedEntry()
            }
            let payload = try JSONDecoder().decode(StatePayload.self, from: data)
            let names = Dictionary(uniqueKeysWithValues:
                payload.players.map { ($0.id, $0.name) })
            let status = Dictionary(uniqueKeysWithValues:
                (payload.playerStatus ?? []).map { ($0.id, $0) })
            let rows = payload.overall.today.totals.map { total in
                BoardRow(id: total.id,
                         name: names[total.id] ?? total.id,
                         total: total.total,
                         played: status[total.id]?.playedToday
                             ?? (total.total > 0))
            }.sorted { $0.total > $1.total }
            let notPlayed = (payload.playerStatus ?? [])
                .filter { !$0.playedToday }
                .map { $0.name }
            return BoardEntry(date: Date(),
                              groupName: payload.group?.name ?? "Daily Games",
                              rows: rows, notPlayed: notPlayed,
                              failed: false)
        } catch {
            return failedEntry()
        }
    }

    private func failedEntry() -> BoardEntry {
        BoardEntry(date: Date(), groupName: "Daily Games",
                   rows: [], notPlayed: [], failed: true)
    }
}

struct DailyGamesWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: BoardEntry

    private var shownRows: [BoardRow] {
        Array(entry.rows.prefix(family == .systemSmall ? 3 : 5))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text("🏆").font(.caption)
                Text(entry.groupName)
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                Spacer()
                Text("Today").font(.caption2).foregroundStyle(.secondary)
            }
            if entry.failed {
                Spacer()
                Text("Couldn't load scores.\nTap to open the app.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            } else if entry.rows.allSatisfy({ !$0.played }) {
                Spacer()
                Text("Nobody's played yet today.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            } else {
                ForEach(Array(shownRows.enumerated()), id: \.element.id) {
                    index, row in
                    HStack(spacing: 6) {
                        Text("\(index + 1)")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(index == 0 ? .orange : .secondary)
                            .frame(width: 12)
                        Text(row.name)
                            .font(.caption.weight(index == 0 ? .bold : .regular))
                            .lineLimit(1)
                        Spacer()
                        Text(row.played ? format(row.total) : "—")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(row.played ? .primary : .secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            if !entry.failed && !entry.notPlayed.isEmpty {
                Text(family == .systemSmall
                     ? "\(entry.notPlayed.count) haven't played"
                     : "Hasn't played: \(entry.notPlayed.joined(separator: ", "))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(.background, for: .widget)
        .widgetURL(URL(string: "dailygames://board"))
    }

    private func format(_ total: Double) -> String {
        total == total.rounded()
            ? String(Int(total))
            : String(format: "%.1f", total)
    }
}

struct DailyGamesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "DailyGamesWidget", provider: Provider()) {
            DailyGamesWidgetView(entry: $0)
        }
        .configurationDisplayName("Daily Games")
        .description("Today's leaderboard and who still needs to play.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct DailyGamesWidgetBundle: WidgetBundle {
    var body: some Widget { DailyGamesWidget() }
}
