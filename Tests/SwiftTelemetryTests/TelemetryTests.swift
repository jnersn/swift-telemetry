import CryptoKit
import XCTest
@testable import SwiftTelemetry

final class FakeBackend: TelemetryBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var _started: [String] = []
    private var _sent: [(String, [String: String])] = []
    private var _stops = 0
    var started: [String] { lock.withLock { _started } }
    var sent: [(name: String, parameters: [String: String])] { lock.withLock { _sent } }
    var stops: Int { lock.withLock { _stops } }
    func start(appID: String) { lock.withLock { _started.append(appID) } }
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

    func testCurrentEnvironmentUnderXCTestDoesNotAllowSending() {
        XCTAssertTrue(TelemetryEnvironment.current.isRunningTests)
        XCTAssertFalse(TelemetryEnvironment.current.allowsSending)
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
        XCTAssertEqual(backend.sent.first?.parameters, ["plan": "yearly"])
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
