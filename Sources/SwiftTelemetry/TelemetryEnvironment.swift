import Foundation

/// Where the process is running; decides whether anything may be sent.
struct TelemetryEnvironment: Sendable {
    var isDebugBuild: Bool
    var isRunningTests: Bool
    var isPreview: Bool

    var allowsSending: Bool { !isDebugBuild && !isRunningTests && !isPreview }

    static var current: TelemetryEnvironment {
        let env = ProcessInfo.processInfo.environment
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
            isPreview: env["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
        )
    }
}
