import Foundation

/// A property value that may be attached to a telemetry event.
///
/// Only labels, flags and pre-grouped ranges exist, so free-form content
/// (numbers, dates, file names, prompts) cannot be passed by accident.
public enum TelemetryValue: Sendable, Equatable {
    /// A short fixed label such as `"monthly"` or `"pdf"`. Must be a code-like
    /// token (see ``TelemetryEventSanitizer``); anything else is dropped.
    case label(String)
    /// A yes/no flag.
    case flag(Bool)
    /// A grouped range such as `"11–50"` produced by ``Telemetry/bucket(_:edges:)``.
    case range(String)

    /// Shortcut for `.range(Telemetry.bucket(value, edges: edges))`.
    public static func bucket(_ value: Int, edges: [Int]) -> Self {
        .range(Telemetry.bucket(value, edges: edges))
    }
}

/// An analytics event. Each app defines its own event types.
///
/// - `name` is `lowerCamelCase` with the verb at the end, e.g. `trialDayStarted`.
/// - `properties` holds only grouped values, never content.
public protocol TelemetryEvent: Sendable {
    var name: String { get }
    var properties: [String: TelemetryValue] { get }
}

public extension TelemetryEvent {
    var properties: [String: TelemetryValue] { [:] }
}

/// Validates events before they reach a backend. Invalid names drop the whole
/// event; invalid property keys or values drop just that property.
enum TelemetryEventSanitizer {
    static let maxProperties = 20
    static let maxLength = 40

    /// Characters allowed in label/range values besides letters and digits.
    /// Includes the en dash used by `bucket`. Whitespace is never allowed.
    /// Names TelemetryDeck uses for its own fields; app values would overwrite them.
    static let reserved: Set<String> = Set(
        [
            "type", "clientUser", "appID", "sessionID", "floatValue",
            "newSessionBegan", "platform", "systemVersion", "majorSystemVersion", "majorMinorSystemVersion", "appVersion", "buildNumber",
            "isSimulator", "isDebug", "isTestFlight", "isAppStore", "modelName", "architecture", "operatingSystem", "targetEnvironment",
            "locale", "region", "appLanguage", "preferredLanguage", "telemetryClientVersion"
        ].map { $0.lowercased() }
    )

    /// Output format of `Telemetry.bucket`: "0", "-3", "1–10", "200+", "any".
    private static func isBucketFormat(_ text: String) -> Bool {
        text.wholeMatch(of: /-?\d+(–\d+)?\+?|any/) != nil
    }

    private static let extraValueCharacters = Set("_-.+–")

    static func sanitize(name: String, properties: [String: TelemetryValue]) -> (name: String, parameters: [String: String])? {
        guard isValidIdentifier(name), !reserved.contains(name.lowercased()) else { return nil }
        var parameters: [String: String] = [:]
        for (key, property) in properties.sorted(by: { $0.key < $1.key }) where parameters.count < maxProperties {
            guard isValidIdentifier(key), !reserved.contains(key.lowercased()),
                  let value = string(for: property) else { continue }
            parameters[key] = value
        }
        return (name, parameters)
    }

    /// `lowerCamelCase` ASCII identifier, at most `maxLength` characters.
    static func isValidIdentifier(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first, text.unicodeScalars.count <= maxLength else { return false }
        guard first.isASCII, CharacterSet.lowercaseLetters.contains(first) else { return false }
        return text.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.alphanumerics.contains($0) }
    }

    private static func string(for value: TelemetryValue?) -> String? {
        switch value {
        case .flag(let flag):
            return flag ? "true" : "false"
        case .range(let text):
            return text.count <= maxLength && isBucketFormat(text) ? text : nil
        case .label(let text):
            guard !text.isEmpty, text.count <= maxLength else { return nil }
            let allowed = text.allSatisfy { $0.isLetter || $0.isNumber || extraValueCharacters.contains($0) }
            return allowed ? text : nil
        case nil:
            return nil
        }
    }
}
