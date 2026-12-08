# Building the IPA without a Mac

Everything is built on **GitHub-hosted macOS runners**. You never need your own Mac.

## 1. Get the IPA

1. Push to `main`, to any `claude/**` branch, or open the **Actions** tab → *Build EARTHWATCH IPA* → **Run workflow**.
2. The workflow:
   1. runs the `EarthwatchCore` unit tests (`swift test`),
   2. generates `EarthwatchOS.xcodeproj` from `project.yml` with XcodeGen,
   3. runs the app's unit tests on an iPhone simulator,
   4. archives a **Release, unsigned** build for `iphoneos`,
   5. zips `Payload/EarthwatchOS.app` into `EarthwatchOS-0.3.0-3-unsigned.ipa`.
3. Open the finished run and download the **EarthwatchOS-ipa** artifact (a zip containing the `.ipa` and `SHA256SUMS.txt`).
4. To publish a downloadable release instead, push a tag: `git tag v0.3.0 && git push origin v0.3.0`. The IPA is attached to a GitHub Release automatically.

## 2. Install with Signulous

1. Unzip the artifact so you have the `.ipa` file on your iPhone (Files app) or computer.
2. In Signulous, choose **Upload / Sign IPA**, select the `.ipa`, and sign it with your registered device certificate.
3. Install from the Signulous app list. On first launch iOS asks for Face ID, camera, photos, microphone, speech and notification permissions as each feature is used.

The IPA is unsigned on purpose: Signulous re-signs it with its own certificate and provisioning profile. Bundle ID: `com.zmf.earthwatch.os` (Signulous may rewrite it).

### Entitlements note
The app uses only capabilities that work with standard ad-hoc / enterprise style re-signing: no iCloud, no push notifications, no App Groups, no HealthKit. Background refresh (`BGTaskScheduler`) works after re-signing, but iOS decides when it runs.

## 3. Build locally (optional, needs a Mac)

```bash
brew install xcodegen
xcodegen generate
open EarthwatchOS.xcodeproj
```

Core logic can be tested on any machine with a Swift 5.9+ toolchain that has CryptoKit (macOS): `cd Core && swift test`.

## Project layout

| Path | Contents |
|---|---|
| `project.yml` | XcodeGen spec (iOS 17+, iPhone, SwiftUI) |
| `Core/` | `EarthwatchCore` Swift package: genealogy, GEDCOM, research verification, safety, observatory, face math, feeds, encrypted SQLite store |
| `Core/Tests/` | Core unit tests (run on CI) |
| `App/` | SwiftUI app: OS shell (`OS/`), nine apps (`Apps/`), services (`Services/`) |
| `AppTests/` | App-level tests run on the iOS simulator |
| `.github/workflows/build-ipa.yml` | macOS CI → unsigned IPA |
