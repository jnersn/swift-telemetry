import Foundation

/// Testable core behind the ``Telemetry`` facade.
final class TelemetryCore: @unchecked Sendable {
    static let enabledKey = "SwiftTelemetry.isEnabled"

    private let backend: TelemetryBackend
    private let environment: TelemetryEnvironment
    private let defaults: UserDefaults
    private let lock = NSLock()

    /// Set by `start` once the environment allows sending.
    private var appID: String?
    private var backendRunning = false

    init(backend: TelemetryBackend, environment: TelemetryEnvironment, defaults: UserDefaults = .standard) {
        self.backend = backend
        self.environment = environment
        self.defaults = defaults
    }

    var isEnabled: Bool {
        get { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }
        set {
            lock.lock(); defer { lock.unlock() }
            defaults.set(newValue, forKey: Self.enabledKey)
            if newValue {
                startBackendIfPossible()
            } else {
                // Stop immediately and drop anything queued, even from an earlier launch.
                backendRunning = false
                backend.stop()
            }
        }
    }

    func start(appID: String, isUITest: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard environment.allowsSending, !isUITest else { return }
        self.appID = appID
        if isEnabledLocked {
            startBackendIfPossible()
        } else {
            // Clear leftovers from a previous session so they are not sent after a later opt-in.
            backend.stop()
        }
    }

    func track(_ event: some TelemetryEvent) {
        lock.lock(); defer { lock.unlock() }
        guard backendRunning, isEnabledLocked,
              let clean = TelemetryEventSanitizer.sanitize(name: event.name, properties: event.properties)
        else { return }
        backend.send(name: clean.name, parameters: clean.parameters)
    }

    private var isEnabledLocked: Bool { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }

    private func startBackendIfPossible() {
        guard let appID, !backendRunning else { return }
        backendRunning = true
        backend.start(appID: appID)
    }
}

/// Privacy-first usage analytics. See the README for conventions.
public enum Telemetry {
    private static let core = TelemetryCore(backend: TelemetryDeckBackend(), environment: .current)

    /// Starts analytics for the given TelemetryDeck app ID.
    ///
    /// Does nothing in DEBUG builds, XCTest runs, SwiftUI previews, when `isUITest` is `true`,
    /// or when the user has turned analytics off. No persistent identifier is ever sent.
    /// - Parameter isUITest: Pass `true` when the app is launched by UI tests (e.g. from a launch argument).
    public static func start(appID: String, isUITest: Bool = false) {
        core.start(appID: appID, isUITest: isUITest)
    }

    /// Records an event. Does nothing when analytics are disabled or not started.
    public static func track(_ event: some TelemetryEvent) {
        core.track(event)
    }

    /// Whether the user shares anonymous usage stats. Stored per device in `UserDefaults`, default `true`.
    /// Setting `false` stops sending immediately and drops queued events.
    public static var isEnabled: Bool {
        get { core.isEnabled }
        set { core.isEnabled = newValue }
    }

    /// Groups a count into a range label. `edges` are inclusive upper bounds of each bucket.
    ///
    /// `bucket(37, edges: [0, 10, 50, 200])` is `"11–50"`; `0` gives `"0"`, `5` gives `"1–10"`,
    /// `500` gives `"200+"`. Edges are sorted and de-duplicated; empty edges give `"any"`.
    public static func bucket(_ value: Int, edges: [Int]) -> String {
        let edges = Array(Set(edges)).sorted()
        guard let first = edges.first, let last = edges.last else { return "any" }
        if value <= first { return first <= 0 ? "\(first)" : "0–\(first)" }
        for (previous, edge) in zip(edges, edges.dropFirst()) where value <= edge {
            return previous + 1 == edge ? "\(edge)" : "\(previous + 1)–\(edge)"
        }
        return "\(last)+"
    }
}
