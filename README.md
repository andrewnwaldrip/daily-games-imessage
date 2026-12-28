# Daily Games — iMessage app

GamePigeon-style: opens inside the group chat, shows live standings from
https://daily-games-scoreboard.vercel.app/api/state, and sends a board bubble
into the thread. Score logging still happens on the site (link in the app).

## Build it (on your Mac)
1. Install XcodeGen: `brew install xcodegen`
2. In this folder: `xcodegen generate` then `open DailyGames.xcodeproj`
3. Signing & Capabilities: pick your team for BOTH targets
   (DailyGames + MessagesExtension). Bundle IDs are
   `com.drewhou.dailygames` / `com.drewhou.dailygames.messages` — change the
   prefix in project.yml if Apple says they're taken.
4. Run on your iPhone, open Messages, tap + → Daily Games.

## Get it to the group
- Needs Apple Developer Program ($99/yr) for TestFlight.
- Archive in Xcode → Distribute → TestFlight, invite Jaeden/Austin/Seth/Brother
  by email. Builds expire after 90 days; re-upload to renew.
- No public App Store listing needed.

## Next steps if it lands
- Log scores in-thread (needs PIN login against /api/login + /api/submit).
- Live-updating bubble via MSMessage session (each send updates the same bubble).
- App icon (1024px) — required for TestFlight.

## No Mac? Cloud build
`.github/workflows/build.yml` builds on a GitHub macOS runner (free for public
repos, included minutes for private). Push this folder to a GitHub repo and
the workflow proves it compiles. For TestFlight, add signing secrets
(certificate + provisioning profiles + App Store Connect API key) and the
archive/upload step — no Mac needed at any point.
