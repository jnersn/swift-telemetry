# swift-telemetry

Privacy-first usage analytics for Swift apps (iOS 17+ and macOS 15+), built on the [TelemetryDeck Swift SDK](https://github.com/TelemetryDeck/SwiftSDK) (pinned to `exact: "2.14.2"` so SDK updates cannot silently change identifier or retention defaults before the privacy tests verify them; the package minimums are iOS 17 / macOS 15). The backend sits behind an internal protocol, so a later switch stays inside this package.

**Model:** on by default, opt-out toggle in each app's Settings, no consent prompt. This is defensible because nothing identifying is sent: no persistent device or user identifier, no cookies, no content, only counts and grouped values.

## Usage

```swift
import SwiftTelemetry

// App init: no-op in XCTest, SwiftUI previews, when the user opted out, and in DEBUG unless test mode is requested.
Telemetry.start(appID: "YOUR-TELEMETRYDECK-APP-ID")
// UI tests: Telemetry.start(appID: "...", isUITest: ProcessInfo.processInfo.arguments.contains("-uiTesting"))

struct PurchaseCompleted: TelemetryEvent {
    let plan: String
    let sessionsBucket: Int
    var name: String { "purchaseCompleted" }
    var properties: [String: TelemetryValue] {
        ["plan": .label(plan),
         "sessions": .bucket(sessionsBucket, edges: [0, 10, 50, 200])]  // "0", "1–10", "11–50", "51–200", "200+"
    }
}
Telemetry.track(PurchaseCompleted(plan: "yearly", sessionsBucket: 37))

// Settings screen
Form { Section { TelemetrySettingsRow() } }
```

`Telemetry.isEnabled` (UserDefaults, per device, default `true`). Turning it off stops sending immediately, shuts the SDK down and deletes queued events, including the SDK's on-disk queue. Turning it on resumes.

## Run contexts and test mode

TelemetryDeck tags every event with `isTestMode`; the dashboard toggle shows live and test data separately. The package sets it explicitly on every signal.

| Run context | Sends? | `isTestMode` |
|---|---|---|
| App Store build, direct-download build (no sandbox receipt) | Yes | `"false"` |
| TestFlight (`appStoreReceiptURL` is `sandboxReceipt`) | Yes | `"true"` |
| DEBUG build | No; yes with `-TelemetryTestMode` launch argument or `Telemetry.start(..., forceTestMode: true)` | `"true"` |
| XCTest / UI tests / SwiftUI previews | Never, not even with the flag | n/a |
| User turned analytics off | Never | n/a |

On iOS, TestFlight is detected synchronously from the receipt name (`sandboxReceipt`). On macOS the receipt is `Contents/_MASReceipt/receipt` for App Store and TestFlight alike, so a build with a receipt is classified by an asynchronous `AppTransaction.shared` check (`environment == .sandbox`): events tracked meanwhile (up to 50) are buffered and sent once it resolves, and nothing is sent if it fails (never live). A build without a receipt (Developer ID direct download) is production immediately. During the check `Telemetry.runContext` is `.unknown`.

The flag has no effect in release builds. To see test data, switch the TelemetryDeck dashboard to **Test Mode** (toggle in the app's dashboard header). `Telemetry.runContext` (`.production`, `.testFlight`, `.debug`, `.testsOrPreview`) is available for diagnostics, e.g. a hidden debug row.

## Store environment

Every signal carries `SwiftTelemetry.storeEnvironment` (customizable via `Telemetry.start(..., storeEnvironmentKey:)`): `production`, `sandbox` (TestFlight, App Review), `xcode`, `direct` or `unknown`. It starts from the receipt check (TestFlight → `sandbox`, release → `production`, DEBUG → `xcode`) and is refined asynchronously from `AppTransaction.shared.environment`. `start` never waits for it, so the first signals may carry the fast value. On macOS, builds with a receipt use the existing store check (`sandbox` / `production`; `unknown` until it resolves, and those signals are buffered). `Telemetry.storeEnvironment` shows the current value.

Direct-download (Developer ID) builds pass `Telemetry.start(appID: "...", distribution: .direct)` and report `direct`; the default is `.appStore`. Test mode is unchanged.

For purchases, `Telemetry.transactionEnvironment(of: transaction)` returns the environment of that single `Transaction`. It is authoritative for the purchase even if `AppTransaction` had not resolved at launch. Add it to the event:

```swift
"transactionEnvironment": .label(Telemetry.transactionEnvironment(of: transaction).rawValue)
```

## How identification is avoided

- `defaultUser` is replaced with the constant `"anonymous"` (the SDK default is the `identifierForVendor` or a persisted random UUID). The SDK hashes it, so every device looks like the same single user. **Distinct-user counts in TelemetryDeck are therefore meaningless**; design questions around event counts.
- A test captures a really transmitted signal and checks `clientUser` equals the hash of the constant and not the SDK's persisted ID.
- `sendNewSessionBeganSignal` and `sessionStatsEnabled` are off (event budget). The SDK's session manager can still keep local session/day statistics in its own `UserDefaults` suite regardless of that flag, so the package overwrites every `TelemetryDeck.Retention.*` and `TelemetryDeck.Acquisition.firstSessionDate` parameter with the constant `off` before sending; a test checks this. Nothing of that history leaves the device. The SDK's session ID is a random UUID per launch (or after 5 min in background on iOS). Known remaining SDK behaviour: it may still store session and day statistics locally (never sent, see above).
- The SDK also attaches default parameters: app/OS version, device model/platform, language, locale, region, color scheme, accessibility and calendar settings, run context (TestFlight/App Store/simulator).

## Conventions

**Event names:** `lowerCamelCase`, verb at the end: `trialDayStarted`, `purchaseCompleted`, `exportUsed`. Names and property keys must match `[a-z][A-Za-z0-9]*`, max 40 characters, and must not be one of TelemetryDeck's reserved names (`type`, `platform`, `locale`, `appVersion`, ...), or the event/property is dropped.

**What may be sent:** only `.label` (short code-like token: letters, digits, `_ - . + –`, no spaces, max 40 chars), `.flag` (bool) and `.range` (only `bucket` output such as `11–50`, `200+`, `0`). Never content: prompts, file names, document titles, text a user typed, or IDs. Invalid properties are silently stripped; max 20 per event.

**Event budget:** send only meaningful events (trial day reached, purchase, feature used for the first time). Never screen views or every click. Prefer one event with a bucketed property over many events. Do not send events in loops or on timers.

## App Store privacy label (per app)

- Data type: **Usage Data – Product Interaction**; used for **Analytics**; **not linked to the user's identity**; **not used for tracking**.
- Add **Diagnostics** only if you consider the default parameters (OS version, device model) as such; if in doubt, declare it with the same answers (not linked, not tracking, Analytics).

## Privacy-policy paragraph (template)

> **Usage statistics.** {App} can send anonymous usage statistics (for example that a trial day was reached or that export was used) to TelemetryDeck, a privacy-focused analytics service based in Germany. The data contains counts and grouped values, the app version, and basic device information such as OS version and device model. It contains no personal data, no content you create, and no identifier that could recognise you or your device across sessions; it is not used for tracking or advertising. You can turn this off at any time in Settings → "Share anonymous usage stats".

## `PrivacyInfo.xcprivacy` checklist

- [ ] TelemetryDeck's manifest ships inside the SDK (UserDefaults reason `CA92.1`; collected types Product Interaction and Device ID, not linked, not tracking, purpose Analytics). Check that Xcode's privacy report for the archive includes it.
- [ ] App manifest: `NSPrivacyTracking` is `false`; no tracking domains.
- [ ] App manifest declares Product Interaction (not linked, not tracking, Analytics). Keep the "Device ID" declaration in line with the SDK's manifest, even though this package does not send a device identifier.
- [ ] The app's own required-reason API declarations (UserDefaults etc.) are present.
- [ ] Privacy policy and App Store privacy label match this document.

## Development

```
swift build && swift test
xcodebuild -scheme SwiftTelemetry -destination 'generic/platform=iOS' build
```

Lint with `swiftlint` in the repository root (not with `--config`, which ignores the config in `Tests`). An error fails the Lint workflow. `.swiftlint-base.yml` and `Tests/.swiftlint.yml` are shared copies and are not edited here.

MIT licensed.
