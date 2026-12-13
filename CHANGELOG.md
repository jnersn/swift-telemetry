# Changelog

The project uses semantic versioning. Before 1.0.0, a minor version may change the `Telemetry` API or the parameters sent with each signal.

## 0.4.0

- `Telemetry.start(..., storeEnvironmentKey:)` sets the name of the parameter that carries the store environment. The default is `SwiftTelemetry.storeEnvironment`; 0.3.0 sent it as `Nordlate.storeEnvironment`, so dashboards that filter on the old name need the new one or an explicit `storeEnvironmentKey`. An empty key falls back to the default.
- `Telemetry.defaultStoreEnvironmentKey` exposes the default key.

## 0.3.0

- Every signal carries the store environment (`production`, `sandbox`, `xcode`, `direct` or `unknown`). It starts from the receipt check and is refined from `AppTransaction.shared.environment` without making `start` wait.
- `Telemetry.start(..., distribution: .direct)` marks direct-download (Developer ID) builds; the default is `.appStore`.
- `Telemetry.transactionEnvironment(of:)` returns the environment of a single purchase transaction.
- `Telemetry.storeEnvironment` shows the current value.

## 0.2.0

- TestFlight builds no longer send into live numbers: they send with `isTestMode` set to true. App Store and direct builds send live; DEBUG builds send nothing unless `-TelemetryTestMode` or `forceTestMode: true` is given, and then in test mode. XCTest, UI tests and previews never send.
- The run context is detected at start (the receipt name on iOS, an `AppTransaction` check on macOS). On macOS, events tracked before the check resolves are buffered, up to 50, and nothing is sent if it fails.
- `Telemetry.runContext` shows the detected context.

## 0.1.0

First release.

- `Telemetry`: usage analytics on TelemetryDeck with no persistent identifier. A constant user ID replaces the hashed device ID, and the SDK's stored usage history is redacted before sending.
- Events are `TelemetryEvent` values whose properties are only `.label`, `.flag` and bucketed ranges; invalid properties are stripped.
- `Telemetry.isEnabled` and `TelemetrySettingsRow`: an opt-out switch that stops sending at once and deletes queued events.
- Nothing is sent in XCTest, SwiftUI previews or, by default, DEBUG builds.
