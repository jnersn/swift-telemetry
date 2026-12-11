import Foundation
import StoreKit

/// Testable core behind the ``Telemetry`` facade.
final class TelemetryCore: @unchecked Sendable {
    static let enabledKey = "SwiftTelemetry.isEnabled"

    private let backend: TelemetryBackend
    private let environment: TelemetryEnvironment
    private let defaults: UserDefaults
    private let lock = NSLock()

    /// Set by `start` once the environment allows sending.
    private var appID: String?
    private var testMode = false
    /// False until the run context is known; the backend never starts before.
    private var contextResolved = false
    private var resolvedContext: TelemetryRunContext?
    /// The pending macOS store check, if any (exposed for tests).
    private(set) var verificationTask: Task<Void, Never>?
    private var backendRunning = false
    private var storeEnvironment: TelemetryStoreEnvironment = .unknown
    private var distribution: TelemetryDistribution = .appStore
    /// The pending `AppTransaction` refinement of `storeEnvironment`, if any (exposed for tests).
    private(set) var storeEnvironmentTask: Task<Void, Never>?
    static let defaultStoreEnvironmentKey = "SwiftTelemetry.storeEnvironment"
    private var storeEnvironmentKey = TelemetryCore.defaultStoreEnvironmentKey
    /// Events tracked while the macOS store check is pending; flushed on success, dropped otherwise.
    private var pendingEvents: [(name: String, parameters: [String: String])] = []
    private var verificationPending = false
    private static let maxPendingEvents = 50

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
                pendingEvents = []
                backend.stop()
            }
        }
    }

    var runContext: TelemetryRunContext {
        lock.lock(); defer { lock.unlock() }
        return resolvedContext ?? environment.runContext
    }

    var currentStoreEnvironment: TelemetryStoreEnvironment {
        lock.lock(); defer { lock.unlock() }
        return storeEnvironment
    }

    func start(appID: String, isUITest: Bool, forceTestMode: Bool = false, distribution: TelemetryDistribution = .appStore,
               storeEnvironmentKey: String = TelemetryCore.defaultStoreEnvironmentKey) {
        lock.lock(); defer { lock.unlock() }
        guard !isUITest else { return }
        self.appID = appID
        self.distribution = distribution
        self.storeEnvironmentKey = storeEnvironmentKey.isEmpty ? Self.defaultStoreEnvironmentKey : storeEnvironmentKey
        storeEnvironment = environment.fastStoreEnvironment(distribution: distribution)
        if environment.runContext == .unknown {
            // The check sends nothing, so it runs even when disabled: a later opt-in needs the context.
            if !isEnabledLocked { backend.stop() }
            verificationPending = true
            let check = environment.sandboxCheck
            verificationTask = Task { [self] in
                let sandbox = await check()
                finishVerification(sandbox: sandbox)
            }
            return
        }
        guard let testMode = environment.testMode(forceTestMode: forceTestMode) else { return }
        self.testMode = testMode
        contextResolved = true
        refineStoreEnvironmentLocked()
        if isEnabledLocked {
            startBackendIfPossible()
        } else {
            // Clear leftovers from a previous session so they are not sent after a later opt-in.
            backend.stop()
        }
    }

    /// Replaces the fast guess with `AppTransaction.shared.environment` once it resolves. Never blocks start.
    /// Skipped for direct downloads and Xcode runs, where the fast value is already definitive.
    private func refineStoreEnvironmentLocked() {
        guard distribution == .appStore, storeEnvironment != .xcode else { return }
        let check = environment.appTransactionEnvironment
        storeEnvironmentTask = Task { [self] in
            guard let resolved = await check(), resolved != .unknown else { return }
            applyResolved(resolved)
        }
    }

    private func applyResolved(_ resolved: TelemetryStoreEnvironment) {
        lock.lock(); defer { lock.unlock() }
        storeEnvironment = resolved
    }

    private func finishVerification(sandbox: Bool?) {
        lock.lock(); defer { lock.unlock() }
        // Unknown (check failed): send nothing, never live.
        verificationPending = false
        guard let sandbox else { pendingEvents = []; return }
        resolvedContext = sandbox ? .testFlight : .production
        if distribution == .appStore { storeEnvironment = sandbox ? .sandbox : .production }
        testMode = sandbox
        contextResolved = true
        if isEnabledLocked {
            startBackendIfPossible()
            for event in pendingEvents { send(event) }
        }
        pendingEvents = []
    }

    func track(_ event: some TelemetryEvent) {
        lock.lock(); defer { lock.unlock() }
        guard isEnabledLocked, backendRunning || verificationPending,
              let clean = TelemetryEventSanitizer.sanitize(name: event.name, properties: event.properties)
        else { return }
        if !backendRunning {
            if pendingEvents.count < Self.maxPendingEvents { pendingEvents.append(clean) }
            return
        }
        send(clean)
    }

    /// Tags the signal with the store environment. Caller holds the lock.
    private func send(_ event: (name: String, parameters: [String: String])) {
        var parameters = event.parameters
        parameters[storeEnvironmentKey] = storeEnvironment.rawValue
        backend.send(name: event.name, parameters: parameters)
    }

    private var isEnabledLocked: Bool { defaults.object(forKey: Self.enabledKey) as? Bool ?? true }

    private func startBackendIfPossible() {
        guard let appID, contextResolved, !backendRunning else { return }
        backendRunning = true
        backend.start(appID: appID, testMode: testMode)
    }
}

/// Privacy-first usage analytics. See the README for conventions.
public enum Telemetry {
    private static let core = TelemetryCore(backend: TelemetryDeckBackend(), environment: .current)

    /// Default parameter key used to attach the store environment to every signal.
    public static let defaultStoreEnvironmentKey = TelemetryCore.defaultStoreEnvironmentKey

    /// Starts analytics for the given TelemetryDeck app ID.
    ///
    /// App Store and direct-download builds send live events. TestFlight builds send TelemetryDeck
    /// test-mode events. DEBUG builds send nothing unless launched with `-TelemetryTestMode` or
    /// `forceTestMode` is `true`, and then send test-mode events. Nothing is sent in XCTest runs,
    /// SwiftUI previews, when `isUITest` is `true`, or when the user has turned analytics off.
    /// No persistent identifier is ever sent.
    /// - Parameter isUITest: Pass `true` when the app is launched by UI tests (e.g. from a launch argument).
    /// - Parameter forceTestMode: Lets a DEBUG build send test-mode events. Ignored in release builds.
    /// - Parameter distribution: `.direct` for Developer ID / direct-download builds, so signals carry
    ///   `storeEnvironmentKey` = `direct`. Defaults to `.appStore`.
    /// - Parameter storeEnvironmentKey: Parameter name for the attached store environment.
    ///   Defaults to ``defaultStoreEnvironmentKey`` (`"SwiftTelemetry.storeEnvironment"`).
    ///
    /// Every signal carries the store environment (`production`, `sandbox`, `xcode`, `direct`,
    /// `unknown`). It starts from the receipt check and is refined asynchronously from
    /// `AppTransaction.shared.environment`; start never waits for it.
    public static func start(appID: String, isUITest: Bool = false, forceTestMode: Bool = false,
                             distribution: TelemetryDistribution = .appStore,
                             storeEnvironmentKey: String = defaultStoreEnvironmentKey) {
        core.start(appID: appID, isUITest: isUITest, forceTestMode: forceTestMode,
                   distribution: distribution, storeEnvironmentKey: storeEnvironmentKey)
    }

    /// The store environment currently attached to signals, for diagnostics.
    public static var storeEnvironment: TelemetryStoreEnvironment { core.currentStoreEnvironment }

    /// The environment of a single purchase. Authoritative for that purchase even if `AppTransaction`
    /// had not resolved at launch. Add it to purchase events, e.g.
    /// `"transactionEnvironment": .label(Telemetry.transactionEnvironment(of: transaction).rawValue)`.
    public static func transactionEnvironment(of transaction: Transaction) -> TelemetryStoreEnvironment {
        TelemetryStoreEnvironment(transaction.environment)
    }

    /// How this process was classified at start, for diagnostics (e.g. a hidden debug row).
    public static var runContext: TelemetryRunContext { core.runContext }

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
