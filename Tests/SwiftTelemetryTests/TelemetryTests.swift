import CryptoKit
import XCTest
@testable import SwiftTelemetry

final class FakeBackend: TelemetryBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var _started: [String] = []
    private var _sent: [(String, [String: String])] = []
    private var _stops = 0
    private var _modes: [Bool] = []
    var modes: [Bool] { lock.withLock { _modes } }
    var started: [String] { lock.withLock { _started } }
    var sent: [(name: String, parameters: [String: String])] { lock.withLock { _sent } }
    var stops: Int { lock.withLock { _stops } }
    func start(appID: String, testMode: Bool) { lock.withLock { _started.append(appID); _modes.append(testMode) } }
    func send(name: String, parameters: [String: String]) { lock.withLock { _sent.append((name, parameters)) } }
    func stop() { lock.withLock { _stops += 1 } }
}

struct TestEvent: TelemetryEvent {
    var name: String
    var properties: [String: TelemetryValue] = [:]
}

final class TelemetryTests: XCTestCase {
    private var defaults: UserDefaults!
    private let live = TelemetryEnvironment(isDebugBuild: false, isRunningTests: false, isPreview: false)

    override func setUp() {
        defaults = UserDefaults(suiteName: "SwiftTelemetryTests.\(UUID().uuidString)")
    }

    private func makeCore(_ env: TelemetryEnvironment? = nil) -> (TelemetryCore, FakeBackend) {
        let backend = FakeBackend()
        return (TelemetryCore(backend: backend, environment: env ?? live, defaults: defaults), backend)
    }

    // MARK: Environments never call the backend

    func testDebugTestAndPreviewEnvironmentsNeverCallBackend() {
        for env in [
            TelemetryEnvironment(isDebugBuild: true, isRunningTests: false, isPreview: false),
            TelemetryEnvironment(isDebugBuild: false, isRunningTests: true, isPreview: false),
            TelemetryEnvironment(isDebugBuild: false, isRunningTests: false, isPreview: true),
        ] {
            let (core, backend) = makeCore(env)
            core.start(appID: "app", isUITest: false)
            core.track(TestEvent(name: "purchaseCompleted"))
            XCTAssertTrue(backend.started.isEmpty)
            XCTAssertTrue(backend.sent.isEmpty)
        }
    }

    func testExplicitUITestFlagNeverCallsBackend() {
        let (core, backend) = makeCore()
        core.start(appID: "app", isUITest: true)
        core.track(TestEvent(name: "purchaseCompleted"))
        XCTAssertTrue(backend.started.isEmpty)
        XCTAssertTrue(backend.sent.isEmpty)
    }

    // MARK: Run context table

    private func env(debug: Bool = false, tests: Bool = false, preview: Bool = false,
                     testFlight: Bool = false, flag: Bool = false,
                     receipt: TelemetryReceiptKind? = nil,
                     sandbox: Bool? = nil) -> TelemetryEnvironment {
        TelemetryEnvironment(isDebugBuild: debug, isRunningTests: tests, isPreview: preview,
                             receipt: receipt ?? (testFlight ? .testFlight : .production),
                             sandboxCheck: { sandbox },
                             hasTestModeLaunchArgument: flag)
    }

    private func started(_ e: TelemetryEnvironment, force: Bool = false, uiTest: Bool = false) -> FakeBackend {
        let (core, backend) = makeCore(e)
        core.start(appID: "app", isUITest: uiTest, forceTestMode: force)
        core.track(TestEvent(name: "purchaseCompleted"))
        return backend
    }

    func testAppStoreAndDirectDownloadSendLive() {
        let backend = started(env())
        XCTAssertEqual(backend.modes, [false])
        XCTAssertEqual(backend.sent.count, 1)
    }

    func testTestFlightSendsTestMode() {
        let backend = started(env(testFlight: true))
        XCTAssertEqual(backend.modes, [true])
        XCTAssertEqual(backend.sent.count, 1)
    }

    func testDebugWithoutFlagSendsNothing() {
        let backend = started(env(debug: true))
        XCTAssertTrue(backend.started.isEmpty)
        XCTAssertTrue(backend.sent.isEmpty)
    }

    func testDebugWithLaunchArgumentOrForceSendsTestMode() {
        for backend in [started(env(debug: true, flag: true)), started(env(debug: true), force: true)] {
            XCTAssertEqual(backend.modes, [true])
            XCTAssertEqual(backend.sent.count, 1)
        }
    }

    func testTestsPreviewsAndUITestsNeverSendEvenWithFlag() {
        for backend in [
            started(env(tests: true, flag: true), force: true),
            started(env(preview: true, flag: true), force: true),
            started(env(flag: true), force: true, uiTest: true),
        ] {
            XCTAssertTrue(backend.started.isEmpty)
            XCTAssertTrue(backend.sent.isEmpty)
        }
    }

    func testTurnedOffSendsNothingInTestFlightOrDebugWithFlag() {
        defaults.set(false, forKey: TelemetryCore.enabledKey)
        for e in [env(testFlight: true), env(debug: true, flag: true)] {
            let backend = started(e)
            XCTAssertTrue(backend.started.isEmpty)
            XCTAssertTrue(backend.sent.isEmpty)
        }
    }

    // MARK: Receipt classification

    func testReceiptClassification() {
        let ios = "file:///var/mobile/Containers/Data/Application/X/StoreKit/"
        let mac = "file:///Applications/Example.app/Contents/_MASReceipt/"
        func kind(_ url: String?, exists: Bool, mac isMac: Bool) -> TelemetryReceiptKind {
            TelemetryReceiptKind.classify(url.flatMap(URL.init(string:)), receiptExists: exists, isMacOS: isMac)
        }
        XCTAssertEqual(kind(nil, exists: false, mac: false), .production)
        XCTAssertEqual(kind(ios + "sandboxReceipt", exists: true, mac: false), .testFlight)
        XCTAssertEqual(kind(ios + "receipt", exists: true, mac: false), .production)
        XCTAssertEqual(kind(mac + "receipt", exists: true, mac: true), .needsStoreCheck)
        XCTAssertEqual(kind(mac + "receipt", exists: false, mac: true), .production)  // Developer ID
    }

    // MARK: macOS store check

    private func verified(sandbox: Bool?, enabled: Bool = true) async -> (TelemetryCore, FakeBackend) {
        defaults.set(enabled, forKey: TelemetryCore.enabledKey)
        let (core, backend) = makeCore(env(receipt: .needsStoreCheck, sandbox: sandbox))
        core.start(appID: "app", isUITest: false)
        await core.verificationTask?.value
        core.track(TestEvent(name: "purchaseCompleted"))
        return (core, backend)
    }

    func testMacSandboxReceiptSendsTestMode() async {
        let (core, backend) = await verified(sandbox: true)
        XCTAssertEqual(backend.modes, [true])
        XCTAssertEqual(backend.sent.count, 1)
        XCTAssertEqual(core.runContext, .testFlight)
    }

    func testMacProductionReceiptSendsLive() async {
        let (core, backend) = await verified(sandbox: false)
        XCTAssertEqual(backend.modes, [false])
        XCTAssertEqual(core.runContext, .production)
    }

    func testMacFailedStoreCheckSendsNothing() async {
        let (core, backend) = await verified(sandbox: nil)
        XCTAssertTrue(backend.started.isEmpty)
        XCTAssertTrue(backend.sent.isEmpty)
        XCTAssertEqual(core.runContext, .unknown)
        core.isEnabled = false
        core.isEnabled = true
        XCTAssertTrue(backend.started.isEmpty)
    }

    private func gatedCore(sandbox: Bool?) -> (TelemetryCore, FakeBackend, @Sendable () -> Void) {
        let gate = AsyncStream<Void>.makeStream()
        var e = env(receipt: .needsStoreCheck)
        e.sandboxCheck = { for await _ in gate.stream { break }; return sandbox }
        let (core, backend) = makeCore(e)
        return (core, backend, { gate.continuation.yield() })
    }

    func testMacEventsTrackedBeforeCheckAreFlushed() async {
        let (core, backend, release) = gatedCore(sandbox: true)
        core.start(appID: "app", isUITest: false)
        core.track(TestEvent(name: "firstLaunchSeen"))
        XCTAssertTrue(backend.sent.isEmpty)
        release()
        await core.verificationTask?.value
        XCTAssertEqual(backend.sent.map(\.name), ["firstLaunchSeen"])
        XCTAssertEqual(backend.modes, [true])
    }

    func testMacBufferedEventsDroppedOnFailedCheckOrOptOut() async {
        let (core, backend, release) = gatedCore(sandbox: nil)
        core.start(appID: "app", isUITest: false)
        core.track(TestEvent(name: "firstLaunchSeen"))
        release()
        await core.verificationTask?.value
        XCTAssertTrue(backend.sent.isEmpty)

        let (core2, backend2, release2) = gatedCore(sandbox: false)
        core2.start(appID: "app", isUITest: false)
        core2.track(TestEvent(name: "firstLaunchSeen"))
        core2.isEnabled = false
        release2()
        await core2.verificationTask?.value
        XCTAssertTrue(backend2.sent.isEmpty)
        XCTAssertTrue(backend2.started.isEmpty)
    }

    func testMacOptInAfterDisabledStartBeginsSending() async {
        defaults.set(false, forKey: TelemetryCore.enabledKey)
        let (core, backend) = makeCore(env(receipt: .needsStoreCheck, sandbox: false))
        core.start(appID: "app", isUITest: false)
        await core.verificationTask?.value
        XCTAssertTrue(backend.started.isEmpty)
        core.isEnabled = true
        core.track(TestEvent(name: "purchaseCompleted"))
        XCTAssertEqual(backend.modes, [false])
        XCTAssertEqual(backend.sent.count, 1)
    }

    func testMacStoreCheckNotStartedWhenDisabled() async {
        let (_, backend) = await verified(sandbox: true, enabled: false)
        XCTAssertTrue(backend.started.isEmpty)
        XCTAssertTrue(backend.sent.isEmpty)
    }

    // MARK: Store environment

    private let envKey = TelemetryCore.defaultStoreEnvironmentKey

    private func storeEnv(_ e: TelemetryEnvironment, distribution: TelemetryDistribution = .appStore,
                          force: Bool = false) async -> (TelemetryCore, FakeBackend) {
        let (core, backend) = makeCore(e)
        core.start(appID: "app", isUITest: false, forceTestMode: force, distribution: distribution)
        await core.verificationTask?.value
        await core.storeEnvironmentTask?.value
        core.track(TestEvent(name: "purchaseCompleted", properties: ["plan": .label("yearly")]))
        return (core, backend)
    }

    func testFastPathTagsEverySignal() async {
        var e = env()
        let (_, prod) = await storeEnv(e)
        XCTAssertEqual(prod.sent.first?.parameters[envKey], "production")
        XCTAssertEqual(prod.sent.first?.parameters["plan"], "yearly")
        e = env(testFlight: true)
        let (_, sandbox) = await storeEnv(e)
        XCTAssertEqual(sandbox.sent.first?.parameters[envKey], "sandbox")
        let (_, xcode) = await storeEnv(env(debug: true, flag: true))
        XCTAssertEqual(xcode.sent.first?.parameters[envKey], "xcode")
    }

    func testDirectDistributionReportsDirect() async {
        var e = env()
        e.appTransactionEnvironment = { .production }  // ignored for direct builds
        let (core, backend) = await storeEnv(e, distribution: .direct)
        XCTAssertEqual(backend.sent.first?.parameters[envKey], "direct")
        XCTAssertEqual(core.currentStoreEnvironment, .direct)
        XCTAssertNil(core.storeEnvironmentTask)
    }

    func testAppTransactionRefinesTheFastPathWithoutBlockingStart() async {
        let gate = AsyncStream<Void>.makeStream()
        var e = env()
        e.appTransactionEnvironment = { for await _ in gate.stream { break }; return .sandbox }
        let (core, backend) = makeCore(e)
        core.start(appID: "app", isUITest: false)
        core.track(TestEvent(name: "firstLaunchSeen"))  // sent immediately with the fast value
        XCTAssertEqual(backend.sent.first?.parameters[envKey], "production")
        gate.continuation.yield()
        await core.storeEnvironmentTask?.value
        core.track(TestEvent(name: "purchaseCompleted"))
        XCTAssertEqual(backend.sent.last?.parameters[envKey], "sandbox")
    }

    func testUnresolvedAppTransactionKeepsFastValue() async {
        var e = env(testFlight: true)
        e.appTransactionEnvironment = { nil }
        let (core, backend) = await storeEnv(e)
        XCTAssertEqual(backend.sent.first?.parameters[envKey], "sandbox")
        XCTAssertEqual(core.currentStoreEnvironment, .sandbox)
    }

    func testMacStoreCheckSetsEnvironmentAndTagsBufferedEvents() async {
        let (core, backend, release) = gatedCore(sandbox: true)
        core.start(appID: "app", isUITest: false)
        core.track(TestEvent(name: "firstLaunchSeen"))
        release()
        await core.verificationTask?.value
        XCTAssertEqual(backend.sent.first?.parameters[envKey], "sandbox")
        let (_, live) = await verified(sandbox: false)
        XCTAssertEqual(live.sent.first?.parameters[envKey], "production")
    }

    func testStoreEnvironmentIsUnknownUntilMacCheckResolves() {
        let (core, _, _) = gatedCore(sandbox: true)
        core.start(appID: "app", isUITest: false)
        XCTAssertEqual(core.currentStoreEnvironment, .unknown)
    }

    func testStoreEnvironmentRawValues() {
        XCTAssertEqual(TelemetryStoreEnvironment(.production), .production)
        XCTAssertEqual(TelemetryStoreEnvironment(.sandbox), .sandbox)
        XCTAssertEqual(TelemetryStoreEnvironment(.xcode), .xcode)
        XCTAssertEqual(
            [TelemetryStoreEnvironment.production, .sandbox, .xcode, .direct, .unknown].map(\.rawValue),
            ["production", "sandbox", "xcode", "direct", "unknown"])
        // Label values must pass the sanitizer so apps can attach them to purchase events.
        let clean = TelemetryEventSanitizer.sanitize(
            name: "purchaseCompleted", properties: ["transactionEnvironment": .label(TelemetryStoreEnvironment.sandbox.rawValue)])
        XCTAssertEqual(clean?.parameters["transactionEnvironment"], "sandbox")
    }

    func testRunContextClassification() {
        XCTAssertEqual(env().runContext, .production)
        XCTAssertEqual(env(testFlight: true).runContext, .testFlight)
        XCTAssertEqual(env(debug: true).runContext, .debug)
        XCTAssertEqual(env(tests: true, testFlight: true).runContext, .testsOrPreview)
    }

    func testCurrentEnvironmentUnderXCTestDoesNotAllowSending() {
        XCTAssertTrue(TelemetryEnvironment.current.isRunningTests)
        XCTAssertEqual(TelemetryEnvironment.current.runContext, .testsOrPreview)
    }

    func testDisabledNeverCallsBackendForSending() {
        defaults.set(false, forKey: TelemetryCore.enabledKey)
        let (core, backend) = makeCore()
        core.start(appID: "app", isUITest: false)
        core.track(TestEvent(name: "purchaseCompleted"))
        XCTAssertTrue(backend.started.isEmpty)
        XCTAssertTrue(backend.sent.isEmpty)
    }

    func testEnabledByDefaultAndSends() {
        let (core, backend) = makeCore()
        XCTAssertTrue(core.isEnabled)
        core.track(TestEvent(name: "purchaseCompleted"))  // not started yet
        XCTAssertTrue(backend.sent.isEmpty)
        core.start(appID: "app", isUITest: false)
        core.track(TestEvent(name: "purchaseCompleted", properties: ["plan": .label("yearly")]))
        XCTAssertEqual(backend.started, ["app"])
        XCTAssertEqual(backend.sent.map(\.name), ["purchaseCompleted"])
        XCTAssertEqual(backend.sent.first?.parameters, ["plan": "yearly", "SwiftTelemetry.storeEnvironment": "production"])
    }

    func testCustomStoreEnvironmentKey() {
        let (core, backend) = makeCore()
        core.start(appID: "app", isUITest: false, storeEnvironmentKey: "MyApp.storeEnvironment")
        core.track(TestEvent(name: "purchaseCompleted"))
        XCTAssertEqual(backend.sent.first?.parameters, ["MyApp.storeEnvironment": "production"])
    }

    // MARK: Toggle

    func testTurningOffStopsImmediatelyAndClearsQueue() {
        let (core, backend) = makeCore()
        core.start(appID: "app", isUITest: false)
        core.isEnabled = false
        XCTAssertEqual(backend.stops, 1)
        core.track(TestEvent(name: "purchaseCompleted"))
        XCTAssertTrue(backend.sent.isEmpty)
        XCTAssertEqual(defaults.object(forKey: TelemetryCore.enabledKey) as? Bool, false)
    }

    func testTurningBackOnResumes() {
        let (core, backend) = makeCore()
        core.start(appID: "app", isUITest: false)
        core.isEnabled = false
        core.isEnabled = true
        core.track(TestEvent(name: "exportUsed"))
        XCTAssertEqual(backend.started, ["app", "app"])
        XCTAssertEqual(backend.sent.map(\.name), ["exportUsed"])
    }

    func testOptInAfterDisabledStartBeginsSending() {
        defaults.set(false, forKey: TelemetryCore.enabledKey)
        let (core, backend) = makeCore()
        core.start(appID: "app", isUITest: false)
        XCTAssertEqual(backend.stops, 1)  // stale queue from earlier launch cleared
        core.isEnabled = true
        core.track(TestEvent(name: "exportUsed"))
        XCTAssertEqual(backend.sent.count, 1)
    }

    func testEnablingInBlockedEnvironmentNeverStartsBackend() {
        let (core, backend) = makeCore(TelemetryEnvironment(isDebugBuild: true, isRunningTests: false, isPreview: false))
        core.start(appID: "app", isUITest: false)
        core.isEnabled = false
        core.isEnabled = true
        XCTAssertTrue(backend.started.isEmpty)
    }

    // MARK: bucket

    func testBucketEdges() {
        let edges = [0, 10, 50, 200]
        XCTAssertEqual(Telemetry.bucket(0, edges: edges), "0")
        XCTAssertEqual(Telemetry.bucket(-3, edges: edges), "0")
        XCTAssertEqual(Telemetry.bucket(1, edges: edges), "1–10")
        XCTAssertEqual(Telemetry.bucket(10, edges: edges), "1–10")
        XCTAssertEqual(Telemetry.bucket(11, edges: edges), "11–50")
        XCTAssertEqual(Telemetry.bucket(50, edges: edges), "11–50")
        XCTAssertEqual(Telemetry.bucket(51, edges: edges), "51–200")
        XCTAssertEqual(Telemetry.bucket(200, edges: edges), "51–200")
        XCTAssertEqual(Telemetry.bucket(201, edges: edges), "200+")
        XCTAssertEqual(Telemetry.bucket(1_000_000, edges: edges), "200+")
    }

    func testBucketUnsortedAdjacentAndEmptyEdges() {
        XCTAssertEqual(Telemetry.bucket(37, edges: [200, 0, 50, 10, 10]), "11–50")
        XCTAssertEqual(Telemetry.bucket(1, edges: [0, 1, 10]), "1")
        XCTAssertEqual(Telemetry.bucket(2, edges: [0, 1, 10]), "2–10")
        XCTAssertEqual(Telemetry.bucket(3, edges: [5]), "0–5")
        XCTAssertEqual(Telemetry.bucket(6, edges: [5]), "5+")
        XCTAssertEqual(Telemetry.bucket(6, edges: []), "any")
    }

    func testBucketOutputsPassSanitizer() {
        for value in [0, 1, 11, 51, 500] {
            let clean = TelemetryEventSanitizer.sanitize(
                name: "tracksAdded", properties: ["count": .bucket(value, edges: [0, 10, 50, 200])])
            XCTAssertEqual(clean?.parameters.count, 1)
        }
    }

    // MARK: Property sanitising

    func testSanitizerStripsFreeFormValuesAndKeys() {
        let clean = TelemetryEventSanitizer.sanitize(
            name: "exportUsed",
            properties: [
                "format": .label("pdf"),
                "isPro": .flag(true),
                "count": .range("11–50"),
                "fileName": .label("My holiday photo.jpg"),         // whitespace
                "email": .label("a@b.com"),                         // '@'
                "prompt": .label(String(repeating: "a", count: 41)), // too long
                "empty": .label(""),
                "Bad Key": .label("x"),
                "Capital": .label("x"),
                "snake_case": .label("x"),
            ])
        XCTAssertEqual(clean?.name, "exportUsed")
        XCTAssertEqual(clean?.parameters, ["format": "pdf", "isPro": "true", "count": "11–50"])
    }

    func testSanitizerRejectsInvalidEventNames() {
        for name in ["", "Export", "export used", "export_used", "ünicode", String(repeating: "a", count: 41), "1abc"] {
            XCTAssertNil(TelemetryEventSanitizer.sanitize(name: name, properties: [:]), name)
        }
        XCTAssertNotNil(TelemetryEventSanitizer.sanitize(name: "trialDayStarted", properties: [:]))
    }

    func testRangeMustBeBucketFormatAndReservedNamesRejected() {
        let clean = TelemetryEventSanitizer.sanitize(
            name: "exportUsed",
            properties: ["track": .range("Monza"), "ok": .range("1–10"), "plus": .range("200+"),
                         "platform": .label("x"), "locale": .label("fi")])
        XCTAssertEqual(clean?.parameters, ["ok": "1–10", "plus": "200+"])
        XCTAssertNil(TelemetryEventSanitizer.sanitize(name: "type", properties: [:]))
    }

    func testSanitizerCapsPropertyCount() {
        let props = Dictionary(uniqueKeysWithValues: (0..<30).map { ("k\($0)", TelemetryValue.flag(true)) })
        XCTAssertEqual(TelemetryEventSanitizer.sanitize(name: "x", properties: props)?.parameters.count, 20)
    }

    func testInvalidEventIsNotSentToBackend() {
        let (core, backend) = makeCore()
        core.start(appID: "app", isUITest: false)
        core.track(TestEvent(name: "Not Valid"))
        XCTAssertTrue(backend.sent.isEmpty)
    }
}
