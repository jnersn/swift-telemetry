import Foundation
import TelemetryDeck

/// The analytics backend. Kept internal so a future switch away from
/// TelemetryDeck stays inside this package, and tests can inject a fake.
protocol TelemetryBackend: Sendable {
    /// Starts the backend. Must not use any persistent or device-derived identifier.
    /// `testMode` is set explicitly on every signal (TelemetryDeck `isTestMode`).
    func start(appID: String, testMode: Bool)
    /// Sends one already-sanitized event.
    func send(name: String, parameters: [String: String])
    /// Stops sending and discards every queued (in-memory and on-disk) event. Safe to call when not started.
    func stop()
}

/// TelemetryDeck implementation.
struct TelemetryDeckBackend: TelemetryBackend {
    /// Constant user value. TelemetryDeck hashes it, so every device in every app
    /// shows up as the same single "user": distinct-user counts are intentionally meaningless.
    static let anonymousUserID = "anonymous"

    /// Hook for tests (custom URLSession, faster transmit interval).
    var adjust: @Sendable (TelemetryDeck.Config) -> Void = { _ in }

    /// Builds the SDK configuration with all identifying and non-essential automatic signals turned off.
    static func makeConfiguration(appID: String, testMode: Bool) -> TelemetryDeck.Config {
        let config = TelemetryDeck.Config(appID: appID)
        // Explicit, so the SDK never infers it from DEBUG.
        config.testMode = testMode
        // Replaces the SDK default (identifierForVendor / persisted random UUID).
        config.defaultUser = anonymousUserID
        // No automatic "Session.started" signal on every launch/foreground (event budget).
        config.sendNewSessionBeganSignal = false
        // No persisted retention stats (first session date, days used, session counts).
        config.sessionStatsEnabled = false
        // The SDK's SessionManager still observes foreground events and attaches stored
        // session/day statistics to every signal, whatever `sessionStatsEnabled` says.
        // Enrichers run after the default payload, so this overwrites those values.
        config.metadataEnrichers = [UsageHistoryRedactor()]
        return config
    }

    func start(appID: String, testMode: Bool) {
        let config = Self.makeConfiguration(appID: appID, testMode: testMode)
        adjust(config)
        TelemetryDeck.initialize(config: config)
    }

    func send(name: String, parameters: [String: String]) {
        TelemetryDeck.signal(name, parameters: parameters)
    }

    func stop() {
        if TelemetryManager.isInitialized {
            TelemetryDeck.terminate()  // drops the in-memory queue
        }
        // The SDK persists unsent signals here when the app goes to background / terminates.
        if let caches = try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
            try? FileManager.default.removeItem(at: caches.appendingPathComponent("telemetrysignalcache"))
        }
    }
}

/// Replaces the SDK's stored usage-history parameters with a constant before sending.
struct UsageHistoryRedactor: SignalEnricher {
    static let redactedValue = "off"
    static let keys = [
        "TelemetryDeck.Acquisition.firstSessionDate",
        "TelemetryDeck.Retention.averageSessionSeconds",
        "TelemetryDeck.Retention.distinctDaysUsed",
        "TelemetryDeck.Retention.distinctDaysUsedLastMonth",
        "TelemetryDeck.Retention.totalSessionsCount",
        "TelemetryDeck.Retention.previousSessionSeconds",
    ]

    func enrich(signalType: String, for clientUser: String?, floatValue: Double?) -> [String: String] {
        Dictionary(uniqueKeysWithValues: Self.keys.map { ($0, Self.redactedValue) })
    }
}
