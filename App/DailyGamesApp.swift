import SwiftUI
import UIKit
import WebKit
import AuthenticationServices
import PhotosUI
import StoreKit
import SafariServices
import UserNotifications
import WidgetKit

private let scoreboardURL = URL(string: "https://daily-games-scoreboard.vercel.app")!
private let gameOrder = ["krillion", "umps", "wordle"]


// MARK: - Push notifications
// Chat messages, score logs, and the evening hasn't-played reminder.
// Permission is asked from the Login tab toggle (in context, after
// sign-in), never cold at launch. The device token is uploaded tied to
// the signed-in player; the server sends via APNs.
@MainActor
final class PushManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = PushManager()
    @Published var authorization: UNAuthorizationStatus = .notDetermined
    /// Set when a notification is tapped; ContentView routes the tab.
    @Published var requestedTab: Int?
    @Published var requestedGroupId: String?
    private var deviceToken: String? {
        get { UserDefaults.standard.string(forKey: "dg-push-token") }
        set { UserDefaults.standard.set(newValue, forKey: "dg-push-token") }
    }
    var isEnabled: Bool { authorization == .authorized || authorization == .provisional }

    func refreshStatus() async {
        authorization = await UNUserNotificationCenter.current()
            .notificationSettings().authorizationStatus
        if isEnabled { UIApplication.shared.registerForRemoteNotifications() }
    }
    func requestPermission() async {
        let granted = (try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        await refreshStatus()
        if granted { UIApplication.shared.registerForRemoteNotifications() }
    }
    func didRegister(tokenData: Data) {
        deviceToken = tokenData.map { String(format: "%02x", $0) }.joined()
        Task { await uploadToken() }
    }
    /// Upload (or re-upload after sign-in) the token for the current
    /// session. Safe to call repeatedly; server upserts.
    func uploadToken() async {
        guard isEnabled, let token = deviceToken else { return }
        await post(path: "api/push/register", token: token)
    }
    func unregister() async {
        guard let token = deviceToken else { return }
        await post(path: "api/push/unregister", token: token)
    }
    private func post(path: String, token: String) async {
        var request = URLRequest(url: scoreboardURL.appendingPathComponent(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["token": token])
        _ = try? await URLSession.shared.data(for: request)
    }
    // Show banners even while the app is open (chat/score from the boys).
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions { [.banner, .sound] }
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        let type = info["type"] as? String
        let groupId = info["groupId"] as? String
        await MainActor.run {
            requestedGroupId = groupId
            requestedTab = (type == "chat") ? 1 : 0
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = PushManager.shared
        Task { await PushManager.shared.refreshStatus() }
        return true
    }
    func application(_ application: UIApplication,
                     didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in PushManager.shared.didRegister(tokenData: deviceToken) }
    }
    func application(_ application: UIApplication,
                     didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Simulator / no push capability yet — app works without it.
    }
}

@main
struct DailyGamesApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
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
    @ObservedObject private var push = PushManager.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $tab) {
            BoardView(model: board, web: web) { game in
                let info = board.state?.games[game]
                web.open(game: game, name: info?.name ?? gameName(game),
                         url: info.flatMap { URL(string: $0.url) })
                playingGame = ScorePrompt(game: game)
            }
            .tabItem { Label("Board", systemImage: "list.number") }
            .tag(0)

            ChatView(board: board, web: web)
            .tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right.fill") }
            .tag(1)

            LoginView(board: board, web: web)
            .tabItem { Label("Login", systemImage: "person.crop.circle") }
            .tag(2)
        }
        .tint(.indigo)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
        .task {
            await board.load()
            if board.state?.me != nil { await push.uploadToken() }
        }
        .onChange(of: push.requestedTab) { _, newTab in
            guard let newTab else { return }
            if let gid = push.requestedGroupId { board.selectGroup(gid) }
            tab = newTab
            push.requestedTab = nil
            push.requestedGroupId = nil
            Task { await board.load() }
        }
        .fullScreenCover(item: $playingGame, onDismiss: {
            if let game = web.lastPlayedGame {
                web.lastPlayedGame = nil
                promptGame = ScorePrompt(game: game)
            }
        }) { playing in
            GameView(model: web, game: playing.game)
        }
        .onOpenURL { url in
            // dailygames:// fallback scheme (dailygames://join/CODE)
            handle(url: url)
        }
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
            // Universal link: shared https link tapped in iMessage etc.
            // opens the app; /join/CODE carries a group invite.
            if let url = activity.webpageURL { handle(url: url) }
            else { tab = 0; Task { await board.load() } }
        }
        .sheet(item: $promptGame) { prompt in
            ScoreSheet(game: prompt.game, name: board.state?.games[prompt.game]?.name ?? gameName(prompt.game),
                       groupId: board.selectedGroupId, model: web) {
                Task { await board.load() }
            }
            .presentationDetents([.medium])
        }
    }

    private func handle(url: URL) {
        guard let code = Self.inviteCode(from: url) else {
            tab = 0
            Task { await board.load() }
            return
        }
        board.setPendingInvite(code)
        Task {
            await web.syncCookies()
            await board.load()
            if board.state?.me != nil {
                do {
                    let id = try await web.joinGroup(code: code)
                    board.clearPendingInvite()
                    board.selectGroup(id)
                    tab = 0
                    return
                } catch { /* fall through to login; invite stays pending */ }
            }
            tab = 2 // Login: invite auto-joins after Apple sign-in
        }
    }

    static func inviteCode(from url: URL) -> String? {
        let parts = url.pathComponents.filter { $0 != "/" }
        if let i = parts.firstIndex(of: "join"), i + 1 < parts.count {
            return parts[i + 1].uppercased()
        }
        if url.host()?.lowercased() == "join", let first = parts.first {
            return first.uppercased()
        }
        if let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let v = comps.queryItems?.first(where: { $0.name == "join" })?.value, !v.isEmpty {
            return v.uppercased()
        }
        return nil
    }
}

// MARK: - Data

struct StateResponse: Decodable {
    struct GameInfo: Decodable {
        let name: String
        let url: String
        let max: Double?
        let lowerWins: Bool
        let custom: Bool?
    }
    struct Player: Decodable { let id: String; let name: String; let appleLinked: Bool?; let avatar: String? }
    struct Me: Decodable { let id: String; let name: String; let admin: Bool?; let avatar: String?; let appleLinked: Bool? }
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
            // Per-user logging streak (consecutive days with >=1 score;
            // today or yesterday keeps it alive). Optional for safety.
            let streak: Int?
            let longestStreak: Int?
            let streakAtRisk: Bool?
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
    struct GroupInfo: Decodable, Identifiable {
        struct GroupGame: Decodable { let id: String; let name: String; let url: String
            let max: Double?; let lowerWins: Bool; let custom: Bool? }
        let id: String; let name: String; let ownerId: String
        let memberCount: Int; let isMember: Bool; let isOwner: Bool
        let code: String?; let inviteUrl: String?; let games: [GroupGame]; let standingsResetAt: String?
        let archived: Bool?; let removedGames: [GroupGame]?
    }
    let today: String
    let me: Me?
    let group: GroupInfo?
    let groups: [GroupInfo]?
    let games: [String: GameInfo]
    let players: [Player]
    let todayScores: [Score]
    let overall: Overall
}

@MainActor
final class BoardModel: ObservableObject {
    @Published var state: StateResponse?
    @Published var loadFailed = false
    @Published var selectedGroupId: String =
        UserDefaults.standard.string(forKey: "dg-group") ?? "main"
    /// Invite code from a tapped /join/CODE link, held through Apple
    /// sign-in + name setup, then auto-joined. Persisted so killing the
    /// app mid-signup doesn't lose the invite.
    @Published var pendingInviteCode: String? =
        UserDefaults.standard.string(forKey: "dg-pending-invite")

    func setPendingInvite(_ code: String) {
        pendingInviteCode = code
        UserDefaults.standard.set(code, forKey: "dg-pending-invite")
    }
    func clearPendingInvite() {
        pendingInviteCode = nil
        UserDefaults.standard.removeObject(forKey: "dg-pending-invite")
    }

    func selectGroup(_ id: String) {
        selectedGroupId = id
        UserDefaults.standard.set(id, forKey: "dg-group")
        // Widget reads the selected group from the App Group.
        UserDefaults(suiteName: "group.com.drewhou.dailygames")?
            .set(id, forKey: "dg-group")
        WidgetCenter.shared.reloadAllTimelines()
        Task { await load() }
    }

    func load() async {
        do {
            var comps = URLComponents(url: scoreboardURL.appendingPathComponent("api/state"),
                                      resolvingAgainstBaseURL: false)!
            comps.queryItems = [URLQueryItem(name: "group", value: selectedGroupId)]
            let url = comps.url!
            let (data, _) = try await URLSession.shared.data(from: url)
            state = try JSONDecoder().decode(StateResponse.self, from: data)
            loadFailed = false
            UserDefaults(suiteName: "group.com.drewhou.dailygames")?
                .set(selectedGroupId, forKey: "dg-group")
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            if state == nil { loadFailed = true }
        }
    }

    var games: [(key: String, info: StateResponse.GameInfo)] {
        guard let state else { return [] }
        // Group lineup order from the server — including an empty lineup
        // (owner removed every game), which must not fall back to built-ins.
        if let group = state.group {
            return group.games.compactMap { g in state.games[g.id].map { (g.id, $0) } }
        }
        return gameOrder.compactMap { key in state.games[key].map { (key, $0) } }
    }

    func avatar(of playerId: String) -> String? {
        state?.players.first { $0.id == playerId }?.avatar
    }
    func name(of playerId: String) -> String {
        state?.players.first { $0.id == playerId }?.name ?? playerId
    }
    func streakRow(of playerId: String) -> StateResponse.Overall.Row? {
        state?.overall.all.first { $0.id == playerId }
    }

    func scores(for game: String) -> [StateResponse.Score] {
        let lower = state?.games[game]?.lowerWins ?? false
        return (state?.todayScores ?? [])
            .filter { $0.game == game && $0.score != nil }
            .sorted { lower ? ($0.score ?? 0) < ($1.score ?? 0) : ($0.score ?? 0) > ($1.score ?? 0) }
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
        let top = state.overall.today.totals.sorted { $0.total > $1.total }
            .map { "\(name(of: $0.id)) \(Int($0.total))" }
            .joined(separator: " · ")
        let gname = state.group.map { " (\($0.name))" } ?? ""
        return "Daily Games today\(gname) — \(top)\n\(scoreboardURL.absoluteString)"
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


struct AvatarView: View {
    let name: String
    let avatar: String?
    var size: CGFloat = 32
    var body: some View {
        if let avatar, let comma = avatar.firstIndex(of: ","),
           let data = Data(base64Encoded: String(avatar[avatar.index(after: comma)...])),
           let image = UIImage(data: data) {
            Image(uiImage: image).resizable().scaledToFill()
                .frame(width: size, height: size).clipShape(Circle())
        } else {
            Text(String(name.prefix(1)))
                .font(.subheadline.weight(.semibold))
                .frame(width: size, height: size)
                .background(.quaternary, in: Circle())
        }
    }
}

// MARK: - Board

struct BoardView: View {
    @ObservedObject var model: BoardModel
    @ObservedObject var web: WebViewModel
    let play: (String) -> Void
    @State private var range = "all"
    @State private var showLog = false
    @State private var groupSheet: GroupSheetKind?
    @State private var showResetConfirm = false
    @State private var showRotateConfirm = false
    @State private var showLeaveConfirm = false
    @State private var gameToRemove: (key: String, name: String)?
    @State private var openGameKey: String?
    @State private var resetBusy = false
    @State private var resetNote: String?
    @State private var groupNote: String?

    private func rows(_ state: StateResponse) -> [StateResponse.Overall.Row] {
        switch range {
        case "d7": return state.overall.d7
        case "d30": return state.overall.d30
        default: return state.overall.all
        }
    }

    private func inviteText(_ state: StateResponse) -> String {
        let name = state.group?.name ?? "Daily Games"
        let url = state.group?.inviteUrl
            ?? state.group?.code.map { "https://daily-games-scoreboard.vercel.app/join/\($0)" }
            ?? scoreboardURL.absoluteString
        let code = state.group?.code.map { " (code \($0))" } ?? ""
        return "Join my Daily Games group \"\(name)\": \(url)\(code)"
    }

    private func resetStandings() {
        resetBusy = true; resetNote = nil
        Task {
            do {
                try await web.resetStandings(groupId: model.selectedGroupId)
                range = "all"
                await model.load()
                resetNote = "Standings reset — everyone's back to 0."
            } catch {
                resetNote = (error as? ScoreError)?.message ?? "Couldn't reset. Log in as admin first."
            }
            resetBusy = false
        }
    }

    private var canManageGames: Bool {
        model.state?.group?.isOwner == true || model.state?.me?.admin == true
    }

    private func leaveGroup() {
        let leaving = model.selectedGroupId
        Task {
            do {
                let next = try await web.leaveGroup(groupId: leaving)
                groupNote = nil
                model.selectGroup(next)
            } catch {
                groupNote = (error as? ScoreError)?.message ?? "Couldn't leave. Log in first."
            }
        }
    }

    private func removeGame(_ game: (key: String, name: String)) {
        Task {
            do {
                try await web.removeGame(groupId: model.selectedGroupId, gameId: game.key)
                groupNote = "\(game.name) removed — history kept, re-add anytime below."
                await model.load()
            } catch {
                groupNote = (error as? ScoreError)?.message ?? "Couldn't remove that game."
            }
        }
    }

    private func readdGame(_ game: StateResponse.GroupInfo.GroupGame) {
        Task {
            do {
                try await web.addGame(groupId: model.selectedGroupId, name: game.name,
                                      url: game.url, lowerWins: game.lowerWins, max: game.max)
                groupNote = "\(game.name) is back — its history counts again."
                await model.load()
            } catch {
                groupNote = (error as? ScoreError)?.message ?? "Couldn't re-add that game."
            }
        }
    }

    // iPhone Duo / wide screens: two columns once there's room.
    // Compact (folded / regular iPhone portrait) keeps the original
    // single-column order exactly. Width comes from GeometryReader so
    // folding/unfolding or rotating re-lays out live; state lives in
    // BoardModel/@State here, so nothing is lost on resize.
    @ViewBuilder
    private func boardContent(_ state: StateResponse, wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            headerSection()
            if wide {
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 20) {
                        groupSection(state)
                        logScoresButton
                        gamesSection(state)
                        // Absorb any extra height (right column is taller)
                        // so sections stay top-packed at compact spacing
                        // instead of spreading out to fill the column.
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 20) {
                        leaderboardSection(state)
                        standingsSection(state)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                groupSection(state)
                logScoresButton
                gamesSection(state)
                leaderboardSection(state)
                standingsSection(state)
            }
        }
    }

    @ViewBuilder
    private func headerSection() -> some View {
    VStack(alignment: .leading, spacing: 4) {
        Text(model.dateLabel)
            .font(.title2.weight(.bold))
        Text("Play every game. Highest points wins the day.")
            .font(.subheadline).foregroundStyle(.secondary)
    }
    }

    @ViewBuilder
    private func groupSection(_ state: StateResponse) -> some View {
    // Group switcher: multiple groups, create/join
    VStack(alignment: .leading, spacing: 10) {
        HStack {
            Text("Group").font(.headline)
            Spacer()
            Menu {
                Button("Create group") { groupSheet = .create }
                Button("Join with code") { groupSheet = .join }
                if canManageGames {
                    Button("Add game") { groupSheet = .addGame }
                }
                if state.group?.isMember == true {
                    Button("Leave group", role: .destructive) {
                        showLeaveConfirm = true
                    }
                }
            } label: {
                Image(systemName: "plus.circle.fill").font(.title3)
            }
            .accessibilityLabel("Group options")
        }
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(state.groups ?? [], id: \.id) { g in
                    Button { model.selectGroup(g.id) } label: {
                        Text("\(g.name) · \(g.memberCount)")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(g.id == model.selectedGroupId
                                        ? Color.indigo : Color.secondary.opacity(0.15),
                                        in: Capsule())
                            .foregroundStyle(g.id == model.selectedGroupId
                                             ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        if let code = state.group?.code {
            HStack(spacing: 12) {
                Text("Invite code: \(code)").font(.footnote)
                    .foregroundStyle(.secondary)
                ShareLink(item: inviteText(state)) {
                    Label("Share invite", systemImage: "square.and.arrow.up")
                        .font(.footnote.weight(.semibold))
                }
                if state.group?.isOwner == true || state.me?.admin == true {
                    Button("New link") { showRotateConfirm = true }
                        .font(.footnote)
                        .confirmationDialog("Replace invite link?",
                                            isPresented: $showRotateConfirm,
                                            titleVisibility: .visible) {
                            Button("Replace link", role: .destructive) {
                                Task {
                                    try? await web.createInviteCode(groupId: model.selectedGroupId, rotate: true)
                                    await model.load()
                                }
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("The old invite link and code stop working.")
                        }
                }
            }
        } else if state.group?.isOwner == true || state.me?.admin == true {
            Button {
                Task {
                    try? await web.createInviteCode(groupId: model.selectedGroupId)
                    await model.load()
                }
            } label: {
                Label("Create invite link", systemImage: "link")
                    .font(.footnote.weight(.semibold))
            }
        }
        if let pending = model.pendingInviteCode, state.me == nil {
            Text("Invite \(pending) saved — Sign in with Apple on the Login tab and you'll join automatically.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if state.me == nil {
            Text("Sign in with Apple on the Login tab to create or join a group.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if let groupNote {
            Text(groupNote).font(.footnote).foregroundStyle(.secondary)
        }
        if state.group?.isMember == true {
            Button(role: .destructive) { showLeaveConfirm = true } label: {
                Label("Leave \(state.group?.name ?? "group")",
                      systemImage: "rectangle.portrait.and.arrow.right")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
    }
    .padding(16)
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
    }

    private var logScoresButton: some View {
    Button { showLog = true } label: {
        Label("Log scores", systemImage: "square.and.pencil")
            .font(.headline).frame(maxWidth: .infinity)
    }
    .buttonStyle(.borderedProminent)
    .controlSize(.large)
    }

    @ViewBuilder
    private func gamesSection(_ state: StateResponse) -> some View {
    VStack(alignment: .leading, spacing: 10) {
        HStack {
            Text("Games").font(.headline)
            Spacer()
            if canManageGames {
                Button { groupSheet = .addGame } label: {
                    Label("Add game", systemImage: "plus")
                        .font(.footnote.weight(.semibold))
                }
            }
        }
        if model.games.isEmpty {
            Text("No games in this group right now.\(canManageGames ? " Add one to get playing." : "")")
                .font(.subheadline).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        }
        ForEach(model.games, id: \.key) { game in
            SwipeRemoveRow(enabled: canManageGames,
                           isOpen: Binding(get: { openGameKey == game.key },
                                           set: { openGameKey = $0 ? game.key : nil }),
                           onRemove: { gameToRemove = (game.key, game.info.name) }) {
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
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(14)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        if canManageGames, let removed = state.group?.removedGames, !removed.isEmpty {
            Text("Removed games — history kept, re-add to count again.")
                .font(.footnote).foregroundStyle(.secondary)
            ForEach(removed, id: \.id) { game in
                HStack(spacing: 12) {
                    Text(game.name).foregroundStyle(.secondary)
                    Spacer()
                    Button("Re-add") { readdGame(game) }
                        .font(.footnote.weight(.semibold))
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        Text(canManageGames ? "Tap a game to play. Swipe left to remove." : "Tap a game to play. Log in once on the Login tab with Apple.")
            .font(.footnote).foregroundStyle(.secondary)
    }
    }

    @ViewBuilder
    private func leaderboardSection(_ state: StateResponse) -> some View {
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
                AvatarView(name: model.name(of: t.id), avatar: model.avatar(of: t.id))
                Text(model.name(of: t.id)).fontWeight(i == 0 && t.total > 0 ? .bold : .regular)
                if let st = model.streakRow(of: t.id), (st.streak ?? 0) > 0 {
                    Label("\(st.streak ?? 0)", systemImage: "flame.fill")
                        .font(.footnote.weight(.semibold)).foregroundStyle(.orange)
                        .accessibilityLabel("\(st.streak ?? 0) day streak")
                }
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
    }

    @ViewBuilder
    private func standingsSection(_ state: StateResponse) -> some View {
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
                AvatarView(name: row.name, avatar: model.avatar(of: row.id))
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.name).fontWeight(.semibold)
                    Text("\(row.dailyWins) daily wins · \(row.daysPlayed) days played")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("🔥 \(row.streak ?? 0)-day streak · best \(row.longestStreak ?? 0)\(row.streakAtRisk == true ? " · log today to keep it" : "")")
                        .font(.caption).foregroundStyle(.orange)
                }
                Spacer()
                Text("\(Int(row.points))").font(.title3.weight(.bold)).monospacedDigit()
            }
            if i < rows(state).count - 1 { Divider() }
        }
        if let resetAt = state.group?.standingsResetAt {
            Text("Standings reset \(String(resetAt.prefix(10))) — only scores logged after that count.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        if state.me?.admin == true || state.group?.isOwner == true {
            Divider()
            Button(role: .destructive) { showResetConfirm = true } label: {
                if resetBusy { ProgressView() }
                else { Label("Reset all-time standings", systemImage: "arrow.counterclockwise") }
            }
            .disabled(resetBusy)
            Text("Admin: points, wins and averages restart from zero for this group. History, today's board and personal bests stay.")
                .font(.footnote).foregroundStyle(.secondary)
            if let resetNote {
                Text(resetNote).font(.footnote).foregroundStyle(.green)
            }
        }
    }
    .padding(16)
    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
    }

    var body: some View {
        NavigationStack {
            Group {
                if let state = model.state {
                    GeometryReader { geo in
                        ScrollView {
                            boardContent(state, wide: geo.size.width >= 700)
                                .padding(16)
                                .frame(maxWidth: 1100)
                                .frame(maxWidth: .infinity)
                        }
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
            .confirmationDialog("Leave \(model.state?.group?.name ?? "this group")?",
                                isPresented: $showLeaveConfirm, titleVisibility: .visible) {
                Button("Leave group", role: .destructive) { leaveGroup() }
                Button("Cancel", role: .cancel) {}
            } message: {
                if (model.state?.group?.memberCount ?? 0) <= 1 {
                    Text("You're the last member. The group will be archived — scores are kept and the invite link can bring it back.")
                } else if model.state?.group?.isOwner == true {
                    Text("Ownership passes to another member. You can rejoin with the invite link.")
                } else {
                    Text("You can rejoin with the invite link.")
                }
            }
            .confirmationDialog("Remove \(gameToRemove?.name ?? "game")?",
                                isPresented: Binding(get: { gameToRemove != nil },
                                                     set: { if !$0 { gameToRemove = nil } }),
                                titleVisibility: .visible) {
                Button("Remove game", role: .destructive) {
                    if let game = gameToRemove { removeGame(game) }
                    gameToRemove = nil
                }
                Button("Cancel", role: .cancel) { gameToRemove = nil }
            } message: {
                Text("It stops counting in standings until re-added. Past scores stay in history.")
            }
            .confirmationDialog("Reset all-time standings?",
                                isPresented: $showResetConfirm, titleVisibility: .visible) {
                Button("Reset standings", role: .destructive) { resetStandings() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Everyone in this group goes back to 0 points. History and personal bests are kept. Scores logged after the reset count right away.")
            }
            .sheet(isPresented: $showLog) {
                LogScoresSheet(board: model, web: web) { Task { await model.load() } }
                    .presentationDetents([.large])
            }
            .sheet(item: $groupSheet) { kind in
                GroupSheet(kind: kind, board: model, web: web)
                    .presentationDetents([.medium])
            }
        }
    }
}

// Native-feel swipe-left-to-remove for game rows (Board isn't a List, so
// swipeActions isn't available). Reveals a red Remove button; tap still plays,
// tap while open just closes, vertical scrolling is left alone.
struct SwipeRemoveRow<Content: View>: View {
    let enabled: Bool
    @Binding var isOpen: Bool
    let onRemove: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var dragX: CGFloat = 0
    @State private var dragging = false
    // True from the moment a horizontal swipe is claimed until shortly
    // after it ends. The content is a Button (tap = play), and a
    // simultaneous DragGesture does not cancel it — without this, lifting
    // your finger after swiping left also fired the Button and opened
    // the game. Blocking hit testing on the content while suppressed
    // (including at touch-up) keeps only clean taps playing.
    @State private var suppressTap = false
    private let reveal: CGFloat = 88

    private var offset: CGFloat {
        min(0, max(-reveal, (isOpen ? -reveal : 0) + dragX))
    }

    var body: some View {
        // Remove button lives in the content's background so its
        // maxHeight: .infinity fills the card's height only. As a
        // ZStack sibling it made the whole row greedily expand
        // vertically whenever the parent offered extra height
        // (e.g. the wide two-column Board), spreading game cards
        // far apart.
        content()
            // No taps reach the play Button while swiping, just after a
            // swipe, or while Remove is revealed (tap then just closes
            // via the overlay below). Remove button is in the background,
            // so it stays tappable.
            .allowsHitTesting(!(enabled && (dragging || suppressTap || isOpen)))
            .offset(x: enabled ? offset : 0)
            .background(alignment: .trailing) {
                if enabled {
                    Button(role: .destructive) {
                        isOpen = false
                        onRemove()
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: "trash")
                            Text("Remove").font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(width: reveal)
                        .frame(maxHeight: .infinity)
                        .background(.red, in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove game")
                    .opacity(offset < -4 ? 1 : 0)
                }
            }
            .overlay {
                if enabled && (isOpen || dragging) {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { withAnimation(.spring(duration: 0.3)) { isOpen = false } }
                }
            }
            .clipped()
        .simultaneousGesture(swipe)
        .accessibilityAction(named: "Remove game") { if enabled { onRemove() } }
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { value in
                guard enabled else { return }
                // Only claim clearly-horizontal drags; vertical = scroll.
                guard dragging || abs(value.translation.width) > abs(value.translation.height) * 1.5 else { return }
                if !dragging {
                    dragging = true
                    suppressTap = true
                    // Safety net: never leave taps suppressed if the
                    // gesture is cancelled without onEnded firing.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        if !dragging { suppressTap = false }
                    }
                }
                dragX = value.translation.width
            }
            .onEnded { value in
                guard dragging else { return }
                dragging = false
                // Keep suppressing through touch-up so the Button action
                // can't fire from the swipe's finger lift; a real tap
                // right after still registers after this short window.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    suppressTap = false
                }
                let projected = offset + (value.predictedEndTranslation.width - value.translation.width) * 0.3
                withAnimation(.spring(duration: 0.3)) {
                    isOpen = projected < -reveal / 2
                    dragX = 0
                }
            }
    }
}

// MARK: - Group chat

struct ChatMessage: Decodable, Identifiable, Equatable {
    let id: String
    let playerId: String
    let name: String?
    let text: String
    let createdAt: String
}

struct ChatView: View {
    @ObservedObject var board: BoardModel
    @ObservedObject var web: WebViewModel
    @State private var messages: [ChatMessage] = []
    @State private var draft = ""
    @State private var sending = false
    @State private var loadError: String?
    @State private var loadedGroupId: String?
    @FocusState private var inputFocused: Bool

    private var groupId: String { board.selectedGroupId }
    private var groupName: String { board.state?.group?.name ?? "Chat" }
    private var meId: String? { board.state?.me?.id }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if let loadError {
                            Text(loadError)
                                .font(.subheadline).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.top, 24)
                        } else if messages.isEmpty {
                            Text("No messages yet. Say hi.")
                                .font(.subheadline).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .padding(.top, 24)
                        }
                        ForEach(messages) { message in
                            bubble(message).id(message.id)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: 800)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture { inputFocused = false }
                }
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await load(full: true) }
                .onChange(of: messages.count) { _, _ in scrollToLatest(proxy) }
                .onAppear { scrollToLatest(proxy) }
            }
            .navigationTitle("Chat")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .top) { groupHeader }
            .safeAreaInset(edge: .bottom) { inputBar }
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { inputFocused = false }
                }
            }
        }
        .onDisappear { inputFocused = false }
        // Poll while the chat tab is on screen; switching groups reloads.
        .task(id: groupId) {
            await web.syncCookies()
            if board.state == nil { await board.load() }
            await load(full: true)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                if Task.isCancelled { break }
                await load(full: false)
            }
        }
    }

    private func scrollToLatest(_ proxy: ScrollViewProxy) {
        guard let last = messages.last else { return }
        DispatchQueue.main.async {
            withAnimation(.easeOut(duration: 0.2)) {
                proxy.scrollTo(last.id, anchor: .bottom)
            }
        }
    }

    @ViewBuilder
    private func bubble(_ message: ChatMessage) -> some View {
        let mine = message.playerId == meId
        HStack(alignment: .bottom, spacing: 8) {
            if mine { Spacer(minLength: 48) }
            if !mine {
                AvatarView(name: message.name ?? board.name(of: message.playerId),
                           avatar: board.avatar(of: message.playerId), size: 28)
            }
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                if !mine {
                    Text(message.name ?? board.name(of: message.playerId))
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                Text(message.text)
                    .font(.body)
                    .foregroundStyle(mine ? Color.white : Color.primary)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(mine ? Color.indigo : Color(.secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 16))
                Text(timeLabel(message.createdAt))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            if !mine { Spacer(minLength: 48) }
        }
    }

    private var groupHeader: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(groupName)
                .font(.headline)
                .lineLimit(1)
            Text("Group chat")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: 800, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.bar)
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            if inputFocused {
                Button { inputFocused = false } label: {
                    Image(systemName: "chevron.down.circle.fill")
                        .font(.title)
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Hide keyboard")
            }
            TextField("Message \(groupName)…", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .focused($inputFocused)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(Color(.secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 20))
                .onSubmit { send() }
            Button { send() } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title)
            }
            .disabled(sending || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel("Send message")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(maxWidth: 800)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private func timeLabel(_ iso: String) -> String {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let date = parser.date(from: iso) else { return "" }
        if Calendar.current.isDateInToday(date) {
            return date.formatted(.dateTime.hour().minute())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    private struct MessagesResponse: Decodable { let messages: [ChatMessage] }
    private struct SendResponse: Decodable { let message: ChatMessage }
    private struct ErrorResponse: Decodable { let error: String? }

    private func load(full: Bool) async {
        let gid = groupId
        var comps = URLComponents(url: scoreboardURL.appendingPathComponent("api/messages"),
                                  resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "group", value: gid)]
        if !full, loadedGroupId == gid, let last = messages.last {
            items.append(URLQueryItem(name: "since", value: last.createdAt))
        }
        comps.queryItems = items
        do {
            let (data, response) = try await URLSession.shared.data(from: comps.url!)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                if full || loadedGroupId != gid {
                    let err = try? JSONDecoder().decode(ErrorResponse.self, from: data)
                    loadError = status == 401
                        ? "Log in on the Login tab to chat."
                        : (err?.error ?? "Couldn't load chat.")
                    messages = []
                }
                return
            }
            let decoded = try JSONDecoder().decode(MessagesResponse.self, from: data)
            guard gid == groupId else { return } // group switched mid-flight
            loadError = nil
            if full || loadedGroupId != gid {
                messages = decoded.messages
            } else {
                let known = Set(messages.map(\.id))
                messages += decoded.messages.filter { !known.contains($0.id) }
            }
            loadedGroupId = gid
        } catch {
            if messages.isEmpty { loadError = "Couldn't load chat. Pull to retry." }
        }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !sending else { return }
        sending = true
        Task {
            defer { sending = false }
            do {
                var request = URLRequest(url: scoreboardURL.appendingPathComponent("api/messages"))
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(
                    withJSONObject: ["text": String(text.prefix(500)), "groupId": groupId])
                let (data, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else {
                    let err = try? JSONDecoder().decode(ErrorResponse.self, from: data)
                    loadError = status == 401
                        ? "Log in on the Login tab to chat."
                        : (err?.error ?? "Couldn't send.")
                    return
                }
                let decoded = try JSONDecoder().decode(SendResponse.self, from: data)
                if !messages.contains(where: { $0.id == decoded.message.id }) {
                    messages.append(decoded.message)
                }
                loadError = nil
                draft = ""
            } catch {
                loadError = "Couldn't send. Try again."
            }
        }
    }
}

struct LogScoresSheet: View {
    @ObservedObject var board: BoardModel
    @ObservedObject var web: WebViewModel
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]
    @State private var wordle = 0 // 0 = skip, 1-6, 7 = X
    @State private var saving = false
    @State private var status: String?

    private var hasInput: Bool {
        wordle > 0 || values.values.contains { Double($0.replacingOccurrences(of: ",", with: ".")) != nil }
    }

    var body: some View {
        NavigationStack {
            Form {
                if board.games.isEmpty {
                    Section {
                        Text("This group has no games right now, so there's nothing to log.")
                            .foregroundStyle(.secondary)
                    }
                }
                ForEach(board.games, id: \.key) { game in
                    Section(game.info.name + (game.info.max.map { " (out of \(Int($0)))" } ?? "")) {
                        if game.key == "wordle" {
                            Picker("Guesses", selection: $wordle) {
                                Text("Skip").tag(0)
                                ForEach(1...6, id: \.self) { Text("\($0)").tag($0) }
                                Text("X").tag(7)
                            }.pickerStyle(.segmented)
                        } else {
                            TextField("Score", text: Binding(
                                get: { values[game.key] ?? "" },
                                set: { values[game.key] = $0 }))
                                .keyboardType(.decimalPad)
                        }
                    }
                }
                if let status { Section { Text(status).foregroundStyle(.secondary) } }
                Section {
                    Button { save() } label: {
                        if saving { ProgressView().frame(maxWidth: .infinity) }
                        else { Text("Save scores").font(.headline).frame(maxWidth: .infinity) }
                    }
                    .disabled(saving || !hasInput)
                } footer: {
                    Text("Leave a game blank to skip it. Saving again replaces today's score.")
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
                for game in board.games {
                    if game.key == "wordle" {
                        if wordle > 0 {
                            try await web.submitScore(game: game.key, score: Double(wordle),
                                                      groupId: board.selectedGroupId)
                            done.append(game.info.name)
                        }
                    } else if let raw = values[game.key],
                              let v = Double(raw.replacingOccurrences(of: ",", with: ".")) {
                        try await web.submitScore(game: game.key, score: v,
                                                  groupId: board.selectedGroupId)
                        done.append(game.info.name)
                    }
                }
                status = "Saved: " + done.joined(separator: ", ")
                onSaved()
                try? await Task.sleep(nanoseconds: 700_000_000)
                dismiss()
            } catch {
                status = (error as? ScoreError)?.message ?? "Couldn't save. Log in on the Login tab, then try again."
            }
            saving = false
        }
    }
}

enum GroupSheetKind: String, Identifiable {
    case create, join, addGame
    var id: String { rawValue }
}

struct GroupSheet: View {
    let kind: GroupSheetKind
    @ObservedObject var board: BoardModel
    @ObservedObject var web: WebViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var code = ""
    @State private var url = "https://"
    @State private var lowerWins = false
    @State private var maxScore = ""
    @State private var busy = false
    @State private var error: String?

    private var title: String {
        switch kind {
        case .create: return "Create group"
        case .join: return "Join group"
        case .addGame: return "Add game"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                switch kind {
                case .create:
                    Section { TextField("Group name", text: $name) }
                    footerText("Starts with Krillion, Ump's Count, and Wordle. Add your own games after. Share the invite link with friends.")
                case .join:
                    Section { TextField("Invite code", text: $code)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled() }
                case .addGame:
                    Section {
                        TextField("Game name", text: $name)
                        TextField("Game link", text: $url)
                            .keyboardType(.URL).textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Toggle("Lower score wins", isOn: $lowerWins)
                        TextField("Max score (optional)", text: $maxScore)
                            .keyboardType(.decimalPad)
                    }
                    footerText("Any daily game with a link works. Scores are typed in after playing.")
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                Section {
                    Button { submit() } label: {
                        if busy { ProgressView().frame(maxWidth: .infinity) }
                        else { Text(title).font(.headline).frame(maxWidth: .infinity) }
                    }
                    .disabled(busy || (kind == .join ? code.isEmpty : name.isEmpty))
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func footerText(_ text: String) -> some View {
        Section { Text(text).font(.footnote).foregroundStyle(.secondary) }
    }

    private func submit() {
        busy = true; error = nil
        Task {
            do {
                switch kind {
                case .create:
                    let id = try await web.createGroup(name: name)
                    board.selectGroup(id)
                case .join:
                    let id = try await web.joinGroup(code: code)
                    board.selectGroup(id)
                case .addGame:
                    try await web.addGame(groupId: board.selectedGroupId, name: name,
                                          url: url, lowerWins: lowerWins,
                                          max: Double(maxScore))
                    await board.load()
                }
                dismiss()
            } catch {
                self.error = (error as? ScoreError)?.message ?? "Something went wrong. Log in first, then try again."
            }
            busy = false
        }
    }
}

// MARK: - Tip jar
// Consumable IAPs. Create these in App Store Connect (Monetization >
// In-App Purchases) with matching IDs/prices; until then the tiers show
// as placeholders and no purchase can start.
struct TipJarView: View {
    static let productIds = ["com.drewhou.dailygames.tip.small",
                             "com.drewhou.dailygames.tip.medium",
                             "com.drewhou.dailygames.tip.large"]
    @State private var products: [Product] = []
    @State private var status: String?
    @State private var buying: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Enjoying Daily Games? Tips keep it running. No features locked, ever.")
                .font(.footnote).foregroundStyle(.secondary)
            if products.isEmpty {
                HStack(spacing: 8) {
                    ForEach(["$0.99", "$2.99", "$4.99"], id: \.self) { price in
                        Text(price).font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Tip jar coming soon.").font(.footnote).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    ForEach(products, id: \.id) { product in
                        Button { buy(product) } label: {
                            if buying == product.id { ProgressView().frame(maxWidth: .infinity) }
                            else {
                                Text(product.displayPrice).font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(buying != nil)
                    }
                }
            }
            if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
        }
        .task { await loadProducts() }
    }

    private func loadProducts() async {
        products = (try? await Product.products(for: Self.productIds))?
            .sorted { $0.price < $1.price } ?? []
    }

    private func buy(_ product: Product) {
        buying = product.id; status = nil
        Task {
            do {
                let result = try await product.purchase()
                switch result {
                case .success(let verification):
                    if case .verified(let transaction) = verification {
                        await transaction.finish()
                        status = "Thank you!"
                    } else { status = "Purchase couldn't be verified." }
                case .userCancelled: break
                case .pending: status = "Purchase pending approval."
                @unknown default: break
                }
            } catch {
                status = "Purchase failed. Try again later."
            }
            buying = nil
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
                Button { model.openInSafari() } label: { Image(systemName: "safari") }
                    .accessibilityLabel("Open in Safari to sign in")
            }
            .font(.body.weight(.semibold))
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(.bar)
            Divider()
            WebView(model: model)
        }
        .sheet(item: $model.popup) { popup in
            VStack(spacing: 0) {
                HStack {
                    Text(popup.webView.url?.host() ?? "Sign in")
                        .font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer()
                    Button("Done") { model.popup = nil }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.bar)
                Divider()
                PopupWebView(webView: popup.webView)
            }
        }
        .sheet(item: $model.safariAuth) { auth in
            VStack(spacing: 0) {
                HStack {
                    Text("Google blocks sign-in inside apps, so this opens in Safari. Sign in there, then use the Safari button to play signed in — the in-app browser can't share that session.")
                        .font(.footnote)
                    Spacer()
                    Button("Done") { model.safariAuth = nil; model.webView.reload() }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.bar)
                Divider()
                SafariView(url: auth.url)
            }
        }
    }
}

struct SafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }
    func updateUIViewController(_ vc: SFSafariViewController, context: Context) {}
}

struct PopupWebView: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

// Plain-steps widget help so the whole squad can add it.
struct WidgetHelpSection: View {
    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text("1. Go to your home screen.")
                Text("2. Press and hold an empty spot until the apps wiggle.")
                Text("3. Tap the + at the top.")
                Text("4. Search \u{201c}Daily Games\u{201d} and tap it.")
                Text("5. Pick a size, tap Add Widget, then Done.")
            }
            .font(.subheadline)
        } header: {
            Text("Add the widget")
        } footer: {
            Text("Shows today's leaderboard and who still needs to play. It follows the group you have open in the app.")
        }
    }
}

struct LoginView: View {
    @ObservedObject var board: BoardModel
    @ObservedObject var web: WebViewModel
    @State private var busy = false
    @State private var error: String?
    @State private var note: String?
    @State private var loggedInName: String?
    /// Apple verified, but no account yet: pick a display name (new) or
    /// claim a legacy profile. Held only in memory; identity tokens are
    /// short-lived, so re-tapping Apple restarts cleanly if it expires.
    @State private var pendingAppleToken: String?
    @State private var photoItem: PhotosPickerItem?
    @State private var displayName = ""
    @State private var editName = ""
    @State private var profileNote: String?
    @State private var setupMode: String? = nil // nil = choose, "new", "claim"
    @State private var selectedPlayer = ""
    @State private var legacyPin = ""
    @State private var claimCode = ""
    @State private var issuedClaimCodes: [String: String] = [:]
    @ObservedObject private var push = PushManager.shared

    private var meName: String? { loggedInName ?? board.state?.me?.name }
    private var unlinkedPlayers: [StateResponse.Player] {
        (board.state?.players ?? []).filter { $0.appleLinked != true }
    }

    var body: some View {
        NavigationStack {
            Form {
                if busy {
                    Section { HStack(spacing: 12) { ProgressView(); Text("Working…") } }
                }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Button("Try again") { self.error = nil }
                    }
                }
                if let note { Section { Text(note).foregroundStyle(.green) } }
                if let name = meName {
                    Section {
                        HStack(spacing: 12) {
                            AvatarView(name: name, avatar: board.state?.me?.avatar, size: 48)
                            Label("Playing as \(name)", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        }
                        PhotosPicker(selection: $photoItem, matching: .images) {
                            Label(board.state?.me?.avatar == nil ? "Add profile picture" : "Change profile picture",
                                  systemImage: "photo")
                        }
                        if board.state?.me?.avatar != nil {
                            Button("Remove profile picture", role: .destructive) { setAvatar(nil) }.disabled(busy)
                        }
                    }
                    if let meId = board.state?.me?.id, let st = board.streakRow(of: meId) {
                        Section("Your streak") {
                            Label("\(st.streak ?? 0)-day logging streak", systemImage: "flame.fill")
                                .foregroundStyle(.orange)
                            Text("Best: \(st.longestStreak ?? 0) days\(st.streakAtRisk == true ? " · log today to keep it alive" : "")")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Section("Edit profile") {
                        TextField("Display name", text: $editName)
                            .textInputAutocapitalization(.words)
                        Button("Save name") { saveName() }
                            .disabled(busy || editName.trimmingCharacters(in: .whitespaces).count < 2
                                      || editName == name)
                        if let profileNote {
                            Text(profileNote).foregroundStyle(.green)
                        }
                    }
                    if board.state?.me?.appleLinked != true {
                        Section {
                            appleButton(label: .continue)
                        } footer: { Text("Link Apple to this profile — your scores, groups and history carry over. No more PIN.") }
                    } else {
                        Section { Label("Sign in with Apple linked", systemImage: "apple.logo") }
                    }
                    if board.state?.me?.admin == true && !unlinkedPlayers.isEmpty {
                        Section {
                            ForEach(unlinkedPlayers, id: \.id) { player in
                                HStack {
                                    Text(player.name)
                                    Spacer()
                                    if let code = issuedClaimCodes[player.id] {
                                        VStack(alignment: .trailing, spacing: 6) {
                                            Text(code).font(.body.monospaced().weight(.semibold))
                                                .textSelection(.enabled)
                                            HStack(spacing: 14) {
                                                Button("Copy") { UIPasteboard.general.string = code }
                                                ShareLink(item: "Daily Games claim code for \(player.name): \(code) — open the app, Sign in with Apple, tap \u{201c}I already have a profile\u{201d} and enter it.") { Text("Share") }
                                                Button("New code") { issueClaimCode(player.id) }
                                            }
                                            .font(.footnote)
                                            .disabled(busy)
                                        }
                                    } else {
                                        Button("Claim code") { issueClaimCode(player.id) }
                                            .disabled(busy)
                                    }
                                }
                            }
                        } header: {
                            Text("Admin: legacy claim codes")
                        } footer: {
                            Text("Send each code privately to that person only — anyone with it can claim their profile. Works once, expires in 7 days. Making a new code kills the old one.")
                        }
                    }
                    Section {
                        if push.isEnabled {
                            Label("Notifications on", systemImage: "bell.fill")
                                .foregroundStyle(.green)
                        } else if push.authorization == .denied {
                            Label("Notifications off in Settings", systemImage: "bell.slash")
                                .foregroundStyle(.secondary)
                        } else {
                            Button {
                                Task { await push.requestPermission() }
                            } label: {
                                Label("Turn on notifications", systemImage: "bell")
                            }
                        }
                    } header: {
                        Text("Notifications")
                    } footer: {
                        Text("Chat messages, when someone logs their scores, and an evening reminder if you haven't played.")
                    }
                    WidgetHelpSection()
                    Section {
                        Button("Log out", role: .destructive) { logout() }.disabled(busy)
                    }
                } else if pendingAppleToken == nil {
                    if let pending = board.pendingInviteCode {
                        Section {
                            Label("You're invited to a group", systemImage: "envelope.open.fill")
                            Text("Sign in with Apple and you'll join automatically. Backup code: \(pending)")
                                .font(.footnote).foregroundStyle(.secondary)
                            Button("Clear invite", role: .destructive) { board.clearPendingInvite() }
                        }
                    }
                    Section {
                        appleButton(label: .signIn)
                    } footer: {
                        Text("Daily Games is Apple-only now — no PIN. New here? You'll pick a display name next. Already have a profile? You'll claim it so your scores carry over.")
                    }
                } else {
                    Section {
                        Label("Apple sign-in worked", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("One more step — are you new, or do you already have a Daily Games profile?")
                    }
                    if setupMode == nil {
                        Section {
                            Button { setupMode = "new" } label: {
                                Label("Create new profile", systemImage: "person.badge.plus")
                                    .font(.headline).frame(maxWidth: .infinity)
                            }
                            Button { setupMode = "claim" } label: {
                                Label("I already have a profile", systemImage: "person.crop.circle.badge.checkmark")
                                    .font(.headline).frame(maxWidth: .infinity)
                            }
                        }
                    }
                    if setupMode == "new" {
                        Section {
                            TextField("Display name", text: $displayName)
                                .textInputAutocapitalization(.words)
                            Button { appleSignup() } label: {
                                if busy { ProgressView().frame(maxWidth: .infinity) }
                                else { Text("Create profile").font(.headline).frame(maxWidth: .infinity) }
                            }
                            .disabled(busy || displayName.trimmingCharacters(in: .whitespaces).count < 2)
                        } header: {
                            Text("Create new profile")
                        } footer: {
                            Text(board.pendingInviteCode == nil
                                 ? "Then create a group or join one with an invite link/code."
                                 : "You'll join the invited group automatically.")
                        }
                    }
                    if setupMode == "claim" {
                        Section {
                            TextField("Claim code from admin", text: $claimCode)
                                .textInputAutocapitalization(.characters)
                                .autocorrectionDisabled()
                            Button { appleClaimWithCode() } label: {
                                if busy { ProgressView().frame(maxWidth: .infinity) }
                                else { Text("Claim with code").font(.headline).frame(maxWidth: .infinity) }
                            }
                            .disabled(busy || claimCode.trimmingCharacters(in: .whitespaces).count < 8)
                        } header: {
                            Text("Claim your existing profile")
                        } footer: {
                            Text("Ask the admin for your one-time claim code. Your scores, groups and history carry over.")
                        }
                        Section {
                            ForEach(unlinkedPlayers, id: \.id) { player in
                                Button {
                                    selectedPlayer = player.id
                                } label: {
                                    HStack(spacing: 12) {
                                        AvatarView(name: player.name, avatar: player.avatar)
                                        Text(player.name).foregroundStyle(.primary)
                                        Spacer()
                                        if selectedPlayer == player.id {
                                            Image(systemName: "checkmark").foregroundStyle(.indigo).fontWeight(.semibold)
                                        }
                                    }
                                }
                            }
                            SecureField("Old PIN (if you set one)", text: $legacyPin)
                                .keyboardType(.numberPad)
                                .textContentType(.password)
                            Button { appleClaimWithPin() } label: {
                                Text("Claim with old PIN").font(.headline).frame(maxWidth: .infinity)
                            }
                            .disabled(busy || selectedPlayer.isEmpty || legacyPin.count < 4)
                        } header: {
                            Text("Or use your old PIN")
                        }
                    }
                    Section {
                        if setupMode != nil {
                            Button("Back") { setupMode = nil; error = nil }
                        }
                        Button("Start over", role: .destructive) {
                            pendingAppleToken = nil; setupMode = nil; error = nil
                        }
                    }
                }
                Section("Tip jar") { TipJarView() }
            }
            // Wide screens (iPhone Duo unfolded): keep the form readable
            // instead of stretching full width. No effect when compact.
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
            .navigationTitle("Login")
            .task {
                await push.refreshStatus()
                await web.syncCookies()
                await board.load()
                if editName.isEmpty { editName = board.state?.me?.name ?? "" }
            }
            .onChange(of: board.state?.me?.name) { _, newValue in
                if let newValue { editName = newValue }
            }
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data),
                       let jpeg = image.squareJPEGData() {
                        setAvatar("data:image/jpeg;base64," + jpeg.base64EncodedString())
                    } else { error = "Couldn't use that photo." }
                    photoItem = nil
                }
            }
        }
    }

    private func appleButton(label: SignInWithAppleButton.Label) -> some View {
        SignInWithAppleButton(label) { request in
            request.requestedScopes = []
        } onCompletion: { result in
            switch result {
            case .success(let auth):
                guard let credential = auth.credential as? ASAuthorizationAppleIDCredential,
                      let tokenData = credential.identityToken,
                      let token = String(data: tokenData, encoding: .utf8) else {
                    error = "Apple sign-in failed."; return
                }
                appleLogin(token: token)
            case .failure(let e):
                if (e as? ASAuthorizationError)?.code != .canceled { error = "Apple sign-in failed." }
            }
        }
        .frame(height: 50)
        .disabled(busy)
    }

    private func finish(_ result: WebViewModel.AuthResult) async {
        loggedInName = result.name
        await push.refreshStatus()
        await push.uploadToken()
        pendingAppleToken = nil
        setupMode = nil
        legacyPin = ""; claimCode = ""
        if let joined = result.joinedGroupId {
            board.clearPendingInvite()
            board.selectGroup(joined)
            note = "You're in — joined the group."
        } else if let inviteError = result.inviteError {
            board.clearPendingInvite()
            note = inviteError
            await board.load()
        } else {
            await board.load()
        }
    }

    private func appleLogin(token: String) {
        busy = true; error = nil; note = nil
        Task {
            do {
                let result = try await web.appleLogin(token: token,
                                                      inviteCode: board.pendingInviteCode)
                await finish(result)
            } catch let e as ScoreError where e.needsSetup || e.message.contains("pick a display name") {
                pendingAppleToken = token
                setupMode = nil
                error = nil
            } catch {
                self.error = (error as? ScoreError)?.message ?? "Apple sign-in failed."
            }
            busy = false
        }
    }

    private func appleSignup() {
        guard let token = pendingAppleToken else { return }
        busy = true; error = nil
        Task {
            do {
                let result = try await web.appleSignup(token: token, name: displayName,
                                                       inviteCode: board.pendingInviteCode)
                await finish(result)
            } catch {
                self.error = (error as? ScoreError)?.message ?? "Couldn't create the account."
            }
            busy = false
        }
    }

    private func appleClaimWithPin() {
        guard let token = pendingAppleToken else { return }
        busy = true; error = nil
        Task {
            do {
                let result = try await web.appleClaim(token: token, playerId: selectedPlayer,
                                                      pin: legacyPin,
                                                      inviteCode: board.pendingInviteCode)
                await finish(result)
            } catch {
                self.error = (error as? ScoreError)?.message ?? "Couldn't claim that profile."
            }
            busy = false
        }
    }

    private func appleClaimWithCode() {
        guard let token = pendingAppleToken else { return }
        busy = true; error = nil
        Task {
            do {
                let result = try await web.appleClaim(token: token, claimCode: claimCode,
                                                      inviteCode: board.pendingInviteCode)
                await finish(result)
            } catch {
                self.error = (error as? ScoreError)?.message ?? "Couldn't claim that profile."
            }
            busy = false
        }
    }

    private func issueClaimCode(_ playerId: String) {
        busy = true; error = nil
        Task {
            do {
                issuedClaimCodes[playerId] = try await web.claimCode(playerId: playerId)
            } catch {
                self.error = (error as? ScoreError)?.message ?? "Couldn't make a claim code."
            }
            busy = false
        }
    }

    private func setAvatar(_ image: String?) {
        busy = true; error = nil
        Task {
            do { try await web.setAvatar(image); await board.load() }
            catch { self.error = (error as? ScoreError)?.message ?? "Couldn't save photo." }
            busy = false
        }
    }

    private func saveName() {
        busy = true; error = nil; profileNote = nil
        Task {
            do {
                loggedInName = try await web.updateProfile(name: editName)
                await board.load()
                profileNote = "Name saved"
            } catch {
                self.error = (error as? ScoreError)?.message ?? "Couldn't save name."
            }
            busy = false
        }
    }

    private func logout() {
        busy = true; error = nil
        Task {
            await push.unregister()
            await web.logout()
            loggedInName = nil
            await board.load()
            busy = false
        }
    }
}

extension UIImage {
    func squareJPEGData() -> Data? {
        let side = min(size.width, size.height)
        let rect = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
        guard let cg = cgImage?.cropping(to: rect) else { return nil }
        let cropped = UIImage(cgImage: cg, scale: scale, orientation: imageOrientation)
        let target = CGSize(width: 256, height: 256)
        let renderer = UIGraphicsImageRenderer(size: target)
        let resized = renderer.image { _ in cropped.draw(in: CGRect(origin: .zero, size: target)) }
        return resized.jpegData(compressionQuality: 0.82)
    }
}

struct ScoreSheet: View {
    let game: String
    var name: String = ""
    var groupId: String = "main"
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
                    Text("Your \(name.isEmpty ? gameName(game) : name) score is on the board.")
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
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .navigationTitle("Log \(name.isEmpty ? gameName(game) : name)")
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
                try await model.submitScore(game: game, score: score, groupId: groupId)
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
    var needsSetup: Bool = false
}

// MARK: - Web view

@MainActor
final class WebViewModel: NSObject, ObservableObject, WKUIDelegate, WKNavigationDelegate {
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var pageLabel = "Scoreboard"
    @Published var popup: Popup?
    @Published var safariAuth: SafariAuth?
    struct SafariAuth: Identifiable { let id = UUID(); let url: URL }
    /// Google refuses OAuth in embedded web views ("That didn't work").
    /// Route accounts.google.com to Safari instead of a dead popup.
    static func isGoogleAuth(_ url: URL?) -> Bool {
        url?.host()?.lowercased() == "accounts.google.com"
    }
    func openInSafari() {
        if let url = webView.url { UIApplication.shared.open(url) }
    }
    var lastPlayedGame: String?

    struct Popup: Identifiable {
        let id = UUID()
        let webView: WKWebView
    }

    // Safari-like UA: Google/NYT block sign-in from a stock WKWebView UA
    // (403 disallowed_useragent), which broke linking accounts to keep
    // game streaks/history.
    static var safariUserAgent: String {
        let v = UIDevice.current.systemVersion.replacingOccurrences(of: ".", with: "_")
        return "Mozilla/5.0 (iPhone; CPU iPhone OS \(v) like Mac OS X) "
            + "AppleWebKit/605.1.15 (KHTML, like Gecko) "
            + "Version/\(UIDevice.current.systemVersion) Mobile/15E148 Safari/604.1"
    }

    let webView: WKWebView
    private var pendingGame: String?

    override init() {
        let config = WKWebViewConfiguration()
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        // Persistent store: cookies/localStorage (game logins, streaks)
        // survive app restarts. Never use .nonPersistent() here.
        config.websiteDataStore = .default()
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.customUserAgent = Self.safariUserAgent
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

    func open(game: String, name: String? = nil, url: URL? = nil) {
        guard let url = url ?? Self.gameURLs[game] else { return }
        pendingGame = game
        lastPlayedGame = game
        pageLabel = name ?? gameName(game)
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
        } else if pendingGame != nil, !isScoreboard(url) {
            // Custom game site: keep the label set by open().
        } else if isScoreboard(url) {
            pageLabel = "Scoreboard"
            pendingGame = nil
        } else {
            pageLabel = url.host() ?? "Web"
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if Self.isGoogleAuth(navigationAction.request.url) {
            popup = nil
            if let url = navigationAction.request.url { safariAuth = SafariAuth(url: url) }
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if webView === self.webView { handle(url: webView.url) }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === self.webView { handle(url: webView.url) }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if webView === self.webView { handle(url: webView.url) }
    }

    // window.open() popups (Google/NYT sign-in) need a real child web
    // view sharing this configuration's process pool + data store, or
    // the OAuth flow loses window.opener and never completes / cookies
    // don't land in the game's store. Present it as a sheet; the page
    // closes it via window.close() when sign-in finishes.
    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil else { return nil }
        if Self.isGoogleAuth(navigationAction.request.url) {
            popup = nil
            if let url = navigationAction.request.url { safariAuth = SafariAuth(url: url) }
            return nil
        }
        let child = WKWebView(frame: .zero, configuration: configuration)
        child.customUserAgent = Self.safariUserAgent
        child.uiDelegate = self
        child.navigationDelegate = self
        child.allowsBackForwardNavigationGestures = true
        popup = Popup(webView: child)
        return child
    }

    func webViewDidClose(_ webView: WKWebView) {
        if popup?.webView === webView { popup = nil }
    }

    /// Saves through the scoreboard page itself so the login session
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

    func logout() async {
        await ensureScoreboard()
        _ = try? await webView.callAsyncJavaScript(
            "await fetch('/api/logout', {method: 'POST', headers: {'Content-Type': 'application/json'}, body: '{}'}); return true;",
            arguments: [:], in: nil, contentWorld: .page)
        if let cookies = HTTPCookieStorage.shared.cookies(for: scoreboardURL) {
            for cookie in cookies { HTTPCookieStorage.shared.deleteCookie(cookie) }
        }
    }


    struct AuthResult {
        let name: String
        let joinedGroupId: String?
        let inviteError: String?
    }

    private func authResult(_ json: [String: Any]) -> AuthResult {
        AuthResult(name: (json["me"] as? [String: Any])?["name"] as? String ?? "Player",
                   joinedGroupId: json["joinedGroupId"] as? String,
                   inviteError: json["inviteError"] as? String)
    }

    /// Sign in with Apple. Throws ScoreError(needsSetup: true) when this
    /// Apple account has no profile yet — caller shows name setup / claim.
    func appleLogin(token: String, inviteCode: String? = nil) async throws -> AuthResult {
        var payload: [String: Any] = ["identityToken": token]
        if let inviteCode { payload["inviteCode"] = inviteCode }
        let json = try await apiPost("/api/apple-login", payload)
        await syncCookies()
        return authResult(json)
    }

    func appleSignup(token: String, name: String, inviteCode: String? = nil) async throws -> AuthResult {
        var payload: [String: Any] = ["identityToken": token, "name": name]
        if let inviteCode { payload["inviteCode"] = inviteCode }
        let json = try await apiPost("/api/apple-signup", payload)
        await syncCookies()
        return authResult(json)
    }

    func appleClaim(token: String, claimCode: String? = nil, playerId: String? = nil,
                    pin: String? = nil, inviteCode: String? = nil) async throws -> AuthResult {
        var payload: [String: Any] = ["identityToken": token]
        if let claimCode { payload["claimCode"] = claimCode }
        if let playerId { payload["playerId"] = playerId }
        if let pin { payload["pin"] = pin }
        if let inviteCode { payload["inviteCode"] = inviteCode }
        let json = try await apiPost("/api/apple-claim", payload)
        await syncCookies()
        return authResult(json)
    }

    /// Admin: one-time claim code for a legacy profile.
    func claimCode(playerId: String) async throws -> String {
        let json = try await apiPost("/api/admin/claim-code", ["playerId": playerId])
        guard let code = json["claimCode"] as? String
        else { throw ScoreError(message: "Couldn't make a claim code.") }
        return code
    }

    /// Owner/admin: create (or rotate) the group's invite link/code.
    func createInviteCode(groupId: String, rotate: Bool = false) async throws {
        _ = try await apiPost("/api/groups/invite-code",
                              ["groupId": groupId, "rotate": rotate])
    }

    func setAvatar(_ image: String?) async throws {
        await ensureScoreboard()
        let js = """
        const r = await fetch('/api/avatar', {
          method: 'POST', headers: {'Content-Type': 'application/json'},
          body: JSON.stringify({image: image || null})
        });
        const j = await r.json().catch(() => ({}));
        if (!r.ok) return JSON.stringify({ok: false, error: j.error || 'Could not save photo'});
        return JSON.stringify({ok: true});
        """
        let raw = try await webView.callAsyncJavaScript(
            js, arguments: ["image": image ?? ""], in: nil, contentWorld: .page)
        guard let text = raw as? String, let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["ok"] as? Bool == true
        else { throw ScoreError(message: "Couldn't save photo. Log in first.") }
    }

    /// POST JSON to the scoreboard API through the web view so the login
    /// session cookie is used. Returns parsed JSON object.
    func apiPost(_ path: String, _ payload: [String: Any]) async throws -> [String: Any] {
        await ensureScoreboard()
        let data = try JSONSerialization.data(withJSONObject: payload)
        let body = String(data: data, encoding: .utf8) ?? "{}"
        let js = """
        const r = await fetch(path, {
          method: 'POST',
          headers: {'Content-Type': 'application/json'},
          body: body
        });
        const j = await r.json().catch(() => ({}));
        if (!r.ok) return JSON.stringify({...j, ok: false, error: j.error || 'Request failed'});
        return JSON.stringify(j);
        """
        let raw = try await webView.callAsyncJavaScript(
            js, arguments: ["path": path, "body": body], in: nil, contentWorld: .page)
        guard let text = raw as? String, let d = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        else { throw ScoreError(message: "Request failed. Try again.") }
        if json["ok"] as? Bool == false {
            throw ScoreError(message: json["error"] as? String ?? "Request failed.",
                             needsSetup: json["needsSetup"] as? Bool ?? false)
        }
        return json
    }

    func createGroup(name: String) async throws -> String {
        let json = try await apiPost("/api/groups", ["name": name])
        guard let group = json["group"] as? [String: Any], let id = group["id"] as? String
        else { throw ScoreError(message: "Couldn't create the group.") }
        return id
    }
    func joinGroup(code: String) async throws -> String {
        let json = try await apiPost("/api/groups/join", ["code": code])
        guard let group = json["group"] as? [String: Any], let id = group["id"] as? String
        else { throw ScoreError(message: "Couldn't join that group.") }
        return id
    }
    func addGame(groupId: String, name: String, url: String,
                 lowerWins: Bool, max: Double?) async throws {
        var payload: [String: Any] = ["groupId": groupId, "name": name,
                                      "url": url, "lowerWins": lowerWins]
        if let max { payload["max"] = max }
        _ = try await apiPost("/api/groups/games", payload)
    }
    /// Leave a group; returns the group to show next.
    func leaveGroup(groupId: String) async throws -> String {
        let json = try await apiPost("/api/groups/leave", ["groupId": groupId])
        return json["nextGroupId"] as? String ?? "main"
    }
    func removeGame(groupId: String, gameId: String) async throws {
        _ = try await apiPost("/api/groups/games/remove",
                              ["groupId": groupId, "gameId": gameId])
    }
    func updateProfile(name: String) async throws -> String {
        let json = try await apiPost("/api/profile", ["name": name])
        return (json["me"] as? [String: Any])?["name"] as? String ?? name
    }
    func resetStandings(groupId: String) async throws {
        _ = try await apiPost("/api/groups/reset-standings", ["groupId": groupId])
    }
    func submitScore(game: String, score: Double, groupId: String = "main") async throws {
        _ = try await apiPost("/api/manual-score",
                              ["groupId": groupId, "game": game, "score": score])
    }

}

struct WebView: UIViewRepresentable {
    @ObservedObject var model: WebViewModel

    func makeUIView(context: Context) -> WKWebView { model.webView }

    func updateUIView(_ view: WKWebView, context: Context) {}
}
