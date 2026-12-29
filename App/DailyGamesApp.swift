import SwiftUI
import WebKit

@main
struct DailyGamesApp: App {
    var body: some Scene {
        WindowGroup {
            TabView {
                BoardView()
                    .tabItem { Label("Board", systemImage: "list.number") }
                PlayView()
                    .tabItem { Label("Play", systemImage: "gamecontroller") }
            }
        }
    }
}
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
            ShareLink(item: model.caption + "\n" + "https://daily-games-scoreboard.vercel.app") { Text("Share board") }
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

struct PlayView: View {
    @StateObject private var model = WebViewModel()
    private let homeURL = URL(string: "https://daily-games-scoreboard.vercel.app")!

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 24) {
                Button { model.webView?.goBack() } label: {
                    Image(systemName: "chevron.left")
                }.disabled(!model.canGoBack)
                Button { model.webView?.goForward() } label: {
                    Image(systemName: "chevron.right")
                }.disabled(!model.canGoForward)
                Spacer()
                Button { model.webView?.load(URLRequest(url: homeURL)) } label: {
                    Label("Scoreboard", systemImage: "house")
                }
                Spacer()
                Button { model.webView?.reload() } label: {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .font(.body.weight(.semibold))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
            Divider()
            WebView(url: homeURL, model: model)
        }
    }
}

@MainActor
final class WebViewModel: NSObject, ObservableObject, WKUIDelegate, WKNavigationDelegate {
    @Published var canGoBack = false
    @Published var canGoForward = false
    weak var webView: WKWebView?

    private func update() {
        canGoBack = webView?.canGoBack ?? false
        canGoForward = webView?.canGoForward ?? false
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { update() }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { update() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { update() }

    // window.open() / target="_blank" links (the Play buttons) have no
    // new-window UI in a bare WKWebView, so load them in place.
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }
}

struct WebView: UIViewRepresentable {
    let url: URL
    @ObservedObject var model: WebViewModel

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        let v = WKWebView(frame: .zero, configuration: config)
        v.uiDelegate = model
        v.navigationDelegate = model
        v.allowsBackForwardNavigationGestures = true
        model.webView = v
        v.load(URLRequest(url: url))
        return v
    }
    func updateUIView(_ v: WKWebView, context: Context) {}
}
