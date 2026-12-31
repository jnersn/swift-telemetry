import CryptoKit
@testable import SwiftTelemetry
import TelemetryDeck
import XCTest

/// Intercepts the SDK's HTTP traffic so we can inspect what would be sent.
final class CapturingURLProtocol: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    nonisolated(unsafe) static var bodies: [Data] = []
    nonisolated(unsafe) static var onBody: (() -> Void)?

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var data = request.httpBody
        if data == nil, let stream = request.httpBodyStream {
            stream.open()
            var collected = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                collected.append(buffer, count: n)
            }
            stream.close()
            data = collected
        }
        Self.lock.withLock { Self.bodies.append(data ?? Data()) }
        Self.onBody?()
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data())
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class TelemetryDeckIdentifierTests: XCTestCase {
    func testConfigurationReplacesDefaultUserAndDisablesAutomaticSignals() {
        let config = TelemetryDeckBackend.makeConfiguration(appID: "app", testMode: true)
        XCTAssertEqual(config.defaultUser, TelemetryDeckBackend.anonymousUserID)
        XCTAssertFalse(config.sendNewSessionBeganSignal)
        XCTAssertFalse(config.sessionStatsEnabled)
    }

    func testConfigurationSetsTestModeExplicitly() {
        XCTAssertTrue(TelemetryDeckBackend.makeConfiguration(appID: "app", testMode: true).testMode)
        XCTAssertFalse(TelemetryDeckBackend.makeConfiguration(appID: "app", testMode: false).testMode)
    }

    func testRedactorOverwritesAllUsageHistoryKeys() {
        let config = TelemetryDeckBackend.makeConfiguration(appID: "app", testMode: true)
        XCTAssertEqual(config.metadataEnrichers.count, 1)
        let values = config.metadataEnrichers[0].enrich(signalType: "x", for: nil, floatValue: nil)
        XCTAssertEqual(Set(values.keys), Set(UsageHistoryRedactor.keys))
        XCTAssertEqual(Set(values.values), [UsageHistoryRedactor.redactedValue])
    }

    /// End to end: the user value in a really transmitted signal is the hash of our constant,
    /// and not the hash of any device-derived or persisted identifier.
    func testSentSignalUsesConstantUserNotDeviceIdentifier() async throws {
        CapturingURLProtocol.bodies = []
        let sent = expectation(description: "signal sent")
        sent.assertForOverFulfill = false
        CapturingURLProtocol.onBody = { sent.fulfill() }

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [CapturingURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)

        var backend = TelemetryDeckBackend()
        backend.adjust = { @Sendable config in
            config.urlSession = session
            config.transmitInterval = 0.2
            config.logHandler = nil
            config.swiftUIPreviewMode = false
        }
        backend.start(appID: "00000000-0000-0000-0000-000000000000", testMode: true)
        backend.send(name: "purchaseCompleted", parameters: ["plan": "yearly"])
        await fulfillment(of: [sent], timeout: 10)
        // The SDK starts a session 0.5 s after init; let that finish before terminating.
        try await Task.sleep(nanoseconds: 800_000_000)
        backend.stop()
        CapturingURLProtocol.onBody = nil

        let bodies = CapturingURLProtocol.lock.withLock { CapturingURLProtocol.bodies }
        let signals = try bodies.flatMap { body -> [[String: Any]] in
            try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [[String: Any]])
        }
        XCTAssertFalse(signals.isEmpty)

        func sha256(_ string: String) -> String {
            SHA256.hash(data: Data(string.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let expected = sha256(TelemetryDeckBackend.anonymousUserID)  // empty salt
        for signal in signals {
            let user = try XCTUnwrap(signal["clientUser"] as? String)
            XCTAssertEqual(user, expected)
            XCTAssertNotEqual(signal["type"] as? String, "TelemetryDeck.Session.started")
            XCTAssertEqual(signal["isTestMode"] as? String, "true")
            let payload = signal["payload"] as? [String: Any] ?? [:]
            // Stored usage history is redacted whatever the SDK's SessionManager recorded.
            for key in UsageHistoryRedactor.keys {
                if let value = payload[key] as? String { XCTAssertEqual(value, UsageHistoryRedactor.redactedValue, key) }
            }
            XCTAssertEqual(payload["TelemetryDeck.Retention.totalSessionsCount"] as? String, "off")
            XCTAssertEqual(payload["TelemetryDeck.Acquisition.firstSessionDate"] as? String, "off")
        }
        XCTAssertTrue(signals.contains { $0["type"] as? String == "purchaseCompleted" })
    }
}
