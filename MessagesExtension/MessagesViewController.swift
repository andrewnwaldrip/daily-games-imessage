import UIKit
import Messages
import SwiftUI

final class MessagesViewController: MSMessagesAppViewController {
    private var hosting: UIHostingController<BoardView>?

    override func viewDidLoad() {
        super.viewDidLoad()
        let view = BoardView { [weak self] caption in self?.sendBoard(caption: caption) }
        let host = UIHostingController(rootView: view)
        addChild(host)
        host.view.frame = self.view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        self.view.addSubview(host.view)
        host.didMove(toParent: self)
        hosting = host
    }

    private func sendBoard(caption: String) {
        guard let conversation = activeConversation else { return }
        let layout = MSMessageTemplateLayout()
        layout.caption = "🏆 Daily Games"
        layout.subcaption = caption
        let message = MSMessage(session: conversation.selectedMessage?.session ?? MSSession())
        message.layout = layout
        message.url = URL(string: "https://daily-games-scoreboard.vercel.app")
        conversation.insert(message) { error in
            if let error { print("insert failed: \(error)") }
        }
        requestPresentationStyle(.compact)
    }
}

// MARK: - API model (subset of /api/state)
struct StateResponse: Decodable {
    struct Player: Decodable { let id: String; let name: String }
    struct Overall: Decodable {
        struct Row: Decodable { let id: String; let name: String; let points: Double; let dailyWins: Int }
        let all: [Row]
    }
    let today: String
    let players: [Player]
    let overall: Overall
}

@MainActor
final class BoardModel: ObservableObject {
    @Published var rows: [StateResponse.Overall.Row] = []
    @Published var status = "Loading…"

    func load() async {
        do {
            let url = URL(string: "https://daily-games-scoreboard.vercel.app/api/state")!
            let (data, _) = try await URLSession.shared.data(from: url)
            let state = try JSONDecoder().decode(StateResponse.self, from: data)
            rows = state.overall.all
            status = state.today
        } catch {
            status = "Couldn't load the board. Pull to retry."
        }
    }

    var caption: String {
        rows.prefix(3).map { "\($0.name) \(Int($0.points))" }.joined(separator: " · ")
    }
}

struct BoardView: View {
    @StateObject private var model = BoardModel()
    let onSend: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("🏆 Daily Games").font(.title3.bold())
                Spacer()
                Text(model.status).foregroundStyle(.secondary).font(.caption)
            }
            ForEach(Array(model.rows.enumerated()), id: \.element.id) { i, row in
                HStack {
                    Text("\(i + 1)").foregroundStyle(.secondary).frame(width: 24)
                    Text(row.name).bold()
                    if i == 0 && row.points > 0 { Text("👑") }
                    Spacer()
                    Text("\(Int(row.points))").bold().foregroundStyle(.yellow)
                }
            }
            Button("Send board to chat") { onSend(model.caption) }
                .buttonStyle(.borderedProminent)
                .frame(maxWidth: .infinity)
            Link("Log scores on the site",
                 destination: URL(string: "https://daily-games-scoreboard.vercel.app")!)
                .font(.footnote)
        }
        .padding()
        .task { await model.load() }
        .refreshable { await model.load() }
    }
}
