import Foundation
import StoreKit

/// How the current process is classified for analytics. Read-only diagnostics via ``Telemetry/runContext``.
public enum TelemetryRunContext: String, Sendable, Equatable {
    /// App Store or direct-download (no sandbox receipt) release build: sends live events (`isTestMode` "false").
    case production
    /// TestFlight build (sandbox receipt): sends test-mode events.
    case testFlight
    /// macOS build with an App Store receipt (App Store or TestFlight look alike): decided by an
    /// asynchronous `AppTransaction` check. Nothing is sent until it resolves, and never if it fails.
    case unknown
    /// DEBUG build: sends nothing unless test mode is forced, then sends test-mode events.
    case debug
    /// XCTest, UI tests or SwiftUI previews: never sends.
    case testsOrPreview
}

/// What the App Store receipt URL says about the build.
enum TelemetryReceiptKind: Sendable, Equatable {
    case production
    case testFlight
    /// macOS: a receipt file exists but its name is the same for App Store and TestFlight.
    case needsStoreCheck

    /// iOS TestFlight uses `sandboxReceipt`. On macOS the URL is `Contents/_MASReceipt/receipt`
    /// for App Store and TestFlight alike, and Developer ID builds have no file there.
    static func classify(_ url: URL?, receiptExists: Bool, isMacOS: Bool) -> TelemetryReceiptKind {
        guard let url else { return .production }
        if url.lastPathComponent == "sandboxReceipt" { return .testFlight }
        return isMacOS && receiptExists ? .needsStoreCheck : .production
    }

    static var current: TelemetryReceiptKind {
        let url = Bundle.main.appStoreReceiptURL
        #if os(macOS)
        let isMac = true
        #else
        let isMac = false
        #endif
        return classify(url, receiptExists: url.map { FileManager.default.fileExists(atPath: $0.path) } ?? false, isMacOS: isMac)
    }
}

/// Where the process is running; decides whether anything may be sent.
struct TelemetryEnvironment: Sendable {
    /// Launch argument that makes DEBUG builds send test-mode events.
    static let testModeLaunchArgument = "-TelemetryTestMode"

    var isDebugBuild: Bool
    var isRunningTests: Bool
    var isPreview: Bool
    var receipt: TelemetryReceiptKind = .production
    /// Resolves `receipt == .needsStoreCheck`: `true` sandbox (TestFlight), `false` not, `nil` unknown.
    var sandboxCheck: @Sendable () async -> Bool? = TelemetryEnvironment.appTransactionIsSandbox
    /// The `-TelemetryTestMode` launch argument is present.
    var hasTestModeLaunchArgument: Bool = false

    var runContext: TelemetryRunContext {
        if isRunningTests || isPreview { return .testsOrPreview }
        if isDebugBuild { return .debug }
        switch receipt {
        case .production: return .production
        case .testFlight: return .testFlight
        case .needsStoreCheck: return .unknown
        }
    }

    static func appTransactionIsSandbox() async -> Bool? {
        guard let result = try? await AppTransaction.shared else { return nil }
        switch result {
        case .verified(let transaction), .unverified(let transaction, _):
            return transaction.environment == .sandbox
        }
    }

    /// Whether anything may be sent, and if so in which mode. `nil` means never.
    func testMode(forceTestMode: Bool) -> Bool? {
        switch runContext {
        case .testsOrPreview: return nil
        case .debug: return (forceTestMode || hasTestModeLaunchArgument) ? true : nil
        case .testFlight: return true
        case .production: return false
        case .unknown: return nil  // decided after the store check, see TelemetryCore
        }
    }

    static var current: TelemetryEnvironment {
        let info = ProcessInfo.processInfo
        let env = info.environment
        #if DEBUG
        let debug = true
        #else
        let debug = false
        #endif
        return TelemetryEnvironment(
            isDebugBuild: debug,
            isRunningTests: env["XCTestConfigurationFilePath"] != nil
                || env["XCTestBundlePath"] != nil
                || env["XCTestSessionIdentifier"] != nil
                || NSClassFromString("XCTestCase") != nil,
            isPreview: env["XCODE_RUNNING_FOR_PREVIEWS"] == "1",
            receipt: .current,
            hasTestModeLaunchArgument: info.arguments.contains(testModeLaunchArgument)
        )
    }
}
