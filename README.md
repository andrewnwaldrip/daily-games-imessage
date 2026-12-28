# Daily Games — iMessage app

GamePigeon-style: opens inside the group chat, shows live standings from
https://daily-games-scoreboard.vercel.app/api/state, and sends a board bubble
into the thread. Score logging still happens on the site (link in the app).
App icon: `App/Assets.xcassets/AppIcon.appiconset/icon-1024.png` (1024x1024).

## CI (no Mac needed)
`.github/workflows/build.yml` runs on every push: XcodeGen, unsigned
simulator build, boot iPhone simulator, install, launch, screenshot
artifact (`simulator-screenshot`). Green run + screenshot = compiles and runs.

## Launch to TestFlight — Drew's steps (one time)
1. Enroll in Apple Developer Program ($99/yr): developer.apple.com/programs.
2. App Store Connect: My Apps -> + -> New App. Platform iOS, name
   "Daily Games", bundle ID `com.drewhou.dailygames` (register it first under
   Certificates, Identifiers & Profiles if prompted; also register
   `com.drewhou.dailygames.messages` for the extension).
3. App Store Connect -> Users and Access -> Integrations -> App Store Connect
   API -> generate a key with **Admin** access (needed for automatic signing).
   Download the `.p8` once; note Key ID and Issuer ID.
4. GitHub repo -> Settings -> Secrets and variables -> Actions -> add:
   - `APPLE_TEAM_ID` (10-char Team ID, developer.apple.com -> Membership)
   - `ASC_KEY_ID`
   - `ASC_ISSUER_ID`
   - `ASC_KEY_P8_BASE64` (base64 of the .p8 file)
5. GitHub repo -> Actions -> "TestFlight (manual)" -> Run workflow.
   Archives with automatic signing, uploads to TestFlight.
6. App Store Connect -> TestFlight: add testers (Jaeden/Austin/Seth/Brother
   by email), answer export compliance (HTTPS only = exempt), beta review
   if external testers.
7. Install via TestFlight app; Messages -> + -> Daily Games.
   Builds expire after 90 days; re-run workflow to renew.

No public App Store listing needed.

## Local build (optional, needs a Mac)
1. `brew install xcodegen`, `xcodegen generate`, open `DailyGames.xcodeproj`.
2. Signing & Capabilities: pick your team for BOTH targets.
3. Run on iPhone, Messages -> + -> Daily Games.

## Next steps if it lands
- Log scores in-thread (PIN login against /api/login + /api/submit).
- Live-updating bubble via MSMessage session.
