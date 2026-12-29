import SwiftUI
import WebKit

private let scoreboardURL = URL(string: "https://daily-games-scoreboard.vercel.app")!
private let gameOrder = ["krillion", "umps", "wordle"]

@main
struct DailyGamesApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

struct ContentView: View {
    @State private var tab = 0
    @State private var playingGame: ScorePrompt?
    @State private var promptGame: ScorePrompt?
    @StateObject private var board = BoardModel()
    @StateObject private var web = WebViewModel()

    var body: some View {
        TabView(selection: $tab) {
            BoardView(model: board, web: web) { game in
                web.open(game: game)
                playingGame = ScorePrompt(game: game)
            }
            .tabItem { Label("Board", systemImage: "list.number") }
            .tag(0)

            LoginView(board: board, web: web)
            .tabItem { Label("Login", systemImage: "person.crop.circle") }
            .tag(1)
        }
        .tint(.indigo)
        .fullScreenCover(item: $playingGame, onDismiss: {
            if let game = web.lastPlayedGame {
                web.lastPlayedGame = nil
                promptGame = ScorePrompt(game: game)
            }
        }) { playing in
            GameView(model: web, game: playing.game)
        }
        .sheet(item: $promptGame) { prompt in
            ScoreSheet(game: prompt.game, model: web) {
                Task { await board.load() }
            }
            .presentationDetents([.medium])
        }
    }
}

// MARK: - Data

struct StateResponse: Decodable {
    struct GameInfo: Decodable {
        let name: String
        let url: String
        let max: Double?
        let lowerWins: Bool
    }
    struct Player: Decodable { let id: String; let name: String; let hasPin: Bool? }
    struct Me: Decodable { let id: String; let name: String }
    struct Score: Decodable {
        let id: String
        let playerId: String
        let game: String
        let score: Double?
    }
    struct Overall: Decodable {
        struct Row: Decodable {
            let id: String
            let name: String
            let points: Double
            let dailyWins: Int
            let daysPlayed: Int
        }
        struct Today: Decodable {
            struct Total: Decodable { let id: String; let total: Double }
            let totals: [Total]
            let winnerIds: [String]
        }
        let today: Today
        let all: [Row]
        let d30: [Row]
        let d7: [Row]
    }
    let today: String
    let me: Me?
    let games: [String: GameInfo]
    let players: [Player]
    let todayScores: [Score]
    let overall: Overall
}

@MainActor
final class BoardModel: ObservableObject {
    @Published var state: StateResponse?
    @Published var loadFailed = false

    func load() async {
        do {
            let url = scoreboardURL.appendingPathComponent("api/state")
            let (data, _) = try await URLSession.shared.data(from: url)
            state = try JSONDecoder().decode(StateResponse.self, from: data)
            loadFailed = false
        } catch {
            if state == nil { loadFailed = true }
        }
    }

    var games: [(key: String, info: StateResponse.GameInfo)] {
        guard let state else { return [] }
        return gameOrder.compactMap { key in
            state.games[key].map { (key, $0) }
        }
    }

    func name(of playerId: String) -> String {
        state?.players.first { $0.id == playerId }?.name ?? playerId
    }

    func scores(for game: String) -> [StateResponse.Score] {
        (state?.todayScores ?? [])
            .filter { $0.game == game && $0.score != nil }
            .sorted { ($0.score ?? 0) > ($1.score ?? 0) }
    }

    func summary(for game: String) -> String {
        let list = scores(for: game)
        guard !list.isEmpty else { return "No scores yet today" }
        return list.map { "\(name(of: $0.playerId)) \(formatScore(game: game, score: $0.score ?? 0))" }
            .joined(separator: " · ")
    }

    var dateLabel: String {
        guard let today = state?.today else { return "Today" }
        let parser = DateFormatter()
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: today) else { return today }
        return date.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }

    var shareText: String {
        guard let state else { return scoreboardURL.absoluteString }
        let top = state.overall.all.prefix(3)
            .map { "\($0.name) \(Int($0.points))" }
            .joined(separator: " · ")
        return "Daily Games — \(top)\n\(scoreboardURL.absoluteString)"
    }
}

func formatScore(game: String, score: Double) -> String {
    switch game {
    case "wordle": return score >= 7 ? "X/6" : "\(Int(score))/6"
    case "umps": return String(format: "%.2f/50", score)
    case "krillion": return "\(Int(score))/700"
    default: return "\(score)"
    }
}

func gameIcon(_ game: String) -> String {
    switch game {
    case "krillion": return "mountain.2.fill"
    case "umps": return "baseball.fill"
    case "wordle": return "square.grid.3x3.fill"
    default: return "gamecontroller.fill"
    }
}

func gameName(_ game: String) -> String {
    switch game {
    case "krillion": return "Krillion"
    case "umps": return "Ump's Count"
    case "wordle": return "Wordle"
    default: return game
    }
}

// MARK: - Board

struct BoardView: View {
    @ObservedObject var model: BoardModel
    @ObservedObject var web: WebViewModel
    let play: (String) -> Void
    @State private var range = "all"
    @State private var showLog = false

    private func rows(_ state: StateResponse) -> [StateResponse.Overall.Row] {
        switch range {
        case "d7": return state.overall.d7
        case "d30": return state.overall.d30
        default: return state.overall.all
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let state = model.state {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(model.dateLabel)
                                    .font(.title2.weight(.bold))
                                Text("Play all three. Highest points wins the day.")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }

                            Button { showLog = true } label: {
                                Label("Log scores", systemImage: "square.and.pencil")
                                    .font(.headline).frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)

                            VStack(alignment: .leading, spacing: 10) {
                                Text("Games").font(.headline)
                                ForEach(model.games, id: \.key) { game in
                                    Button { play(game.key) } label: {
                                        HStack(spacing: 12) {
                                            Image(systemName: gameIcon(game.key))
                                                .font(.title3).foregroundStyle(.indigo).frame(width: 32)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(game.info.name).font(.body.weight(.semibold)).foregroundStyle(.primary)
                                                Text(model.summary(for: game.key))
                                                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                                            }
                                            Spacer()
                                            Image(systemName: "chevron.right")
                                                .font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                                        }
                                        .padding(14).contentShape(Rectangle())
                                        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
                                    }
                                    .buttonStyle(.plain)
                                }
                                Text("Tap a game to play. Log in once on the Login tab with your PIN.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }

                            // Daily leaderboard — always visible
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Today's leaderboard").font(.headline)
                                let totals = state.overall.today.totals.sorted { $0.total > $1.total }
                                if totals.allSatisfy({ $0.total == 0 }) {
                                    Text("No scores yet today. Be first.")
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                                ForEach(Array(totals.enumerated()), id: \.element.id) { i, t in
                                    HStack(spacing: 12) {
                                        Text("\(i + 1)").foregroundStyle(.secondary)
                                            .frame(width: 20).monospacedDigit()
                                        Text(model.name(of: t.id)).fontWeight(i == 0 && t.total > 0 ? .bold : .regular)
                                        if state.overall.today.winnerIds.contains(t.id) && t.total > 0 {
                                            Image(systemName: "trophy.fill").foregroundStyle(.yellow).font(.footnote)
                                        }
                                        Spacer()
                                        Text("\(Int(t.total)) pts").fontWeight(.semibold).monospacedDigit()
                                    }
                                    if i < totals.count - 1 { Divider() }
                                }
                            }
                            .padding(16)
                            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))

                            VStack(alignment: .leading, spacing: 10) {
                                Text("Standings").font(.headline)
                                Picker("Range", selection: $range) {
                                    Text("7 days").tag("d7")
                                    Text("30 days").tag("d30")
                                    Text("All time").tag("all")
                                }
                                .pickerStyle(.segmented)
                                ForEach(Array(rows(state).enumerated()), id: \.element.id) { i, row in
                                    HStack(spacing: 12) {
                                        Text("\(i + 1)").foregroundStyle(.secondary).frame(width: 20).monospacedDigit()
                                        Text(String(row.name.prefix(1)))
                                            .font(.subheadline.weight(.semibold))
                                            .frame(width: 32, height: 32)
                                            .background(.quaternary, in: Circle())
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(row.name).fontWeight(.semibold)
                                            Text("\(row.dailyWins) daily wins · \(row.daysPlayed) days played")
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text("\(Int(row.points))").font(.title3.weight(.bold)).monospacedDigit()
                                    }
                                    if i < rows(state).count - 1 { Divider() }
                                }
                            }
                            .padding(16)
                            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
                        }
                        .padding(16)
                    }
                } else if model.loadFailed {
                    ContentUnavailableView {
                        Label("Couldn't load the board", systemImage: "wifi.slash")
                    } description: {
                        Text("Check your connection and try again.")
                    } actions: {
                        Button("Retry") { Task { await model.load() } }.buttonStyle(.borderedProminent)
                    }
                } else {
                    ProgressView("Loading…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle("Daily Games")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: model.shareText) { Image(systemName: "square.and.arrow.up") }
                        .accessibilityLabel("Share board")
                }
            }
            .task { await model.load() }
            .refreshable { await model.load() }
            .sheet(isPresented: $showLog) {
                LogScoresSheet(web: web) { Task { await model.load() } }
                    .presentationDetents([.large])
            }
        }
    }
}

struct LogScoresSheet: View {
    @ObservedObject var web: WebViewModel
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var krillion = ""
    @State private var umps = ""
    @State private var wordle = 0 // 0 = skip, 1-6, 7 = X
    @State private var saving = false
    @State private var status: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Krillion (out of 700)") {
                    TextField("270", text: $krillion).keyboardType(.numberPad)
                }
                Section("Ump's Count (out of 50)") {
                    TextField("47.04", text: $umps).keyboardType(.decimalPad)
                }
                Section("Wordle") {
                    Picker("Guesses", selection: $wordle) {
                        Text("Skip").tag(0)
                        ForEach(1...6, id: \.self) { Text("\($0)").tag($0) }
                        Text("X").tag(7)
                    }.pickerStyle(.segmented)
                }
                if let status { Section { Text(status).foregroundStyle(.secondary) } }
                Section {
                    Button { save() } label: {
                        if saving { ProgressView().frame(maxWidth: .infinity) }
                        else { Text("Save scores").font(.headline).frame(maxWidth: .infinity) }
                    }
                    .disabled(saving || (krillion.isEmpty && umps.isEmpty && wordle == 0))
                } footer: {
                    Text("Leave a game blank to skip it. Uses your PIN login from the Login tab.")
                }
            }
            .navigationTitle("Log scores")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func save() {
        saving = true; status = nil
        Task {
            var done: [String] = []
            do {
                if let v = Double(krillion) { try await web.submitScore(game: "krillion", score: v); done.append("Krillion") }
                if let v = Double(umps.replacingOccurrences(of: ",", with: ".")) { try await web.submitScore(game: "umps", score: v); done.append("Ump's Count") }
                if wordle > 0 { try await web.submitScore(game: "wordle", score: Double(wordle)); done.append("Wordle") }
                status = "Saved: " + done.joined(separator: ", ")
                onSaved()
                try? await Task.sleep(nanoseconds: 700_000_000)
                dismiss()
            } catch {
                status = (error as? ScoreError)?.message ?? "Couldn't save. Log in with your PIN on the Login tab, then try again."
            }
            saving = false
        }
    }
}

// MARK: - Game + Login

struct ScorePrompt: Identifiable {
    let game: String
    var id: String { game }
}

struct GameView: View {
    @ObservedObject var model: WebViewModel
    let game: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 20) {
                Button { dismiss() } label: { Image(systemName: "xmark") }
                    .accessibilityLabel("Close game")
                Button { model.webView.goBack() } label: { Image(systemName: "chevron.left") }
                    .disabled(!model.canGoBack).accessibilityLabel("Back")
                Button { model.webView.goForward() } label: { Image(systemName: "chevron.right") }
                    .disabled(!model.canGoForward).accessibilityLabel("Forward")
                Spacer()
                Text(model.pageLabel).font(.subheadline.weight(.semibold)).lineLimit(1)
                Spacer()
                Button { model.webView.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Reload")
            }
            .font(.body.weight(.semibold))
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.bar)
            Divider()
            WebView(model: model)
        }
    }
}

struct LoginView: View {
    @ObservedObject var board: BoardModel
    @ObservedObject var web: WebViewModel
    @State private var selectedPlayer = ""
    @State private var pin = ""
    @State private var busy = false
    @State private var error: String?
    @State private var loggedInName: String?

    var body: some View {
        NavigationStack {
            Form {
                if let name = loggedInName ?? board.state?.me?.name {
                    Section {
                        Label("Playing as \(name)", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Button("Log out", role: .destructive) { logout() }.disabled(busy)
                    }
                } else {
                    Section("Who are you?") {
                        ForEach(board.state?.players ?? [], id: \.id) { player in
                            Button {
                                selectedPlayer = player.id
                            } label: {
                                HStack {
                                    Text(player.name).foregroundStyle(.primary)
                                    if player.hasPin == true {
                                        Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if selectedPlayer == player.id {
                                        Image(systemName: "checkmark").foregroundStyle(.indigo).fontWeight(.semibold)
                                    }
                                }
                            }
                        }
                    }
                    Section {
                        SecureField("PIN (4-6 digits)", text: $pin)
                            .keyboardType(.numberPad)
                            .textContentType(.password)
                    } footer: {
                        Text("First login sets your PIN.")
                    }
                    if let error { Section { Text(error).foregroundStyle(.red) } }
                    Section {
                        Button { login() } label: {
                            if busy { ProgressView().frame(maxWidth: .infinity) }
                            else { Text("Log in").font(.headline).frame(maxWidth: .infinity) }
                        }
                        .disabled(busy || selectedPlayer.isEmpty || pin.count < 4)
                    }
                }
            }
            .navigationTitle("Login")
            .task {
                await web.syncCookies()
                await board.load()
                if selectedPlayer.isEmpty { selectedPlayer = board.state?.players.first?.id ?? "" }
            }
        }
    }

    private func login() {
        busy = true; error = nil
        Task {
            do {
                loggedInName = try await web.login(playerId: selectedPlayer, pin: pin)
                pin = ""
                await board.load()
            } catch {
                self.error = (error as? ScoreError)?.message ?? "Couldn't log in. Try again."
            }
            busy = false
        }
    }

    private func logout() {
        busy = true; error = nil
        Task {
            await web.logout()
            loggedInName = nil
            await board.load()
            busy = false
        }
    }
}

struct ScoreSheet: View {
    let game: String
    @ObservedObject var model: WebViewModel
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var wordlePick = 4
    @State private var saving = false
    @State private var saved = false
    @State private var error: String?
    @FocusState private var focused: Bool

    private var score: Double? {
        if game == "wordle" { return Double(wordlePick) }
        return Double(text.replacingOccurrences(of: ",", with: "."))
    }

    private var hint: String {
        switch game {
        case "krillion": return "Your score out of 700."
        case "umps": return "Your score out of 50, like 47.04."
        case "wordle": return "How many guesses? X means you didn't get it."
        default: return "Your score."
        }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                if saved {
                    Label("Saved", systemImage: "checkmark.circle.fill")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.green)
                    Text("Your \(gameName(game)) score is on the board.")
                        .foregroundStyle(.secondary)
                    Button("Done") { dismiss() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .frame(maxWidth: .infinity)
                } else {
                    Text(hint + " Already logged it? Tap Not yet.").foregroundStyle(.secondary)

                    if game == "wordle" {
                        Picker("Guesses", selection: $wordlePick) {
                            ForEach(1...6, id: \.self) { Text("\($0)").tag($0) }
                            Text("X").tag(7)
                        }
                        .pickerStyle(.segmented)
                    } else {
                        TextField(game == "umps" ? "47.04" : "270", text: $text)
                            .keyboardType(.decimalPad)
                            .font(.largeTitle.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .padding(.vertical, 12)
                            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                            .focused($focused)
                    }

                    if let error {
                        Text(error)
                            .font(.subheadline)
                            .foregroundStyle(.red)
                    }

                    Button {
                        save()
                    } label: {
                        if saving {
                            ProgressView().frame(maxWidth: .infinity)
                        } else {
                            Text("Save score").frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(saving || score == nil)

                    Button("Not yet") { dismiss() }
                        .frame(maxWidth: .infinity)
                }
                Spacer()
            }
            .padding()
            .navigationTitle("Log \(gameName(game))")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { if game != "wordle" { focused = true } }
        }
    }

    private func save() {
        guard let score else { return }
        saving = true
        error = nil
        Task {
            do {
                try await model.submitScore(game: game, score: score)
                saved = true
                onSaved()
                model.webView.reload()
            } catch {
                self.error = (error as? ScoreError)?.message
                    ?? "Couldn't save. Make sure you're logged in on the Login tab, then try again."
            }
            saving = false
        }
    }
}

struct ScoreError: Error {
    let message: String
}

// MARK: - Web view

@MainActor
final class WebViewModel: NSObject, ObservableObject, WKUIDelegate, WKNavigationDelegate {
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var pageLabel = "Scoreboard"
    var lastPlayedGame: String?

    let webView: WKWebView
    private var pendingGame: String?

    override init() {
        let config = WKWebViewConfiguration()
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.uiDelegate = self
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.load(URLRequest(url: scoreboardURL))
    }

    private static let gameURLs: [String: URL] = [
        "krillion": URL(string: "https://krillion.io")!,
        "umps": URL(string: "https://umpscount.com")!,
        "wordle": URL(string: "https://www.nytimes.com/games/wordle/index.html")!,
    ]

    func open(game: String) {
        guard let url = Self.gameURLs[game] else { return }
        pendingGame = game
        lastPlayedGame = game
        webView.load(URLRequest(url: url))
    }

    private func game(for url: URL) -> String? {
        let host = url.host()?.lowercased() ?? ""
        if host.contains("krillion") { return "krillion" }
        if host.contains("umpscount") { return "umps" }
        if host.contains("nytimes") && url.path.contains("wordle") { return "wordle" }
        return nil
    }

    private func isScoreboard(_ url: URL) -> Bool {
        url.host()?.lowercased() == scoreboardURL.host()?.lowercased()
    }

    private func handle(url: URL?) {
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        guard let url else { return }
        if let game = game(for: url) {
            pendingGame = game
            pageLabel = gameName(game)
        } else if isScoreboard(url) {
            pageLabel = "Scoreboard"
            pendingGame = nil
        } else {
            pageLabel = url.host() ?? "Web"
        }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        handle(url: webView.url)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        handle(url: webView.url)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handle(url: webView.url)
    }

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

    /// Saves through the scoreboard page itself so the PIN login session
    /// in the web view is used. Two steps, same as the site: read-batch
    /// issues a signed preview token, submit-batch confirms the score.
    private func ensureScoreboard() async {
        if webView.url.map({ !isScoreboard($0) }) ?? true {
            webView.load(URLRequest(url: scoreboardURL))
            for _ in 0..<50 {
                try? await Task.sleep(nanoseconds: 200_000_000)
                if !webView.isLoading, let u = webView.url, isScoreboard(u) { break }
            }
        }
    }

    func syncCookies() async {
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        for cookie in cookies { HTTPCookieStorage.shared.setCookie(cookie) }
    }

    func login(playerId: String, pin: String) async throws -> String {
        await ensureScoreboard()
        let js = """
        const r = await fetch('/api/login', {
          method: 'POST',
          headers: {'Content-Type': 'application/json'},
          body: JSON.stringify({playerId: playerId, pin: pin})
        });
        const j = await r.json().catch(() => ({}));
        if (!r.ok) return JSON.stringify({ok: false, error: j.error || 'Log in failed'});
        return JSON.stringify({ok: true, name: j.me && j.me.name});
        """
        let raw = try await webView.callAsyncJavaScript(
            js, arguments: ["playerId": playerId, "pin": pin], in: nil, contentWorld: .page)
        guard let text = raw as? String, let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw ScoreError(message: "Couldn't log in. Try again.") }
        guard json["ok"] as? Bool == true else {
            throw ScoreError(message: json["error"] as? String ?? "Couldn't log in.")
        }
        await syncCookies()
        return json["name"] as? String ?? playerId
    }

    func logout() async {
        await ensureScoreboard()
        _ = try? await webView.callAsyncJavaScript(
            "await fetch('/api/logout', {method: 'POST', headers: {'Content-Type': 'application/json'}, body: '{}'}); return true;",
            arguments: [:], in: nil, contentWorld: .page)
        if let cookies = HTTPCookieStorage.shared.cookies(for: scoreboardURL) {
            for cookie in cookies { HTTPCookieStorage.shared.deleteCookie(cookie) }
        }
    }

    func submitScore(game: String, score: Double) async throws {
        await ensureScoreboard()
        let js = """
        const read = await fetch('/api/read-batch', {
          method: 'POST',
          headers: {'Content-Type': 'application/json'},
          body: JSON.stringify({items: [{type: 'share-text', text: game, game: game}]})
        });
        const readJson = await read.json().catch(() => ({}));
        if (!read.ok) return JSON.stringify({ok: false, error: readJson.error || 'Log in first'});
        const token = readJson.results && readJson.results[0] && readJson.results[0].token;
        if (!token) return JSON.stringify({ok: false, error: 'Could not start the save. Try again.'});
        const submit = await fetch('/api/submit-batch', {
          method: 'POST',
          headers: {'Content-Type': 'application/json'},
          body: JSON.stringify({items: [{token: token, game: game, manualScore: score}]})
        });
        const submitJson = await submit.json().catch(() => ({}));
        if (!submit.ok) return JSON.stringify({ok: false, error: submitJson.error || 'Save failed'});
        const result = submitJson.results && submitJson.results[0];
        if (!result || !result.ok) return JSON.stringify({ok: false, error: (result && result.error) || 'Save failed'});
        return JSON.stringify({ok: true});
        """
        let raw = try await webView.callAsyncJavaScript(
            js,
            arguments: ["game": game, "score": score],
            in: nil,
            contentWorld: .page
        )
        guard let text = raw as? String,
              let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw ScoreError(message: "Couldn't save. Try again.")
        }
        if json["ok"] as? Bool != true {
            let message = json["error"] as? String ?? "Couldn't save."
            throw ScoreError(message: message == "Log in first"
                ? "Log in with your PIN on the Login tab first, then save."
                : message)
        }
    }
}

struct WebView: UIViewRepresentable {
    @ObservedObject var model: WebViewModel

    func makeUIView(context: Context) -> WKWebView { model.webView }

    func updateUIView(_ view: WKWebView, context: Context) {}
}
