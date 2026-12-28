import SwiftUI

@main
struct DailyGamesApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

struct ContentView: View {
    var body: some View {
        VStack(spacing: 16) {
            Text("🏆 Daily Games").font(.largeTitle.bold())
            Text("Open Messages and tap the Daily Games icon in the app drawer to play in the thread.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            Link("Open the scoreboard", destination: URL(string: "https://daily-games-scoreboard.vercel.app")!)
        }.padding()
    }
}
